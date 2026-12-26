import AVFoundation
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Vision

/// One photo for a design, ready to draw: upright, with the point a crop keeps in. For a video,
/// `image` is only a still of it.
struct SetPhoto: @unchecked Sendable {
    let image: CGImage
    var focus = CGPoint(x: 0.5, y: 0.5)
    var clip: SetClip?

    /// Reads a photo upright and no larger than `maxPixels`, without decoding it at full size first.
    static func read(_ data: Data, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels, kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    /// The middle of the faces, from the top left, so a crop keeps everyone in.
    static func faces(_ picture: CGImage) -> CGPoint? {
        let look = VNDetectFaceRectanglesRequest()
        guard (try? VNImageRequestHandler(cgImage: picture).perform([look])) != nil,
              let boxes = look.results?.map(\.boundingBox), let first = boxes.first else { return nil }
        let all = boxes.dropFirst().reduce(first) { $0.union($1) }
        return CGPoint(x: all.midX, y: 1 - all.midY)
    }

    /// When a camera took it.
    static func taken(_ data: Data) -> Date? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = all[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String else { return nil }
        let reader = DateFormatter()
        (reader.locale, reader.dateFormat) = (Locale(identifier: "en_US_POSIX"), "yyyy:MM:dd HH:mm:ss")
        return reader.date(from: text)
    }
}

/// A design with its words, laid out in time.
struct PhotoSetPlan: Sendable {
    let set: PhotoSet
    let slots: [PhotoSet.Slot]
    /// Which photo each place shows. Fewer photos come round again.
    let pictures: [Int]
    let starts: [Double]
    let duration: Double
    let layers: [SetWords.Layer]

    init(_ set: PhotoSet, texts: [String], photos: Int) {
        self.set = set
        let slots = set.slots(texts)
        var starts: [Double] = [], now = 0.0
        for slot in slots { starts.append(now); now += slot.length }
        (self.slots, self.starts, duration) = (slots, starts, now)
        pictures = set.pictures(texts).map { $0 % max(1, photos) }

        var layers: [SetWords.Layer] = []
        func add(_ line: PhotoSet.Line, _ text: String, from: Int, places: Int) {
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, slots.indices.contains(from) else { return }
            // Words for one place leave with it; the others stay for the whole video.
            var start = places == 1 ? starts[from] : 0
            let end = places == 1 ? starts[from] + slots[from].length : now
            if let delay = line.delay { start += min(delay, (end - start) / 2) }
            layers.append(SetWords.Layer(id: layers.count, text: text, y: line.y, size: line.back == .photo ? line.size : PhotoSet.fit(text, line),
                                         face: line.face, color: line.color, back: line.back, motion: line.motion, start: start, end: end))
        }
        for (at, line) in set.lines.enumerated() {
            let text = texts.indices.contains(at) ? texts[at] : line.text
            switch set {
            case .bigWords:
                for (place, word) in PhotoSet.words(text).enumerated() { add(line, word.uppercased(), from: place, places: 1) }
            case .threeWords:
                add(line, text, from: at, places: 1)
                // All three together at the end.
                var last = line
                last.y = 0.32 + 0.14 * Double(at)
                add(last, text, from: 3, places: 1)
            default:
                add(line, text, from: line.from < 0 ? slots.count + line.from : line.from, places: line.places)
            }
        }
        self.layers = layers
    }

    /// The places that show one picture without a break, such as words over a photo and then the
    /// photo itself. A clip plays on through them.
    var runs: [ClosedRange<Int>] {
        var runs: [ClosedRange<Int>] = []
        for (at, slot) in slots.enumerated() {
            if slot.again, let last = runs.last { runs[runs.count - 1] = last.lowerBound...at } else { runs.append(at...at) }
        }
        return runs
    }

    /// Where in a clip this long a place starts: a run shows its middle, or all of a shorter one.
    func part(_ index: Int, of duration: Double) -> Double {
        guard let run = runs.first(where: { $0.contains(index) }) else { return 0 }
        let length = starts[run.upperBound] + slots[run.upperBound].length - starts[run.lowerBound]
        return max(0, duration - length) / 2 + starts[index] - starts[run.lowerBound]
    }
}

/// Everything needed to make one: the design laid out in time, and its photos.
struct PhotoSetJob: Sendable {
    let plan: PhotoSetPlan
    let photos: [SetPhoto]
    /// Whether the clips are heard.
    var sound = false
}

/// Draws a design's frames and writes them as a clean master, like `VideoRenderer` does for one photo.
final class PhotoSetRenderer: @unchecked Sendable {
    private let plan: PhotoSetPlan
    private let photos: [SetPhoto]
    private let images: [CIImage]
    private let sound: Bool
    /// The clips being read: the place on screen, and the one it takes over from.
    private var reading: [Int: SetClipFrames] = [:]
    private let size: CGSize
    private let stage: SetStage
    private let words: SetWords
    private let context = CIContext(options: [.cacheIntermediates: false])
    /// The app's masters hold sRGB values, so these do too.
    private let color = CGColorSpace(name: CGColorSpace.sRGB)!

