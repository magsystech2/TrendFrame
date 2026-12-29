import CoreGraphics
import Foundation
import UIKit

// MARK: - Contract

/// Everything the pipeline needs to make one clip.
struct GenerationRequest: @unchecked Sendable {
    let template: MotionTemplate
    let image: CGImage
    let quality: ExportQuality
    /// The plan at generation time (true on the free plan). The finish draws the watermark
    /// over the clean master; it is never baked into the master.
    let watermark: Bool
    /// What the clip is finished with: the look chosen on the template screen, or on
    /// "Export again" the shown clip's finish.
    let finish: ClipFinish
    /// What the photo has had done to it (Restore, Colorize) and the faces and seed that place
    /// Old photo's marks (amendment P.5). The image above is already the processed photo: the
    /// mock and a provider adapter ignore the fixes and only carry them to the clip, while the
    /// finish draws the print from `photoInfo.print`.
    var photoInfo: ClipPhotoInfo = .unknown
    /// How near each part of the photo is, when it came with that.
    var depth: PhotoDepth?
    /// Set for a design with several photos: the master is made from these, and `image` is only the
    /// first of them.
    var set: PhotoSetJob?
    /// The user's own music under a one-photo video. A set carries its own.
    var music: SetClipFile?

    var duration: Double { self.set?.plan.duration ?? template.duration }
}

/// Files produced by a finished generation (names are relative to `ClipStorage.directory`).
struct GenerationOutput: Sendable {
    /// The finished file, or the master when no finish was needed.
    let videoFileName: String
    let thumbnailFileName: String
    /// The clean master every later finish starts from: no look, no text, no watermark.
    let masterFileName: String
    /// The finish `videoFileName` shows, as `Clip.finishData` stores it: nil for identity.
    let finishData: Data?
    let duration: Double
    let pixelSize: CGSize

    /// Every library file the generation made, to remove when nobody saves the clip.
    var allFileNames: Set<String> { Set([videoFileName, thumbnailFileName, masterFileName]) }
}

enum GenerationStage: Int, CaseIterable, Sendable {
    case preparing, animating, finishing

    /// `set` is the design with several photos, if it is one. A wide video isn't for Reels and TikTok.
    func title(for set: PhotoSetJob?) -> String {
        switch self {
        case .preparing: set == nil ? "Preparing your photo" : "Preparing your photos"
        case .animating: "Animating motion"
        case .finishing: set?.plan.wide == true ? "Encoding your video" : "Encoding for Reels & TikTok"
        }
    }

    var symbol: String {
        switch self {
        case .preparing: "photo"
        case .animating: "wand.and.stars"
        case .finishing: "film"
        }
    }

    /// Overall progress at which each stage starts: the master is the first 60% of the render
    /// when a finish follows it.
    var threshold: Double {
        switch self {
        case .preparing: 0
        case .animating: 0.02
        case .finishing: 0.6
        }
    }

    static func stage(for progress: Double) -> GenerationStage {
        allCases.last { progress >= $0.threshold } ?? .preparing
    }
}

enum GenerationEvent: Sendable {
    case progress(GenerationStage, Double)
    case completed(GenerationOutput)
}

enum GenerationError: LocalizedError, Equatable {
    /// The app left the foreground while the clip was being finished. The finish draws on the
    /// GPU, which iOS refuses to apps in the background, so the run stops;
    /// `GenerationFlowView` runs it again when the app is back.
    case interrupted

    var errorDescription: String? {
        "TrendFrame was in the background, so your video couldn't be finished. Try again."
    }
}

/// The seam for the real backend. A Supabase + Kling/Seedance implementation would upload the
/// photo, enqueue a job and stream job status as `.progress` events (0–0.86). It would then
/// download the MP4 to `tmp/`, move it into the library as the master `<id>-master.mp4`, run
/// `finishMaster` exactly as the mock does (0.86–1) and emit `.completed`. Nothing in the
/// finish depends on how the master was made.
protocol VideoGenerationService: Sendable {
    func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error>
}

extension VideoGenerationService {
    /// Steps 2 and 3 of every generation, from a master already in the library: the finished
    /// video (the look, any text and the watermark, drawn by `FinishExporter`) when
    /// `videoFileName` is set, then the thumbnail. Each renders to `tmp/` and moves into the
    /// library once complete. Reports the finished video's 0...1 progress.
    ///
    /// Both draw on the GPU, which iOS refuses to apps in the background, and a refused frame
    /// is no error the export sees: it would be saved black. So they never run in the
    /// background: leaving the app cancels them and throws `GenerationError.interrupted`.
    static func finishMaster(
        _ job: FinishJob,
        videoFileName: String?,
        thumbnailFileName: String,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        try await inForeground {
            if let videoFileName {
                let partialURL = ClipStorage.temporaryURL(for: videoFileName)
                try await FinishExporter.exportVideo(job, to: partialURL, progress: progress)
                try Task.checkCancellation()
                try ClipStorage.moveIntoLibrary(partialURL, as: videoFileName)
            }
            let partialURL = ClipStorage.temporaryURL(for: thumbnailFileName)
            try await FinishExporter.writeThumbnail(job, to: partialURL)
            try Task.checkCancellation()
            try ClipStorage.moveIntoLibrary(partialURL, as: thumbnailFileName)
        }
    }

