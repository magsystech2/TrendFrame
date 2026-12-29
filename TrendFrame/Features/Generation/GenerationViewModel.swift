import Observation
import SwiftData
import SwiftUI
import UIKit

/// Drives one generation: consumes the service's event stream, then saves the clip to history.
@MainActor
@Observable
final class GenerationViewModel {
    enum Phase {
        case running
        case finished(Clip)
        case failed(String)
    }

    private(set) var phase: Phase = .running
    private(set) var stage: GenerationStage = .preparing
    private(set) var progress: Double = 0
    /// The last run failed because the app left the foreground while the clip was being
    /// finished (`GenerationError.interrupted`). `GenerationFlowView` runs it again on return.
    private(set) var wasInterrupted = false

    @ObservationIgnored private let service: VideoGenerationService
    /// Set by Cancel. The run can still finish during the dismiss animation; a cancelled
    /// run never saves a clip or uses up a free video.
    @ObservationIgnored private var isCancelled = false
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    init(service: VideoGenerationService = MockGenerationService()) {
        self.service = service
    }

    var isRunning: Bool {
        if case .running = phase { return true }
        return false
    }

    var isFinished: Bool {
        if case .finished = phase { return true }
        return false
    }

    var isFailed: Bool {
        if case .failed = phase { return true }
        return false
    }

    func cancel() {
        isCancelled = true
    }

    /// Generates a clip from `photo` and saves it, finished with `finish`: the template
    /// screen's look, or on "Export again" the shown clip's finish.
    ///
    /// `photoInfo` is what the photo had done to it and its print context (`PhotoSession`); it
    /// goes with the clip, and "Export again" runs with the same one, so the new clip draws the
    /// same marks and shows the same Photo row.
    func run(template: MotionTemplate, photo: UIImage, finish: ClipFinish, photoInfo: ClipPhotoInfo = .unknown,
             set: PhotoSetJob? = nil, music: SetClipFile? = nil, app: AppModel, context: ModelContext) async {
        isCancelled = false
        wasInterrupted = false
        phase = .running
        stage = .preparing
        progress = 0
        announce("Making your video")

        // Keep encoding if the user switches apps mid-render: iOS fails an AVAssetWriter
        // whose app is suspended while it writes. (The finish after the master draws on the
        // GPU, which iOS refuses in the background: that part fails as `interrupted`, and the
        // flow runs it again on return.)
        beginBackgroundWork()
        defer { endBackgroundWork() }

        // Normalize orientation + size off the main thread.
        let cgImage = await Task.detached(priority: .userInitiated) { ImageLoader.renderable(photo) }.value
        guard let cgImage else {
            fail("That photo couldn't be prepared. Try another one.")
            return
        }

        let request = GenerationRequest(
            template: template,
            image: cgImage,
            quality: app.effectiveQuality,
            watermark: !app.isPro,
            finish: finish,
            photoInfo: photoInfo,
            depth: photo.photoDepth,
            set: set,
            music: music
        )

        do {
            for try await event in service.generate(request) {
                switch event {
                case .progress(let stage, let value):
                    if stage != self.stage {
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { self.stage = stage }
                        announce(stage.title(for: set))
                    }
                    progress = value

                case .completed(let output):
                    guard !isCancelled, !Task.isCancelled else {
                        // The master too: nothing of an unsaved clip stays in the library.
                        ClipStorage.remove(Array(output.allFileNames))
                        return
                    }
                    // The master is clean: the finished file has the watermark when the plan
                    // was free, because the finish drew it.
                    let clip = Clip(
                        templateID: template.id,
                        templateName: template.name,
                        title: set?.title,
                        videoFileName: output.videoFileName,
                        thumbnailFileName: output.thumbnailFileName,
                        duration: output.duration,
                        pixelWidth: Int(output.pixelSize.width),
                        pixelHeight: Int(output.pixelSize.height),
                        hasWatermark: request.watermark,
                        masterFileName: output.masterFileName,
                        masterHasWatermark: false,
                        finishData: output.finishData,
                        // nil (unknown) when there is nothing to remember: no fix, no faces, no seed.
                        photoInfoData: photoInfo.fixes.isEmpty && photoInfo.print == .none ? nil : photoInfo.encoded()
                    )
                    context.insert(clip)
                    try? context.save()
                    app.recordGeneration()
                    withAnimation(.spring(response: 0.6, dampingFraction: 0.86)) {
                        phase = .finished(clip)
                    }
                    announce("Your video is ready")
                }
            }
        } catch is CancellationError {
            // User cancelled; the service already cleaned up partial files.
        } catch {
            if !isCancelled {
                wasInterrupted = (error as? GenerationError) == .interrupted
                if wasInterrupted {
                    // The flow runs it again on return, so it is neither spoken nor trouble.
                    phase = .failed(error.localizedDescription)
                } else {
                    fail(error.localizedDescription)
                }
            }
        }
    }

    private func fail(_ message: String) {
        phase = .failed(message)
        // Leaving the app can fail a run too; the flow retries that one by itself.
        guard UIApplication.shared.applicationState == .active else { return }
        ReviewPrompt.shared.wentWrong()
        announce("Video failed. \(message)")
    }

    private func announce(_ message: String) {
        AccessibilityNotification.Announcement(message).post()
    }

    private func beginBackgroundWork() {
        endBackgroundWork()
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "TrendFrame.generate") { [weak self] in
            self?.endBackgroundWork()
        }
    }

    private func endBackgroundWork() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}
