@preconcurrency import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins

// From LineCut, where the same code is tested. Fix anything here in both apps.

/// The small picture of a film made with two cameras: its middle and its width, as parts of the whole picture. y runs down.
struct Inset: Codable, Equatable, Sendable {
    var x: Double, y: Double, width: Double
    /// Width over height of the small picture.
    static let shape = 0.78
    static let widths = 0.2...0.6
    /// Upper right, clear of the words in the middle, TrendFrame's mark and the buttons other apps lay over a video.
    static let usual = Inset(x: 0.81, y: 0.27, width: 0.3)

    init(x: Double, y: Double, width: Double) { self.x = x; self.y = y; self.width = width }

    /// The top and bottom stay free: other apps lay their own buttons and texts there, and so does the camera.
    static let band = 0.16...0.845

    /// Its place in a picture of this size, always wholly inside.
    func rect(in size: CGSize) -> CGRect {
        let across = min(max(width, Self.widths.lowerBound), Self.widths.upperBound) * size.width, down = across / Self.shape
        let edge = size.width * 0.03
        let left = min(max(x * size.width - across / 2, edge), size.width - across - edge)
        let top = max(Self.band.lowerBound * size.height, min(y * size.height - down / 2, Self.band.upperBound * size.height - down))
        return CGRect(x: left, y: top, width: across, height: down)
    }

    /// The same small picture with its values brought back to where it is really shown.
    func settled(in size: CGSize) -> Inset {
        let place = rect(in: size)
        return Inset(x: place.midX / size.width, y: place.midY / size.height, width: place.width / size.width)
    }
}

/// How close the small picture comes to a face.
enum Framing: String, CaseIterable, Sendable {
    case wide, medium, close
    var next: Framing { self == .wide ? .medium : self == .medium ? .close : .wide }

    /// The part of the picture's width to show for a face of this height. Wide never zooms in.
    func zoom(face: Double) -> Double {
        switch self {
        case .wide: 1
        case .medium: min(1, max(0.7, face * 3.2))
        case .close: min(1, max(0.5, face * 2.4))
        }
    }
}

/// Keeps a face in the middle of the small picture, without jumping.
struct FaceFollower: Sendable {
    private var middle = CGPoint(x: 0.5, y: 0.5)
    private var zoom = 1.0
    private var target: (middle: CGPoint, zoom: Double) = (CGPoint(x: 0.5, y: 0.5), 1)
    private var face = 0.0
    var framing = Framing.wide { didSet { if face > 0 { target.zoom = framing.zoom(face: face) } } }
    private var missed = 0
    init() {}

    /// A face as parts of the picture, origin at the lower left as in Vision, or nil when none was seen.
    mutating func saw(_ face: CGRect?) {
        guard let face, face.height > 0 else {
            missed += 1
            // Looking away for a moment is not leaving.
            if missed > 8 { target = (CGPoint(x: 0.5, y: 0.5), 1); self.face = 0 }
            return
        }
        missed = 0
        self.face = face.height
        target = (CGPoint(x: face.midX, y: face.midY), framing.zoom(face: face.height))
    }

    /// The part of a picture to show next, in its own pixels.
    mutating func crop(_ size: CGSize) -> CGRect {
        if hypot(target.middle.x - middle.x, target.middle.y - middle.y) > 0.015 {
            middle.x += (target.middle.x - middle.x) * 0.12
            middle.y += (target.middle.y - middle.y) * 0.12
        }
        if abs(target.zoom - zoom) > 0.03 { zoom += (target.zoom - zoom) * 0.08 }
        let widest = min(size.width, size.height * Inset.shape)
        let across = widest * zoom, down = across / Inset.shape
        return CGRect(x: min(max(middle.x * size.width - across / 2, 0), size.width - across),
                      y: min(max(middle.y * size.height - down / 2, 0), size.height - down), width: across, height: down)
    }
}

