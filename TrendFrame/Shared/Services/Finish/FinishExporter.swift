import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// One finish to render from a master, as the generation service and `FinishCoordinator` hand it
/// over. Everything in it is a snapshot taken when the job starts.
struct FinishJob: Sendable {
    /// The clean master every render starts from. It is only ever read.
    let master: URL
    let finish: ClipFinish
    /// `!isPro && !clip.masterIsWatermarked`, decided when the job starts. The watermark is
    /// never part of the finish.
    let drawsWatermark: Bool
    /// From the clip's template (`LookTuning(templateID:)`).
    let tuning: LookTuning
    /// The template's thumbnail moment, normalized (`MotionEngine.thumbnailTime(for:)`), or 0.5
    /// when the template is unknown.
    let thumbnailTime: Double
    /// The template's motion, so Old photo's print moves with the picture (amendment P.3); nil
    /// when the template is unknown or the look ignores it.
    var motionConfig: ModelConfig? = nil
    /// The photo's faces and print seed (`ClipPhotoInfo.print`): where Old photo's marks go.
    var print: PrintContext = .none

    /// The renderer for `master` at `renderSize`: this job's finish by default, or `finish` and
    /// `drawsWatermark` when a caller draws something else (the readability check draws the look
    /// alone). Every renderer made for a clip comes through here, so the composition, the export,
    /// the stills and the thumbnails all draw the same print (amendment P.5).
    func renderer(for master: MasterInfo, renderSize: CGSize, finish: ClipFinish? = nil,
                  drawsWatermark: Bool? = nil) -> FinishRenderer {
        FinishRenderer(finish: finish ?? self.finish, drawsWatermark: drawsWatermark ?? self.drawsWatermark,
                       master: master, renderSize: renderSize, tuning: tuning,
                       motion: PictureMotion(config: motionConfig, frameCount: master.frameCount), print: print)
    }
}

enum FinishError: LocalizedError {
    /// The master is gone or can't be read. Editing is disabled for the clip.
    case masterMissing
    /// The volume is short of space by about `neededMB` (decimal megabytes).
    case lowStorage(neededMB: Int)
    case readFailed(String)
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .masterMissing: "The original video is missing, so this clip can't be edited."
        case .lowStorage(let megabytes): "Not enough storage to save your edit. Free up about \(megabytes) MB."
        case .readFailed(let reason): "Couldn't read the original video (\(reason))."
        case .writeFailed(let reason): "Couldn't save the video (\(reason))."
        }
    }
}

/// Renders a finish from a master: the finished MP4, its thumbnail, stills for the editor's look
/// cards, and the readability check that decides the text's backdrop.
///
/// Everything goes through `FinishComposition`, the composition the editor previews with, so
/// the saved file shows what the user saw: the export reads the composition through
/// `AVAssetReaderVideoCompositionOutput` and the stills through `AVAssetImageGenerator`. Frame
/// timing and count are the master's own, and its sound is copied through untouched.
///
/// The render runs on the GPU, which iOS refuses to apps in the background, so callers cancel
/// a job when the app leaves the foreground and run it again on return.
enum FinishExporter {
    /// Free bytes on the volume the export writes to. Tests and the Catalyst harness (check C8)
    /// replace it to simulate a full disk.
    static var capacityProvider: @Sendable () -> Int64 = {
        let values = try? FileManager.default.temporaryDirectory
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        // Unknown: don't block the export on a guess. A full disk still fails it, as lowStorage.
        return values?.volumeAvailableCapacityForImportantUsage ?? .max
    }

    // MARK: - Video

