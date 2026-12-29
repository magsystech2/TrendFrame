import AVFoundation
import CoreGraphics
import CoreImage
import Foundation

/// A copy of a video or song someone chose. The file goes when nothing needs it any more.
final class SetClipFile: Sendable {
    let url: URL
    init(_ url: URL) { self.url = url }
    deinit { try? FileManager.default.removeItem(at: url) }
}

/// One video for a design: how it lies, and how long it runs.
struct SetClip: Sendable {
    let file: SetClipFile
    /// Upright.
    let size: CGSize
    /// Turns the stored picture upright, with its corner at zero.
    let transform: CGAffineTransform
    let duration: Double
    /// When it was filmed.
    let taken: Date?

    static func read(_ file: SetClipFile) async throws -> SetClip {
        let asset = AVURLAsset(url: file.url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw PhotoSetError.photos }
        let (natural, turn, range) = try await track.load(.naturalSize, .preferredTransform, .timeRange)
        let shown = CGRect(origin: .zero, size: natural).applying(turn)
        guard shown.width >= 2, shown.height >= 2, range.end.isNumeric, range.end.seconds > 0 else { throw PhotoSetError.photos }
        let made = try? await asset.load(.creationDate)
        return SetClip(file: file, size: shown.size,
                       transform: turn.concatenating(CGAffineTransform(translationX: -shown.minX, y: -shown.minY)),
                       duration: range.end.seconds, taken: try? await made?.load(.dateValue))
    }

    /// The picture in the middle, for the strip and to find faces in.
    func still(maxPixels: Int) async -> CGImage? {
        let maker = AVAssetImageGenerator(asset: AVURLAsset(url: file.url))
        maker.appliesPreferredTrackTransform = true
        maker.maximumSize = CGSize(width: maxPixels, height: maxPixels)
        return try? await maker.image(at: CMTime(seconds: duration / 2, preferredTimescale: 600)).image
    }
}

/// Hands out a clip's pictures in order, upright, in standard color, and no larger than needed.
/// A clip that ends too soon holds its last picture.
final class SetClipFrames {
    private let asset: AVURLAsset
    private let track: AVAssetTrack
    private let composition: AVMutableVideoComposition
    private let start: Double
    private let end: Double
    /// Where reading starts: at first, or again after it stopped.
    private var from: Double
    private var source: (reader: AVAssetReader, output: AVAssetReaderVideoCompositionOutput, queue: DispatchQueue)?
    private var shown: CIImage?
    private var next: (time: Double, image: CIImage)?
    private var ended = false
    private var stalls = 0

    /// `start` can be past the end; the last picture is shown then.
    init(_ clip: SetClip, from start: Double, length: Double, filling size: CGSize) async throws {
        self.start = start
        asset = AVURLAsset(url: clip.file.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw PhotoSetError.photos }
        self.track = track
        let whole = try await asset.load(.duration)

        // A little over what fills the frame, for the slow drift.
        let grow = min(1, max(size.width / clip.size.width, size.height / clip.size.height) * 1.1)
        func even(_ length: Double) -> Double { max(2, (length * grow / 2).rounded() * 2) }
        let fit = CGSize(width: even(clip.size.width), height: even(clip.size.height))
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        layer.setTransform(clip.transform.concatenating(CGAffineTransform(scaleX: fit.width / clip.size.width, y: fit.height / clip.size.height)), at: .zero)
        let step = AVMutableVideoCompositionInstruction()
        step.timeRange = CMTimeRange(start: .zero, duration: whole)
        step.layerInstructions = [layer]
        composition = AVMutableVideoComposition()
        composition.instructions = [step]
        composition.renderSize = fit
        composition.frameDuration = CMTime(value: 1, timescale: 30)
        // HDR clips come out in standard color.
        composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

        from = max(0, min(start, whole.seconds - 0.4))
        end = min(whole.seconds, max(start + length, from + 0.4))
        try open()
    }

    private func open() throws {
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 600), end: CMTime(seconds: end, preferredTimescale: 600))
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        output.videoComposition = composition
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw PhotoSetError.photos }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? PhotoSetError.photos }
        source = (reader, output, DispatchQueue(label: "SetClipFrames", qos: .userInitiated))
    }

    deinit { source?.reader.cancelReading() }

    /// The next picture. If reading stops for good, starts again from the last one, twice at most.
    private func read() throws -> CMSampleBuffer? {
        while let source {
            do { return try source.output.nextSample(of: source.reader, on: source.queue) } catch {
                self.source = nil // still waiting for its picture, so it is left alone
                stalls += 1
                guard stalls < 3 else { throw error }
                try open()
            }
        }
        return nil
    }

    /// The picture `seconds` after the start. Ask in order.
    func picture(at seconds: Double) throws -> CIImage {
        let now = start + seconds + 0.004
        while !ended, next.map({ $0.time <= now }) ?? true {
            if let next { shown = next.image }
            next = nil
            guard let sample = try read() else {
                ended = true
                if let reader = source?.reader, reader.status == .failed { throw reader.error ?? PhotoSetError.photos }
                break
            }
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            from = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            // Kept as the numbers they are, like the values in the app's masters.
            next = (from,
                    CIImage(cvPixelBuffer: buffer, options: [.colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!]))
        }
        guard let image = shown ?? next?.image else { throw PhotoSetError.photos }
        return image
    }
}

/// The sound of a video: its clips, if they are to be heard, and the music under them.
struct SetSound {
    let asset: AVAsset
    let tracks: [AVAssetTrack]
    let mix: AVAudioMix