    /// Makes the master of a design with several photos. It draws on the GPU too, so it stops the
    /// same way when the app leaves the foreground.
    static func renderSet(_ job: PhotoSetJob, size: CGSize, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await inForeground {
            try await PhotoSetRenderer(job, size: size).write(to: url, progress: progress)
        }
    }

    /// Runs `work` while the app is in the foreground: it is cancelled, and this throws
    /// `GenerationError.interrupted`, if the app is in the background or goes there before
    /// `work` ends.
    private static func inForeground(_ work: @escaping @Sendable () async throws -> Void) async throws {
        let left = Flag()
        let task = Task { try await work() }
        let observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
        ) { _ in
            left.raise()
            task.cancel()
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        // Checked once the observer is in place, so no move to the background is missed.
        if await MainActor.run(body: { UIApplication.shared.applicationState == .background }) {
            left.raise()
            task.cancel()
        }
        do {
            try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } catch {
            throw left.isRaised ? GenerationError.interrupted : error
        }
    }
}

// MARK: - Mock

/// Renders the MP4 on this device: a clean master, as a cloud model would deliver it, then the
/// finish over it. The progress is the render's own: nothing waits, on any plan.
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
                        ClipStorage.remove(Array(output.allFileNames))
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
        let config = request.template.modelConfig
        // The finish draws the look, the text and the watermark over the master. With none of
        // them the master is the video, and only the thumbnail is made from it.
        let needsFinish = request.watermark || !request.finish.isIdentity
        let id = UUID().uuidString
        let masterName = "\(id)-master.mp4"
        let finishedNames = ClipStorage.newFinishedNames(stem: id)
        let videoName = needsFinish ? finishedNames.video : masterName
        let thumbName = finishedNames.thumbnail
        // The master is clean on every plan: the finish draws the watermark.
        let settings = VideoRenderer.Settings(
            size: request.set?.size(short: request.quality.pixelSize.width) ?? request.quality.pixelSize,
            duration: request.duration,
            watermark: false
        )
        let job = FinishJob(
            master: ClipStorage.url(for: masterName),
            finish: request.finish,
            drawsWatermark: request.watermark,
            tuning: LookTuning(templateID: request.template.id),
            // A design has no camera move of its own, so later edits find neither time nor motion.
            thumbnailTime: request.set.map { PhotoSet.steadyTime(templateID: $0.plan.set.templateID) } ?? MotionEngine.thumbnailTime(for: config),
            // The print moves with the picture and keeps off the photo's faces (amendment P.5),
            // exactly as every later re-finish of the clip will draw it.
            motionConfig: request.set == nil ? config : nil,
            print: request.photoInfo.print
        )

        // The render makes the master, then the finish and the thumbnail. Each is written to a
        // temporary file that only moves into the library once complete, so a kill mid-render
        // never leaves a half-written video behind.
        let masterPartialURL = ClipStorage.temporaryURL(for: masterName)
        let renderProgress = ProgressBox()
        let render = Task.detached(priority: .userInitiated) {
            do {
                // The master is 60% of the render when a finish follows, and all of it otherwise.
                let report: @Sendable (Double) -> Void = { renderProgress.value = needsFinish ? 0.6 * $0 : 0.99 * $0 }
                if let set = request.set {
                    try await Self.renderSet(set, size: settings.size, to: masterPartialURL, progress: report)
                } else {
                    let silent = request.music == nil ? masterPartialURL : ClipStorage.temporaryURL(for: "silent-\(id).mp4")
                    defer { if request.music != nil { try? FileManager.default.removeItem(at: silent) } }
                    try await VideoRenderer.render(
                        image: request.image,
                        depth: request.depth,
                        config: config,
                        settings: settings,
                        to: silent,
                        progress: report
                    )
                    if let music = request.music { try await SetSound.add(music, to: silent, seconds: request.duration, out: masterPartialURL) }
                }
                try Task.checkCancellation()
                try ClipStorage.moveIntoLibrary(masterPartialURL, as: masterName)
                try await Self.finishMaster(
                    job,
                    videoFileName: needsFinish ? videoName : nil,
                    thumbnailFileName: thumbName,
                    progress: { renderProgress.value = 0.6 + 0.4 * $0 }
                )
                renderProgress.value = 1
            } catch {
                renderProgress.fail() // stop the progress loop so the error surfaces right away
                throw error
            }
        }

        do {
            var displayed = 0.0
            while !renderProgress.failed {
                try Task.checkCancellation()
                let made = renderProgress.value
                displayed = max(displayed, made)
                report(.stage(for: displayed), displayed)
                if made >= 1 { break }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            try await render.value
            try Task.checkCancellation()
            report(.finishing, 1)
        } catch {
            // Let the render stop before cleaning up, so no file it was about to move in
            // lands in the library afterwards.
            render.cancel()
            _ = await render.result
            for name in [masterName, finishedNames.video, thumbName] {
                try? FileManager.default.removeItem(at: ClipStorage.temporaryURL(for: name))
            }
            ClipStorage.remove([masterName, videoName, thumbName])
            throw error
        }

        return GenerationOutput(
            videoFileName: videoName,
            thumbnailFileName: thumbName,
            masterFileName: masterName,
            finishData: request.finish.isIdentity ? nil : request.finish.encoded(),
            duration: request.duration,
            pixelSize: request.set?.size(short: request.quality.pixelSize.width) ?? request.quality.pixelSize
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

/// A thread-safe flag that is only ever raised.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false

    var isRaised: Bool { lock.withLock { raised } }

    func raise() { lock.withLock { raised = true } }
}