    /// Renders `job` to an MP4 at `url` (removed first if it exists; removed again if the export
    /// fails or is cancelled). Reports 0...1 progress at most 20 times a second.
    ///
    /// The file is the master's size when that is a full-size 9:16 frame, otherwise 1080×1920
    /// (`FinishComposition.exportRenderSize`). H.264 High at w·h·6 bits per second (w·h·9 for Old
    /// photo, whose grain is high-entropy), tagged BT.709.
    static func exportVideo(_ job: FinishJob, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let (asset, master) = try await open(job.master)
        try checkStorage(master: master, look: job.finish.look)
        let size = FinishComposition.exportRenderSize(for: master)
        let renderer = job.renderer(for: master, renderSize: size)
        // Old photo's layers are built for this size, and a 4K export's (about 33 MB for the
        // marks alone) are dropped when it ends, however it ends.
        defer { if size.height >= 3840 { OldPhotoLook.purge(renderSize: size) } }
        let composition = try await FinishComposition.make(asset: asset, master: master, renderSize: size,
                                                           renderer: { renderer })
        try Task.checkCancellation()

        // The reader gives the finished frames, already in the encoder's format and tagged BT.709.
        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: asset) } catch { throw FinishError.readFailed(error.localizedDescription) }
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else { throw FinishError.masterMissing }
        let frames = AVAssetReaderVideoCompositionOutput(videoTracks: [videoTrack], videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            AVVideoColorPropertiesKey: FinishComposition.bt709ColorProperties,
        ])
        frames.videoComposition = composition
        frames.alwaysCopiesSampleData = false
        guard reader.canAdd(frames) else { throw FinishError.readFailed("can't read the video track") }
        reader.add(frames)

        // The writer encodes them.
        try? FileManager.default.removeItem(at: url)
        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: url, fileType: .mp4) } catch {
            throw FinishError.writeFailed(error.localizedDescription)
        }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate(for: size, look: job.finish.look),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
            AVVideoColorPropertiesKey: FinishComposition.bt709ColorProperties,
        ])
        video.expectsMediaDataInRealTime = false
        guard writer.canAdd(video) else { throw FinishError.writeFailed("can't add the video") }
        writer.add(video)

        // The sound, copied as it is stored, when the master has any.
        var sound: (output: AVAssetReaderTrackOutput, input: AVAssetWriterInput)?
        if master.hasAudio, let audioTrack = try await asset.loadTracks(withMediaType: .audio).first {
            let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            let format = try await audioTrack.load(.formatDescriptions).first
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
            input.expectsMediaDataInRealTime = false
            if reader.canAdd(output), writer.canAdd(input) {
                reader.add(output)
                writer.add(input)
                sound = (output, input)
            }
        }

        // Typewriter's first partial layers, drawn before the reader starts pulling frames.
        renderer.prefetchTypewriterLayers(frames: 0..<8)
        guard reader.startReading() else {
            throw FinishError.readFailed(reader.error?.localizedDescription ?? "start")
        }
        guard writer.startWriting() else {
            reader.cancelReading()
            try? FileManager.default.removeItem(at: url)
            throw writeError(writer, master: master, look: job.finish.look)
        }
        writer.startSession(atSourceTime: .zero)
        // The sound runs on its own queue while the frames are copied below: the writer
        // interleaves the two, so neither may wait for the other to end.
        let audio = sound.map { AudioPassthrough(output: $0.output, input: $0.input) }
        audio?.start()

        do {
            let total = master.frameCount
            var appended = 0
            var lastReport = -Double.infinity
            while let sample = frames.copyNextSampleBuffer() {
                try Task.checkCancellation()
                while !video.isReadyForMoreMediaData {
                    if writer.status == .failed { throw writeError(writer, master: master, look: job.finish.look) }
                    try await Task.sleep(nanoseconds: 2_000_000)
                }
                guard video.append(sample) else { throw writeError(writer, master: master, look: job.finish.look) }
                appended += 1
                if appended % 8 == 0 { renderer.prefetchTypewriterLayers(frames: appended..<appended + 8) }
                let now = ProcessInfo.processInfo.systemUptime
                if now - lastReport >= 0.05 {
                    progress(min(Double(appended) / Double(total), 1))
                    lastReport = now
                }
            }
            try Task.checkCancellation()
            if reader.status == .failed {
                throw FinishError.readFailed(reader.error?.localizedDescription ?? "decode")
            }
            video.markAsFinished()
            if let audio {
                let copied = await withTaskCancellationHandler { await audio.finished() } onCancel: { audio.stop() }
                try Task.checkCancellation()
                if !copied { throw writeError(writer, master: master, look: job.finish.look) }
            }
            try await finishWriting(writer, master: master, look: job.finish.look)
            progress(1)
        } catch {
            audio?.stop()
            reader.cancelReading()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    // MARK: - Stills

    /// The clip's thumbnail: the finish at 540×960 at its rest time (when the text is fully in;
    /// `restSeconds`), written as a JPEG at quality 0.82.
    static func writeThumbnail(_ job: FinishJob, to url: URL) async throws {
        let (asset, master) = try await open(job.master)
        let image = try await still(job, asset: asset, master: master, atSeconds: restSeconds(job, master: master),
                                    size: CGSize(width: 540, height: 960))
        do { try VideoRenderer.writeJPEG(image, to: url, quality: 0.82) } catch {
            throw FinishError.writeFailed("thumbnail")
        }
    }

    /// One frame of the finish, the frame shown `seconds` in, rendered at `size` (aspect-filled):
    /// the editor's look cards, and anything else that shows a finished still.
    static func still(_ job: FinishJob, atSeconds seconds: Double, size: CGSize) async throws -> CGImage {
        let (asset, master) = try await open(job.master)
        return try await still(job, asset: asset, master: master, atSeconds: seconds, size: size)
    }

    private static func still(_ job: FinishJob, asset: AVAsset, master: MasterInfo, atSeconds seconds: Double,
                              size: CGSize) async throws -> CGImage {
        let renderer = job.renderer(for: master, renderSize: size)
        let composition = try await FinishComposition.make(asset: asset, master: master, renderSize: size,
                                                           renderer: { renderer })
        let generator = stillGenerator(asset, composition: composition)
        return try await image(from: generator, frame: frameIndex(atSeconds: seconds, master: master), master: master)
    }

    /// The rest time, in seconds: the template's thumbnail moment, but never before the text has
    /// settled nor inside the loop's out-fade (`TextAnimation.restSeconds`). Thumbnails, look
    /// cards, the paused editor and the Reduce Motion poster all show it.
    static func restSeconds(_ job: FinishJob, master: MasterInfo) -> Double {
        let graphemes = job.finish.text.map { $0.content.count } ?? 0
        let settle = job.finish.text.map { TextAnimation.settleSeconds($0.animation, graphemes: graphemes) } ?? 0
        return TextAnimation.restSeconds(clipSeconds: master.seconds, thumbnailTime: job.thumbnailTime, settle: settle)
    }

    // MARK: - Readability (§7)

    /// Whether the text needs the scrim to read on this master and look: `.scrim` when its fill
    /// contrasts less than 3:1 with the video under the text block on any of 5 frames, else
    /// `.none`. Outline and Label carry their own contrast and are never checked.
    ///
    /// The frames are master + look with the text off, at t = 0.2, 0.35, 0.5, 0.65 and 0.8 of
    /// the loop, rendered through the composition at 270×480. The video color B is the mean
    /// sRGB color of the glyph block. The contrast is taken against B with the style's own
    /// backing composited over it (`readabilityContrast`). A master that can't be read keeps
    /// the text's current backdrop.
    static func decideBackdrop(_ job: FinishJob) async -> TextBackdrop {
        guard let text = job.finish.text else { return .none }
        let preset = TextStylePreset.preset(text.style)
        guard preset.treatment == .legibility || preset.treatment == .neon else { return .none }
        let layout = TextLayout.make(text.content, preset: preset)
        guard !layout.lines.isEmpty, let (asset, master) = try? await open(job.master) else { return text.backdrop }

        let size = CGSize(width: 270, height: 480)
        let lookOnly = job.renderer(for: master, renderSize: size, finish: ClipFinish(look: job.finish.look),
                                    drawsWatermark: false)
        guard let composition = try? await FinishComposition.make(asset: asset, master: master, renderSize: size,
                                                                  renderer: { lookOnly })
        else { return text.backdrop }
        let generator = stillGenerator(asset, composition: composition)
        let block = layout.glyphBlockRect(for: text)
        var lowest = Double.infinity
        for fraction in [0.2, 0.35, 0.5, 0.65, 0.8] {
            let frame = frameIndex(atSeconds: fraction * master.seconds, master: master)
            guard let image = try? await image(from: generator, frame: frame, master: master),
                  let backdrop = meanColor(of: image, in: block)
            else { return text.backdrop }
            lowest = min(lowest, readabilityContrast(color: text.color, treatment: preset.treatment, over: backdrop))
        }
        return lowest < 3 ? .scrim : .none
    }

    /// The WCAG contrast of text in `color` over the video color `backdrop` (sRGB-encoded),
    /// counting the backing the style draws itself:
    /// - Clean, Bold and Classic (the legibility shadow): the fill against the partner P at
    ///   α 0.38 (dark P) or 0.45 (light P) composited over the backdrop, the shadow's halo.
    /// - Neon: its core, mix(G, white, 0.70), against black at α 0.35 over the backdrop, its
    ///   dark backing. G is the swatch, or white for Ink.
    /// - Outline and Label: infinite; their stroke and pill carry the contrast.
    static func readabilityContrast(color: HexColor, treatment: TextTreatment,
                                    over backdrop: (Double, Double, Double)) -> Double {
        switch treatment {
        case .legibility:
            let partner = ColorMath.partner(for: color)
            let halo = ColorMath.composite(partner, alpha: partner == Swatch.ink.hex ? 0.38 : 0.45, over: backdrop)
            return ColorMath.contrast(ColorMath.relativeLuminance(color), ColorMath.relativeLuminance(halo))
        case .neon:
            let glow = color == Swatch.ink.hex ? Swatch.white.hex : color
            let core = ColorMath.mix(glow, Swatch.white.hex, 0.70)
            let backing = ColorMath.composite(HexColor(0x000000), alpha: 0.35, over: backdrop)
            return ColorMath.contrast(ColorMath.relativeLuminance((core.r, core.g, core.b)),
                                      ColorMath.relativeLuminance(backing))
        case .outline, .label:
            return .infinity
        }
    }

    // MARK: - Storage

    /// Throws `lowStorage` unless the volume has room for the export: twice the expected file
    /// (the new file, plus slack for the encoder) and 100 MB to spare.
    static func checkStorage(master: MasterInfo, look: LookID) throws {
        let needed = storageNeeded(master: master, look: look)
        let available = capacityProvider()
        if available < needed { throw FinishError.lowStorage(neededMB: megabytes(needed - available)) }
    }

    /// 2 × (bitrate × seconds / 8) + 100 MB, for the export of `master` in `look`.
    static func storageNeeded(master: MasterInfo, look: LookID) -> Int64 {
        let size = FinishComposition.exportRenderSize(for: master)
        let fileBytes = Double(bitrate(for: size, look: look)) * master.seconds / 8
        return Int64((2 * fileBytes).rounded(.up)) + 100_000_000
    }

    /// The export's average bitrate: w·h·6 bits per second (≈ 12 Mbps at 1080p, like the
    /// masters), or w·h·9 for Old photo, whose grain needs the extra bits.
    static func bitrate(for size: CGSize, look: LookID) -> Int {
        Int(size.width) * Int(size.height) * (look.resolved == .oldPhoto ? 9 : 6)
    }

    // MARK: - Helpers

    /// The master as an asset, with its track facts. A file that is missing or that AVFoundation
    /// can't read is `masterMissing`: there is nothing to finish.
    private static func open(_ url: URL) async throws -> (AVURLAsset, MasterInfo) {
        guard FileManager.default.fileExists(atPath: url.path) else { throw FinishError.masterMissing }
        let asset = AVURLAsset(url: url)
        do {
            return (asset, try await MasterInfo.load(asset))
        } catch {
            try Task.checkCancellation()
            throw FinishError.masterMissing
        }
    }

    /// A generator that renders exactly the frame asked for, through `composition`.
    private static func stillGenerator(_ asset: AVAsset, composition: AVVideoComposition) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.videoComposition = composition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return generator
    }

    /// Frame `frame` through the generator. It is asked for at the frame's own time, so the
    /// composition sees the same frame index the export gives it.
    private static func image(from generator: AVAssetImageGenerator, frame: Int, master: MasterInfo) async throws -> CGImage {
        do {
            return try await generator.image(at: master.time(ofFrame: frame)).image
        } catch {
            try Task.checkCancellation()
            throw FinishError.readFailed(error.localizedDescription)
        }
    }

    /// The frame shown `seconds` in.
    private static func frameIndex(atSeconds seconds: Double, master: MasterInfo) -> Int {
        master.frameIndex(at: CMTime(seconds: max(seconds, 0), preferredTimescale: 90_000))
    }

    /// The mean sRGB-encoded color of `image` inside `rect` (normalized, y down), or nil when
    /// the rect holds no pixel.
    private static func meanColor(of image: CGImage, in rect: CGRect) -> (Double, Double, Double)? {
        let width = image.width, height = image.height
        guard width > 0, height > 0,
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: FinishContext.sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = ctx.data
        else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // Bitmap rows run top to bottom, like the rect's y.
        let x0 = max(0, Int((rect.minX * CGFloat(width)).rounded(.down)))
        let x1 = min(width, Int((rect.maxX * CGFloat(width)).rounded(.up)))
        let y0 = max(0, Int((rect.minY * CGFloat(height)).rounded(.down)))
        let y1 = min(height, Int((rect.maxY * CGFloat(height)).rounded(.up)))
        guard x1 > x0, y1 > y0 else { return nil }
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var sum = (0.0, 0.0, 0.0)
        for y in y0..<y1 {
            let row = pixels + y * width * 4
            for x in x0..<x1 {
                sum.0 += Double(row[x * 4])
                sum.1 += Double(row[x * 4 + 1])
                sum.2 += Double(row[x * 4 + 2])
            }
        }
        let count = Double((x1 - x0) * (y1 - y0)) * 255
        return (sum.0 / count, sum.1 / count, sum.2 / count)
    }

    /// Ends the file. The GPU part is done by now, so this may finish in the background.
    private static func finishWriting(_ writer: AVAssetWriter, master: MasterInfo, look: LookID) async throws {
        #if canImport(UIKit)
        let assertion = await BackgroundAssertion(name: "TrendFrame.finish")
        await writer.finishWriting()
        await assertion.end()
        #else
        await writer.finishWriting()
        #endif
        guard writer.status == .completed else { throw writeError(writer, master: master, look: look) }
    }

    /// The writer's failure as a `FinishError`: a full disk is `lowStorage`, like the pre-flight.
    private static func writeError(_ writer: AVAssetWriter, master: MasterInfo, look: LookID) -> FinishError {
        guard let error = writer.error else { return .writeFailed("unknown") }
        if isDiskFull(error) {
            let short = storageNeeded(master: master, look: look) - max(0, capacityProvider())
            return .lowStorage(neededMB: megabytes(max(short, 0)))
        }
        return .writeFailed(error.localizedDescription)
    }

    /// Whether `error`, or any error under it, says the disk is full.
    private static func isDiskFull(_ error: Error) -> Bool {
        var next: NSError? = error as NSError
        while let error = next {
            switch (error.domain, error.code) {
            case (AVFoundationErrorDomain, AVError.Code.diskFull.rawValue),
                 (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError),
                 (NSPOSIXErrorDomain, Int(ENOSPC)):
                return true
            default:
                next = error.userInfo[NSUnderlyingErrorKey] as? NSError
            }
        }
        return false
    }

    /// Decimal megabytes, rounded up, at least 1.
    private static func megabytes(_ bytes: Int64) -> Int {
        max(1, Int((Double(bytes) / 1_000_000).rounded(.up)))
    }
}

