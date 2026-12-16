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
    private(set) var stage: GenerationStage = .uploading
    private(set) var progress: Double = 0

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

    func run(template: MotionTemplate, photo: UIImage, app: AppModel, context: ModelContext) async {
        isCancelled = false
        phase = .running
        stage = .uploading
        progress = 0

        // Keep encoding if the user switches apps mid-render: iOS fails an AVAssetWriter
        // whose app is suspended while it writes.
        beginBackgroundWork()
        defer { endBackgroundWork() }

        // Normalize orientation + size off the main thread.
        let cgImage = await Task.detached(priority: .userInitiated) { ImageLoader.renderable(photo) }.value
        guard let cgImage else {
            phase = .failed("That photo couldn't be prepared. Try another one.")
            return
        }

        let request = GenerationRequest(
            template: template,
            image: cgImage,
            quality: app.effectiveQuality,
            watermark: !app.isPro,
            priority: app.isPro
        )

        do {
            for try await event in service.generate(request) {
                switch event {
                case .progress(let stage, let value):
                    if stage != self.stage {
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { self.stage = stage }
                    }
                    progress = value

                case .completed(let output):
                    guard !isCancelled, !Task.isCancelled else {
                        ClipStorage.remove(output.videoFileName, output.thumbnailFileName)
                        return
                    }
                    let clip = Clip(
                        templateID: template.id,
                        templateName: template.name,
                        videoFileName: output.videoFileName,
                        thumbnailFileName: output.thumbnailFileName,
                        duration: output.duration,
                        pixelWidth: Int(output.pixelSize.width),
                        pixelHeight: Int(output.pixelSize.height),
                        hasWatermark: request.watermark
                    )
                    context.insert(clip)
                    try? context.save()
                    app.recordGeneration()
                    withAnimation(.spring(response: 0.6, dampingFraction: 0.86)) {
                        phase = .finished(clip)
                    }
                }
            }
        } catch is CancellationError {
            // User cancelled; the service already cleaned up partial files.
        } catch {
            if !isCancelled { phase = .failed(error.localizedDescription) }
        }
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
