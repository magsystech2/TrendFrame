import SwiftData
import SwiftUI
import UIKit

/// Full-screen container: progress → result, with the preview card morphing between
/// the two via `matchedGeometryEffect`.
struct GenerationFlowView: View {
    let template: MotionTemplate
    let photo: UIImage
    /// What the clip is finished with: the look chosen on the template screen.
    let finish: ClipFinish
    /// The fixes baked into `photo` and its print context (`PhotoSession.appliedFixes` and
    /// `printContext`). "Export again" keeps them: it re-runs with the same processed photo.
    let photoInfo: ClipPhotoInfo
    /// Set for a design with several photos; `photo` is then its first one.
    let set: PhotoSetJob?
    let music: SetClipFile?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppModel.self) private var app

    @State private var model = GenerationViewModel()
    @State private var attempt = 0
    /// Set by "Export again": the shown clip's finish, which the new run keeps.
    @State private var exportFinish: ClipFinish?
    @State private var interruptedInBackground = false
    @Namespace private var card

    init(template: MotionTemplate, photo: UIImage, finish: ClipFinish = .identity, photoInfo: ClipPhotoInfo = .unknown,
         set: PhotoSetJob? = nil, music: SetClipFile? = nil) {
        self.template = template
        self.photo = photo
        self.finish = finish
        self.photoInfo = photoInfo
        self.set = set
        self.music = music
    }

    var body: some View {
        ZStack {
            switch model.phase {
            case .running:
                GenerationProgressView(
                    template: template,
                    photo: photo,
                    stage: model.stage,
                    progress: model.progress,
                    cardNamespace: card,
                    look: runFinish.look,
                    grain: runFinish.grain,
                    light: runFinish.light,
                    print: photoInfo.print,
                    set: set,
                    onCancel: {
                        model.cancel()
                        dismiss()
                    }
                )
                .transition(.opacity)

            case .finished(let clip):
                ResultView(
                    clip: clip,
                    cardNamespace: card,
                    onDone: { dismiss() },
                    onExportAgain: {
                        // Same photo and finish (an edit still rendering included), current plan.
                        exportFinish = clip.pendingFinish ?? clip.finish
                        attempt += 1
                    }
                )
                .transition(.opacity)

            case .failed(let message):
                failure(message)
                    .transition(.opacity)
            }
        }
        .onAppear { TunePlayer.shared.stop() }
        .task(id: attempt) {
            await model.run(template: template, photo: photo, finish: runFinish, photoInfo: photoInfo, set: set, music: music, app: app, context: modelContext)
        }
        .onChange(of: model.isRunning, initial: true) { _, running in StayAwake.set(running, for: .generation) }
        .onDisappear { StayAwake.set(false, for: .generation) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, model.isRunning { interruptedInBackground = true }
            if phase == .active { retryIfInterrupted() }
        }
        .onChange(of: model.isFailed) { _, failed in
            if failed { retryIfInterrupted() }
        }
        .onChange(of: model.isFinished) { _, finished in
            if finished { interruptedInBackground = false }
        }
        .sensoryFeedback(.success, trigger: model.isFinished) { _, finished in finished && app.hapticsEnabled }
        .interactiveDismissDisabled()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.paper.ignoresSafeArea())
    }

    /// The finish the current run uses: the template screen's, until "Export again" carries
    /// the shown clip's.
    private var runFinish: ClipFinish { exportFinish ?? finish }

    /// iOS can stop the video encoder while the app is in the background, and refuses the
    /// GPU the finish draws with. If that is what failed the run, start it again quietly
    /// instead of showing an error.
    private func retryIfInterrupted() {
        guard interruptedInBackground || model.wasInterrupted, scenePhase == .active, model.isFailed else { return }
        interruptedInBackground = false
        attempt += 1
    }

    private func failure(_ message: String) -> some View {
        ContentUnavailableView {
            Label("Generation failed", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button { attempt += 1 } label: { Text("Try Again").foregroundStyle(Color.onBrand) }
                .buttonStyle(.borderedProminent)
                .tint(Color.brandFill)
                .buttonBorderShape(.roundedRectangle(radius: Radius.control))
            Button("Close") { dismiss() }
        }
    }
}