    private static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 48_000) }

    /// Nil when there is nothing to hear.
    static func make(_ job: PhotoSetJob) async throws -> SetSound? {
        let whole = AVMutableComposition()
        var tracks: [AVAssetTrack] = [], volumes: [AVMutableAudioMixInputParameters] = []
        if job.sound, let made = try await clips(job, in: whole) { tracks.append(made.0); volumes.append(made.1) }
        // Quieter when someone may be talking over it.
        if let music = job.music { let made = try await song(music, volume: tracks.isEmpty ? 1 : 0.3, seconds: job.plan.duration, in: whole); tracks.append(made.0); volumes.append(made.1) }
        guard !tracks.isEmpty else { return nil }
        let mix = AVMutableAudioMix()
        mix.inputParameters = volumes
        return SetSound(asset: whole, tracks: tracks, mix: mix)
    }

    private static func clips(_ job: PhotoSetJob, in whole: AVMutableComposition) async throws -> (AVAssetTrack, AVMutableAudioMixInputParameters)? {
        let plan = job.plan
        guard let track = whole.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        let volume = AVMutableAudioMixInputParameters(track: track)
        var any = false
        for run in plan.runs {
            guard let clip = job.photos[plan.pictures[run.lowerBound]].clip else { continue }
            let asset = AVURLAsset(url: clip.file.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let source = try await asset.loadTracks(withMediaType: .audio).first else { continue }
            let heard = try await source.load(.timeRange), part = plan.part(run.lowerBound, of: clip.duration)
            let from = max(heard.start.seconds, part)
            let start = plan.starts[run.lowerBound] + from - part, end = plan.starts[run.upperBound] + plan.slots[run.upperBound].length
            let length = min(end - start, heard.end.seconds - from)
            guard length > 0.1 else { continue }
            try track.insertTimeRange(CMTimeRange(start: time(from), duration: time(length)), of: source, at: time(start))
            // Short fades, so a cut never clicks.
            let fade = min(0.05, length / 4)
            volume.setVolumeRamp(fromStartVolume: 0, toEndVolume: 1, timeRange: CMTimeRange(start: time(start), duration: time(fade)))
            volume.setVolumeRamp(fromStartVolume: 1, toEndVolume: 0, timeRange: CMTimeRange(start: time(start + length - fade), duration: time(fade)))
            any = true
        }
        if !any { whole.removeTrack(track) }
        return any ? (track, volume) : nil
    }

    private static func song(_ file: SetClipFile, volume: Float, seconds: Double, in whole: AVMutableComposition) async throws -> (AVAssetTrack, AVMutableAudioMixInputParameters) {
        let asset = AVURLAsset(url: file.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let source = try await asset.loadTracks(withMediaType: .audio).first,
              let track = whole.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw PhotoSetError.music }
        let song = try await source.load(.timeRange)
        guard song.duration.isNumeric, song.duration.seconds > 0.2 else { throw PhotoSetError.music }
        var at = 0.0
        while at < seconds - 0.01 {
            let length = min(song.duration.seconds, seconds - at)
            try track.insertTimeRange(CMTimeRange(start: song.start, duration: time(length)), of: source, at: time(at))
            at += length
        }
        let parameters = AVMutableAudioMixInputParameters(track: track), fade = min(1.2, seconds / 4)
        parameters.setVolume(volume, at: .zero)
        parameters.setVolumeRamp(fromStartVolume: volume, toEndVolume: 0, timeRange: CMTimeRange(start: time(seconds - fade), duration: time(fade)))
        return (track, parameters)
    }

    /// Copies a silent video to `out` with `music` under it. The picture isn't encoded again.
    static func add(_ music: SetClipFile, to video: URL, seconds: Double, out: URL) async throws {
        let whole = AVMutableComposition(), mix = AVMutableAudioMix()
        let made = try await song(music, volume: 1, seconds: seconds, in: whole)
        mix.inputParameters = [made.1]
        let (sound, heard) = try SetSound(asset: whole, tracks: [made.0], mix: mix).output(seconds: seconds)
        let asset = AVURLAsset(url: video)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw PhotoSetError.writing }
        let reader = try AVAssetReader(asset: asset), pictures = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        guard reader.canAdd(pictures) else { throw PhotoSetError.writing }
        reader.add(pictures)
        let writer = try AVAssetWriter(outputURL: out, fileType: .mp4)
        let frames = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: try await track.load(.formatDescriptions).first)
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: aac)
        for input in [frames, audio] {
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw PhotoSetError.writing }
            writer.add(input)
        }
        guard reader.startReading(), sound.startReading(), writer.startWriting() else { throw PhotoSetError.writing }
        writer.startSession(atSourceTime: .zero)
        let feeds = [AudioPassthrough(output: pictures, input: frames), AudioPassthrough(output: heard, input: audio)]
        feeds.forEach { $0.start() }
        let fed = await withTaskCancellationHandler {
            var all = true
            for feed in feeds { all = await feed.finished() && all }
            return all
        } onCancel: { feeds.forEach { $0.stop() } }
        guard fed, !Task.isCancelled, reader.status != .failed, sound.status != .failed else {
            [reader, sound].forEach { $0.cancelReading() }
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: out)
            try Task.checkCancellation()
            throw PhotoSetError.writing
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw PhotoSetError.writing }
    }

    static let aac: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 160_000]

    /// Reads it from the start of the video to its end, silence included.
    func output(seconds: Double) throws -> (AVAssetReader, AVAssetReaderAudioMixOutput) {
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = CMTimeRange(start: .zero, duration: Self.time(seconds))
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        output.audioMix = mix
        guard reader.canAdd(output) else { throw PhotoSetError.writing }
        reader.add(output)
        return (reader, output)
    }
}