// MARK: - Sound

/// Copies the master's sound into the new file untouched, on its own queue, while the export's
/// frame loop runs. `stop()` ends it for good, so nothing is appended once the writer is
/// cancelled.
private final class AudioPassthrough: @unchecked Sendable {
    private let output: AVAssetReaderTrackOutput
    private let input: AVAssetWriterInput
    private let queue = DispatchQueue(label: "TrendFrame.finish.audio")
    private let lock = NSLock()
    /// Every sample was copied, or the copy stopped or failed.
    private var isDone = false
    private var succeeded = true
    private var waiter: CheckedContinuation<Bool, Never>?

    init(output: AVAssetReaderTrackOutput, input: AVAssetWriterInput) {
        self.output = output
        self.input = input
    }

    func start() {
        input.requestMediaDataWhenReady(on: queue) { [self] in pump() }
    }

    /// Whether every sample was copied, once the copy is over.
    func finished() async -> Bool {
        await withCheckedContinuation { continuation in
            lock.lock()
            if isDone {
                let result = succeeded
                lock.unlock()
                continuation.resume(returning: result)
            } else {
                waiter = continuation
                lock.unlock()
            }
        }
    }

    /// Ends the copy without finishing it (the export failed or was cancelled).
    func stop() {
        lock.lock()
        let pending = end(succeeded: false)
        lock.unlock()
        pending?.resume(returning: false)
    }

    private func pump() {
        lock.lock()
        var pending: CheckedContinuation<Bool, Never>?
        while !isDone, input.isReadyForMoreMediaData {
            guard let sample = output.copyNextSampleBuffer() else {
                input.markAsFinished()
                pending = end(succeeded: true)
                break
            }
            if !input.append(sample) { pending = end(succeeded: false) }
        }
        let result = succeeded
        lock.unlock()
        pending?.resume(returning: result)
    }

    /// Marks the copy over; returns the waiter to resume once the lock is released. Call with
    /// the lock held.
    private func end(succeeded result: Bool) -> CheckedContinuation<Bool, Never>? {
        guard !isDone else { return nil }
        isDone = true
        succeeded = result
        defer { waiter = nil }
        return waiter
    }
}

// MARK: - Background time

#if canImport(UIKit)
/// Keeps the app running while the export ends its file, should the user leave the app then.
@MainActor
private final class BackgroundAssertion {
    private var identifier: UIBackgroundTaskIdentifier = .invalid

    init(name: String) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            self?.end()
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
#endif
