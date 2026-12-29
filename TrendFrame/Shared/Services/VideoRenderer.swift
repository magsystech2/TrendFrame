import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Renders a real, shareable H.264 MP4 from one photo plus a template's `model_config`.
///
/// This is what makes the mock pipeline feel real: the user gets an actual vertical video
/// they can post. Every frame is drawn from the same `FrameComposer` steps as the live
/// preview, so the export matches what the user previewed. `GPUFrameRenderer` draws them, and
/// `CGFrameRenderer` when it can't. When a cloud model is wired in, the mock service stops
/// calling this and downloads the model's output instead; the thumbnail helper can stay.
enum VideoRenderer {
    struct Settings: Sendable {
        var size: CGSize
        var duration: Double
        var fps: Int32 = 30
        var watermark: Bool
    }

    enum RenderError: LocalizedError {
        case writerFailed(String)
        case noPixelBuffer

        var errorDescription: String? {
            switch self {
            case .writerFailed: "The video couldn't be written. Check that your iPhone has some free storage, then try again."
            case .noPixelBuffer: "Your iPhone ran low on memory. Close other apps, then try again."
            }
        }
    }

    /// Encodes the clip to `url`. Reports 0...1 progress; honors task cancellation.
    static func render(
        image: CGImage,
        depth: PhotoDepth? = nil,
        config: ModelConfig,
        settings: Settings,
        to url: URL,
        progress: @Sendable (Double) -> Void
    ) async throws {
        try? FileManager.default.removeItem(at: url)

        let width = Int(settings.size.width), height = Int(settings.size.height)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let bitrate = width * height * 6 // ~12 Mbps at 1080p, ~50 Mbps at 4K
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
            // Tagged BT.709, like the finish's composition and export, so no player has to guess
            // how to decode the master (the finish reads it as BT.709).
            AVVideoColorPropertiesKey: FinishComposition.bt709ColorProperties,
        ])
        input.expectsMediaDataInRealTime = false

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [String: String](),
            ]
        )
        writer.add(input)
        guard writer.startWriting() else {
            throw RenderError.writerFailed(writer.error?.localizedDescription ?? "start")
        }
        writer.startSession(atSourceTime: .zero)

        let watermark = settings.watermark ? watermarkBadge(for: settings.size) : nil
        // Rounded, not truncated: 4.1 s × 30 fps is 122.99999…, which must still be 123 frames.
        let frameCount = max(1, Int((settings.duration * Double(settings.fps)).rounded()))
        // The template's color grade (and any focus-pull blur) is the same on every frame:
        // apply it to the photo once.
        let photo = CGFrameRenderer.prepare(image, depth: depth, config: config, frameSize: settings.size)
        // The GPU draws the frames. The few it can't, or refuses because the app is in the
        // background, are drawn on the processor: the same picture, only slower.
        let gpu = watermark == nil ? GPUFrameRenderer(photo, size: settings.size) : nil
        // Several frames are drawn at once and handed to the encoder in order. A 4K frame is
        // 33 MB, so fewer of those are in flight at a time.
        let inFlight = max(1, min(ProcessInfo.processInfo.activeProcessorCount, width * height > 4_000_000 ? 3 : 6))

        do {
            try await withThrowingTaskGroup(of: DrawnFrame.self) { group in
                var started = 0, appended = 0
                // The GPU draws faster than the encoder works, and every frame waiting there takes
                // memory, so only this many exist at a time.
                var mostFrames = inFlight + 1
                var drawn: [Int: CVPixelBuffer] = [:]
                while appended < frameCount {
                    try Task.checkCancellation()
                    while started < frameCount, started - appended < inFlight {
                        guard let pool = adaptor.pixelBufferPool else { throw RenderError.noPixelBuffer }
                        // While frames are under way, the encoder gets those first.
                        let isWaiting = started == appended
                        guard let buffer = try await emptyFrame(from: pool, most: &mostFrames, waits: isWaiting) else {
                            guard isWaiting else { break }
                            throw RenderError.noPixelBuffer
                        }
                        let frame = DrawnFrame(index: started, buffer: buffer)
                        // Frame times run over 0..<1, like the preview's loop, so templates that
                        // loop (orbit, pulse, breathe) repeat without a doubled frame.
                        let t = Double(started) / Double(frameCount)
                        group.addTask {
                            try Task.checkCancellation()
                            if let gpu, await gpu.draw(FrameComposer.ops(for: config, at: t, size: settings.size, info: photo.info), into: frame.buffer) {
                                return frame
                            }
                            drawPixelBuffer(frame.buffer, photo: photo, config: config, at: t,
                                            size: settings.size, watermark: watermark)
                            return frame
                        }
                        started += 1
                    }
                    // Wait for the next frame in order, keeping any that finish early.
                    while drawn[appended] == nil {
                        guard let frame = try await group.next() else { throw RenderError.noPixelBuffer }
                        drawn[frame.index] = frame.buffer
                    }
                    guard let buffer = drawn.removeValue(forKey: appended) else { continue }
                    while !input.isReadyForMoreMediaData {
                        // A writer that failed never becomes ready again.
                        guard writer.status == .writing else {
                            throw RenderError.writerFailed(writer.error?.localizedDescription ?? "append")
                        }
                        try await Task.sleep(nanoseconds: 2_000_000)
                    }
                    let time = CMTime(value: CMTimeValue(appended), timescale: settings.fps)
                    guard adaptor.append(buffer, withPresentationTime: time) else {
                        throw RenderError.writerFailed(writer.error?.localizedDescription ?? "append")
                    }
                    appended += 1
                    progress(Double(appended) / Double(frameCount))
                }
            }
        } catch {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw error
        }

        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw RenderError.writerFailed(writer.error?.localizedDescription ?? "finish")
        }
    }

    /// An empty frame for the encoder. Nil when there are `most` already, or with `waits`, only
    /// when there's no memory left: then it waits for the encoder to give one back.
    private static func emptyFrame(from pool: CVPixelBufferPool, most: inout Int, waits: Bool) async throws -> CVPixelBuffer? {
        var frame: CVPixelBuffer?
        for _ in 0..<100 {
            let limit = [kCVPixelBufferPoolAllocationThresholdKey: most] as CFDictionary
            let result = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limit, &frame)
            guard result == kCVReturnWouldExceedAllocationThreshold else { return frame }
            guard waits else { return nil }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        // None came back for a fifth of a second: this encoder needs more of them to go on.
        most += 1
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &frame)
        return frame
    }

    /// Draws one frame straight into an encoder buffer.
    private static func drawPixelBuffer(_ buffer: CVPixelBuffer, photo: PreparedPhoto, config: ModelConfig, at t: Double,
                                        size: CGSize, watermark: CGImage?) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let ctx = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return }
        drawFrame(in: ctx, photo: photo, config: config, at: t, size: size, watermark: watermark)
    }

    /// Draws one frame: the photo aspect-filled into the 9:16 canvas (the automatic vertical
    /// crop) under the template's camera move and effects, then the watermark if needed.
    /// `photo` already has the template's grade (see `CGFrameRenderer.prepare`), and
    /// `watermark` is `watermarkBadge(for: size)`.
    static func drawFrame(in ctx: CGContext, photo: PreparedPhoto, config: ModelConfig, at t: Double, size: CGSize, watermark: CGImage?) {
        CGFrameRenderer.draw(FrameComposer.ops(for: config, at: t, size: size, info: photo.info), photo: photo, in: ctx, size: size)

        if let watermark {
            // Where the finish puts it (`WatermarkBadge`): right edge at 0.80 W, bottom at
            // 0.75 H, left of the TikTok / Reels action buttons and above the caption area, in
            // the band text never enters. The bitmap starts on a whole pixel; the context is
            // y-up here.
            let placement = LayerPlacement(normalizedRect: WatermarkBadge.normalizedRect, renderSize: size)
            let rect = CGRect(
                x: placement.origin.x,
                y: size.height - placement.origin.y - CGFloat(watermark.height),
                width: CGFloat(watermark.width),
                height: CGFloat(watermark.height)
            )
            ctx.draw(watermark, in: rect)
        }
    }

    /// The "▶ TrendFrame" badge for frames of `size`, made once per clip: the finish's own
    /// `WatermarkBadge`, laid out in canonical units, so it is the same picture at every
    /// resolution (at 1080p, pixel for pixel the badge this renderer always drew). Masters made
    /// for the finish don't draw it: the finish does, last.
    static func watermarkBadge(for size: CGSize) -> CGImage? {
        let placement = LayerPlacement(normalizedRect: WatermarkBadge.normalizedRect, renderSize: size)
        return WatermarkBadge.render(scale: size.height / SafeZone.canonicalSize.height,
                                     fractionalOrigin: placement.fraction)
    }

    /// Renders a single still frame (used for history thumbnails).
    static func still(image: CGImage, config: ModelConfig, at t: Double, size: CGSize) -> CGImage? {
        guard let ctx = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        let photo = CGFrameRenderer.prepare(image, config: config, frameSize: size)
        drawFrame(in: ctx, photo: photo, config: config, at: t, size: size, watermark: nil)
        return ctx.makeImage()
    }

    static func writeJPEG(_ image: CGImage, to url: URL, quality: Double = 0.82) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw RenderError.writerFailed("thumbnail")
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw RenderError.writerFailed("thumbnail") }
    }
}

/// A frame drawn into an encoder buffer, on its way to the writer. `CVPixelBuffer` isn't
/// `Sendable`; each buffer belongs to one task at a time (the drawing task, then the writer).
private struct DrawnFrame: @unchecked Sendable {
    let index: Int
    let buffer: CVPixelBuffer
}
