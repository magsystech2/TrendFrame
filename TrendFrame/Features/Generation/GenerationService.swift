import CoreGraphics
import Foundation

// MARK: - Contract

/// Everything the pipeline needs to make one clip.
struct GenerationRequest: @unchecked Sendable {
    let template: MotionTemplate
    let image: CGImage
    let quality: ExportQuality
    let watermark: Bool
    /// Pro users skip the (simulated) queue.
    let priority: Bool
}

/// Files produced by a finished generation (names are relative to `ClipStorage.directory`).
struct GenerationOutput: Sendable {
    let videoFileName: String
    let thumbnailFileName: String
    let duration: Double
    let pixelSize: CGSize
}

enum GenerationStage: Int, CaseIterable, Sendable {
    case uploading, analyzing, animating, finishing

    var title: String {
        switch self {
        case .uploading: "Uploading photo"
        case .analyzing: "Finding the subject"
        case .animating: "Animating motion"
        case .finishing: "Encoding for Reels & TikTok"
        }
    }

    var symbol: String {
        switch self {
        case .uploading: "arrow.up.circle"
        case .analyzing: "viewfinder"
        case .animating: "wand.and.stars"
        case .finishing: "film"
        }
    }

    /// Overall progress at which each stage starts.
    var threshold: Double {
        switch self {
        case .uploading: 0
        case .analyzing: 0.14
        case .animating: 0.34
        case .finishing: 0.86
        }
    }

    static func stage(for progress: Double) -> GenerationStage {
        allCases.last { progress >= $0.threshold } ?? .uploading
    }
}

enum GenerationEvent: Sendable {
    case progress(GenerationStage, Double)
    case completed(GenerationOutput)
}

/// The seam for the real backend. A Supabase + Kling/Seedance implementation would:
/// upload the photo, enqueue a job, then stream job status as `.progress` events and
/// finally download the MP4 and emit `.completed`.
protocol VideoGenerationService: Sendable {
    func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error>
}

// MARK: - Mock

/// Simulates a cloud job (4–8 s, faster with priority) while rendering a real MP4 locally.
struct MockGenerationService: VideoGenerationService {
    func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        AsyncThrowingStream { continuation in
            let job = Task.detached(priority: .userInitiated) {
                do {
                    let output = try await Self.run(request) { stage, value in
                        continuation.yield(.progress(stage, value))
                    }
                    // If the consumer is already gone (cancelled), nobody will save this clip.
                    if case .terminated = continuation.yield(.completed(output)) {
                        ClipStorage.remove(output.videoFileName, output.thumbnailFileName)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in job.cancel() }
        }
    }

    private static func run(
        _ request: GenerationRequest,
        report: @escaping @Sendable (GenerationStage, Double) -> Void
    ) async throws -> GenerationOutput {
        let simulatedDuration = request.priority ? Double.random(in: 4...5) : Double.random(in: 5.5...8)
        let id = UUID().uuidString
        let videoName = "\(id).mp4"
        let thumbName = "\(id).jpg"
        let settings = VideoRenderer.Settings(
            size: request.quality.pixelSize,
            duration: request.template.duration,
            watermark: request.watermark
        )

        // The real render runs in parallel with the simulated "server" clock. It writes to a
        // temporary file that only moves into the library once complete, so a kill mid-render
        // never leaves a half-written video behind.
        let partialURL = ClipStorage.temporaryURL(for: videoName)
        let renderProgress = ProgressBox()
        let render = Task.detached(priority: .userInitiated) {
            do {
                try await VideoRenderer.render(
                    image: request.image,
                    config: request.template.modelConfig,
                    settings: settings,
                    to: partialURL,
                    progress: { renderProgress.value = $0 }
                )
            } catch {
                renderProgress.fail() // stop the progress loop so the error surfaces right away
                throw error
            }
        }

        do {
            let start = Date()
            var displayed = 0.0
            while !renderProgress.failed {
                try Task.checkCancellation()
                let clock = min(Date().timeIntervalSince(start) / simulatedDuration, 1)
                // Never claim more progress than the encoder has actually made.
                let target = min(clock, 0.1 + 0.9 * renderProgress.value)
                displayed = max(displayed, target)
                report(.stage(for: displayed), displayed)
                if clock >= 1, renderProgress.value >= 1 { break }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            try await render.value
            try Task.checkCancellation()
            try ClipStorage.moveIntoLibrary(partialURL, as: videoName)

            if let still = VideoRenderer.still(
                image: request.image, config: request.template.modelConfig,
                at: MotionEngine.thumbnailTime(for: request.template.modelConfig),
                size: CGSize(width: 540, height: 960)
            ) {
                try VideoRenderer.writeJPEG(still, to: ClipStorage.url(for: thumbName))
            }
            try Task.checkCancellation()
            report(.finishing, 1)
        } catch {
            render.cancel()
            try? FileManager.default.removeItem(at: partialURL)
            ClipStorage.remove(videoName, thumbName)
            throw error
        }

        return GenerationOutput(
            videoFileName: videoName,
            thumbnailFileName: thumbName,
            duration: request.template.duration,
            pixelSize: request.quality.pixelSize
        )
    }
}

/// Thread-safe render progress shared between the render task and the progress loop.
private final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0.0
    private var _failed = false

    var value: Double {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }

    var failed: Bool { lock.withLock { _failed } }

    func fail() { lock.withLock { _failed = true } }
}