    init(plan: PhotoSetPlan, photos: [SetPhoto], size: CGSize, sound: Bool = false) {
        self.plan = plan
        self.photos = photos
        images = photos.map { CIImage(cgImage: $0.image) }
        self.sound = sound
        self.size = size
        stage = SetStage(plan.set, size: size)
        words = SetWords(plan.layers)
    }

    /// A frame's time can fall a hair short of the cut it belongs to.
    private func place(at now: Double) -> Int { plan.starts.lastIndex { now >= $0 - 0.0005 } ?? 0 }

    /// Gets a place's clip ready, and lets go of those that are over.
    private func read(_ index: Int) async throws {
        reading = reading.filter { $0.key == index - 1 }
        guard let clip = photos[plan.pictures[index]].clip else { return }
        reading[index] = try await SetClipFrames(clip, from: plan.part(index, of: clip.duration), length: plan.slots[index].length, filling: size)
    }

    private func shot(_ index: Int, at seconds: Double) throws -> (shot: SetStage.Shot, frame: CIImage) {
        let slot = plan.slots[index], photo = photos[plan.pictures[index]]
        let image = try reading[index]?.picture(at: seconds) ?? images[plan.pictures[index]]
        return (SetStage.Shot(dressing: slot.dressing, placed: SetPlacing(size: size, focus: photo.focus), index: index, length: slot.length), image)
    }

    private func frame(at now: Double) throws -> CIImage {
        let index = place(at: now)
        let (shot, frame) = try shot(index, at: now - plan.starts[index])
        let before = index > 0 && SetStage.showsBefore(shot.dressing.entrance) ? try self.shot(index - 1, at: plan.slots[index - 1].length) : nil
        let drawn = stage.draw(shot, frame, at: now - plan.starts[index], now: now, before: before)
        return words.paint(drawn, at: now, size: size).cropped(to: CGRect(origin: .zero, size: size))
    }

    /// Encodes the video to `url`. Draws on the GPU, so it only runs while the app is in front.
    func write(to url: URL, fps: Int32 = 30, bitsPerPixel: Int = 6, progress: @Sendable (Double) -> Void) async throws {
        try? FileManager.default.removeItem(at: url)
        let width = Int(size.width), height = Int(size.height)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: width * height * bitsPerPixel, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel],
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: String](),
        ])
        writer.add(input)

        // The clips' sound is fed on a queue of its own: the writer interleaves the two, so
        // neither may wait for the other to end.
        var heard: (reader: AVAssetReader, feed: AudioPassthrough)?
        if sound, let made = try await SetSound.make(plan, photos) {
            let (reader, output) = try made.output(seconds: plan.duration)
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 160_000,
            ])
            audio.expectsMediaDataInRealTime = false
            guard writer.canAdd(audio) else { throw PhotoSetError.writing }
            writer.add(audio)
            guard reader.startReading() else { throw reader.error ?? PhotoSetError.writing }
            heard = (reader, AudioPassthrough(output: output, input: audio))
        }
        guard writer.startWriting() else { throw PhotoSetError.writing }
        writer.startSession(atSourceTime: .zero)
        heard?.feed.start()
        let count = max(1, Int((plan.duration * Double(fps)).rounded()))
        do {
            var opened = -1
            for index in 0..<count {
                try Task.checkCancellation()
                let place = place(at: Double(index) / Double(fps))
                if place != opened {
                    try await read(place)
                    opened = place
                }
                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing else { throw PhotoSetError.writing }
                    try await Task.sleep(nanoseconds: 2_000_000)
                }
                try autoreleasepool {
                    var made: CVPixelBuffer?
                    if let pool = adaptor.pixelBufferPool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) }
                    guard let buffer = made else { throw PhotoSetError.memory }
                    context.render(try frame(at: Double(index) / Double(fps)), to: buffer, bounds: CGRect(origin: .zero, size: size), colorSpace: color)
                    guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: fps)) else { throw PhotoSetError.writing }
                }
                progress(Double(index + 1) / Double(count))
            }
            reading = [:]
            input.markAsFinished()
            if let heard {
                let fed = await withTaskCancellationHandler { await heard.feed.finished() } onCancel: { heard.feed.stop() }
                try Task.checkCancellation()
                guard fed, heard.reader.status != .failed else { throw heard.reader.error ?? PhotoSetError.writing }
            }
        } catch {
            reading = [:]
            heard?.feed.stop()
            heard?.reader.cancelReading()
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw PhotoSetError.writing }
    }
}

enum PhotoSetError: LocalizedError {
    case photos, writing, memory
    var errorDescription: String? {
        switch self {
        case .photos: "Those photos or clips couldn't be opened. Try other ones."
        case .writing: "The video couldn't be written. Check that your iPhone has some free storage, then try again."
        case .memory: "Your iPhone ran low on memory. Close other apps, then try again."
        }
    }
}