enum Duo {
    /// Lays the small picture over the large one, with round corners and a thin white edge.
    static func compose(_ large: CIImage, _ small: CIImage?, crop: CGRect, at inset: Inset, size: CGSize) -> CIImage {
        let whole = CGRect(origin: .zero, size: size)
        func fill(_ image: CIImage, _ part: CGRect, _ place: CGRect) -> CIImage {
            let scale = max(place.width / part.width, place.height / part.height)
            return image.transformed(by: CGAffineTransform(translationX: -part.midX, y: -part.midY).concatenating(CGAffineTransform(scaleX: scale, y: scale))
                .concatenating(CGAffineTransform(translationX: place.midX, y: place.midY))).cropped(to: place)
        }
        let back = fill(large, large.extent, whole)
        guard let small else { return back }
        var place = inset.rect(in: size)
        place.origin.y = size.height - place.maxY // Core Image counts from the bottom
        func rounded(_ rect: CGRect, _ radius: Double) -> CIImage {
            let shape = CIFilter.roundedRectangleGenerator()
            (shape.extent, shape.radius, shape.color) = (rect, Float(radius), .white)
            return shape.outputImage ?? CIImage.empty()
        }
        let radius = place.width * 0.12, edge = size.width * 0.004
        let blend = CIFilter.blendWithMask()
        (blend.inputImage, blend.backgroundImage) = (fill(small, crop.offsetBy(dx: small.extent.minX, dy: small.extent.minY), place), rounded(place.insetBy(dx: -edge, dy: -edge), radius + edge).composited(over: back))
        blend.maskImage = rounded(place, radius).composited(over: CIImage(color: .black).cropped(to: whole))
        return (blend.outputImage ?? back).cropped(to: whole)
    }
}

/// Writes pictures and sound to a film as they come in. Use it from one queue.
final class FilmWriter: @unchecked Sendable {
    let url: URL
    private let writer: AVAssetWriter
    private let picture: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    /// Missing when TrendFrame may not use the microphone. The film is silent then.
    private let sound: AVAssetWriterInput?
    private var began: CMTime?
    private var last = CMTime.zero
    /// Sound can arrive before the picture it belongs to.
    private var waiting: [CMSampleBuffer]
    private let fps: Int32

    /// `early` is sound heard just before; what belongs to the first picture is used.
    init(url: URL, size: CGSize, fps: Int32 = 30, hears: Bool = true, early: [CMSampleBuffer] = []) throws {
        self.url = url
        self.fps = fps
        waiting = early
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: 5, preferredTimescale: 600)
        picture = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Int(size.width * size.height * 6), AVVideoExpectedSourceFrameRateKey: fps, AVVideoAllowFrameReorderingKey: false],
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
        ])
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: picture, sourcePixelBufferAttributes: nil)
        sound = !hears ? nil : AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 1, AVSampleRateKey: 48000, AVEncoderBitRateKey: 128000])
        for input in [picture, sound].compactMap({ $0 }) { input.expectsMediaDataInRealTime = true; writer.add(input) }
        guard writer.startWriting() else { throw writer.error ?? PhotoSetError.photos }
    }

    var isReady: Bool { picture.isReadyForMoreMediaData && sound?.isReadyForMoreMediaData != false }
    var length: Double { began.map { (last - $0).seconds } ?? 0 }

    func add(_ frame: CVPixelBuffer, at time: CMTime) {
        guard writer.status == .writing, began == nil || time > last else { return }
        if began == nil {
            writer.startSession(atSourceTime: time)
            began = time
            for sample in waiting { hear(sample, from: time) }
            waiting = []
        }
        last = time
        if picture.isReadyForMoreMediaData { adaptor.append(frame, withPresentationTime: time) }
    }

    func add(_ sample: CMSampleBuffer) {
        if let began { hear(sample, from: began) } else { waiting.append(sample) }
    }

    private func hear(_ sample: CMSampleBuffer, from start: CMTime) {
        guard let sound, writer.status == .writing, sample.presentationTimeStamp + sample.duration > start, sound.isReadyForMoreMediaData else { return }
        sound.append(sample)
    }

    /// The finished film, or nil when nothing usable was written.
    func finish(_ done: @escaping @Sendable (URL?) -> Void) {
        guard writer.status == .writing, began != nil else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            done(nil)
            return
        }
        picture.markAsFinished()
        sound?.markAsFinished()
        writer.endSession(atSourceTime: last + CMTime(value: 1, timescale: fps))
        writer.finishWriting { [self] in
            if writer.status != .completed { try? FileManager.default.removeItem(at: url) }
            done(writer.status == .completed ? url : nil)
        }
    }
}
