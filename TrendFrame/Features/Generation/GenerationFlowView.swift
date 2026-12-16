import SwiftData
import SwiftUI
import UIKit

/// Full-screen container: progress → result, with the preview card morphing between
/// the two via `matchedGeometryEffect`.
struct GenerationFlowView: View {
    let template: MotionTemplate
    let photo: UIImage

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppModel.self) private var app

    @State private var model = GenerationViewModel()
    @State private var attempt = 0
    @State private var interruptedInBackground = false
    @Namespace private var card

    var body: some View {
        ZStack {
            switch model.phase {
            case .running:
                GenerationProgressView(
                    template: template,
                    photo: photo,
                    stage: model.stage,
                    progress: model.progress,
                    isPriority: app.isPro,
                    cardNamespace: card,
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
                    onExportAgain: { attempt += 1 }
                )
                .transition(.opacity)

            case .failed(let message):
                failure(message)
                    .transition(.opacity)
            }
        }
        .task(id: attempt) {
            await model.run(template: template, photo: photo, app: app, context: modelContext)
        }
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
        // The whole flow is dark, like a video studio: progress, result and errors alike.
        .preferredColorScheme(.dark)
    }

    /// iOS can stop the video encoder while the app is in the background. If that is
    /// what failed the run, start it again quietly instead of showing an error.
    private func retryIfInterrupted() {
        guard interruptedInBackground, scenePhase == .active, model.isFailed else { return }
        interruptedInBackground = false
        attempt += 1
    }

    private func failure(_ message: String) -> some View {
        ContentUnavailableView {
            Label("Generation failed", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button("Try Again") { attempt += 1 }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
            Button("Close") { dismiss() }
        }
    }
}
