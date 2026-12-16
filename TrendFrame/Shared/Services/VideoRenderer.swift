import AVFoundation
import CoreGraphics
import CoreText
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Renders a real, shareable H.264 MP4 from one photo plus a template's `model_config`.
///
/// This is what makes the mock pipeline feel real: the user gets an actual vertical video
/// they can post. Every frame is drawn from the same `FrameComposer` steps as the live
/// preview, so the export matches what the user previewed. When a cloud model is wired in,
/// the mock service stops calling this and downloads the model's output instead; the
/// thumbnail helper can stay.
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
            case .writerFailed(let reason): "Couldn't encode the video (\(reason))."
            case .noPixelBuffer: "Ran out of memory while rendering."
            }
        }
    }

    /// Encodes the clip to `url`. Reports 0...1 progress; honors task cancellation.
    static func render(
        image: CGImage,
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
        ])
        input.expectsMediaDataInRealTime = false

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            ]
        )
        writer.add(input)
        guard writer.startWriting() else {
            throw RenderError.writerFailed(writer.error?.localizedDescription ?? "start")
        }
        writer.startSession(atSourceTime: .zero)

        let watermark = settings.watermark ? makeWatermark(frameWidth: settings.size.width) : nil
        // Rounded, not truncated: 4.1 s × 30 fps is 122.99999…, which must still be 123 frames.
        let frameCount = max(1, Int((settings.duration * Double(settings.fps)).rounded()))
        // The template's color grade (and any focus-pull blur) is the same on every frame:
        // apply it to the photo once.
        let photo = CGFrameRenderer.prepare(image, config: config, frameSize: settings.size)
        // Frames are drawn on several cores at once and handed to the encoder in order. A 4K
        // frame is 33 MB, so fewer of those are in flight at a time.
        let inFlight = max(1, min(ProcessInfo.processInfo.activeProcessorCount, width * height > 4_000_000 ? 3 : 6))

        do {
            try await withThrowingTaskGroup(of: DrawnFrame.self) { group in
                var started = 0, appended = 0
                var drawn: [Int: CVPixelBuffer] = [:]
                while appended < frameCount {
                    try Task.checkCancellation()
                    while started < frameCount, started - appended < inFlight {
                        guard let pool = adaptor.pixelBufferPool else { throw RenderError.noPixelBuffer }
                        var buffer: CVPixelBuffer?
                        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
                        guard let buffer else { throw RenderError.noPixelBuffer }
                        let frame = DrawnFrame(index: started, buffer: buffer)
                        // Frame times run over 0..<1, like the preview's loop, so templates that
                        // loop (orbit, pulse, breathe) repeat without a doubled frame.
                        let t = Double(started) / Double(frameCount)
                        group.addTask {
                            try Task.checkCancellation()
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
    /// `photo` already has the template's grade (see `CGFrameRenderer.prepare`).
    static func drawFrame(in ctx: CGContext, photo: PreparedPhoto, config: ModelConfig, at t: Double, size: CGSize, watermark: CGImage?) {
        CGFrameRenderer.draw(FrameComposer.ops(for: config, at: t, size: size), photo: photo, in: ctx, size: size)

        if let watermark {
            // Bottom-right corner of the "safe for text" zone (see SafeZoneOverlay): left of
            // the TikTok / Reels action buttons and above the caption area, so it stays visible.
            // The context is y-up here.
            let rect = CGRect(
                x: size.width * 0.80 - CGFloat(watermark.width),
                y: size.height * 0.25,
                width: CGFloat(watermark.width),
                height: CGFloat(watermark.height)
            )
            ctx.draw(watermark, in: rect)
        }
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

    /// "▶ TrendFrame" badge with a soft shadow, drawn with CoreText.
    static func makeWatermark(frameWidth: CGFloat) -> CGImage? {
        let fontSize = frameWidth * 0.036
        guard let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, fontSize, nil) else { return nil }
        let text = NSAttributedString(string: "▶ TrendFrame", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 0.88),
        ])
        let line = CTLineCreateWithAttributedString(text)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let lineWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        let pad = fontSize * 0.5
        let width = Int((lineWidth + pad * 2).rounded(.up))
        let height = Int((ascent + descent + pad * 2).rounded(.up))

        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        ctx.setShadow(offset: CGSize(width: 0, height: -fontSize * 0.06), blur: fontSize * 0.3,
                      color: CGColor(gray: 0, alpha: 0.6))
        ctx.textPosition = CGPoint(x: pad, y: pad + descent)
        CTLineDraw(line, ctx)
        return ctx.makeImage()
    }
}

/// A frame drawn into an encoder buffer, on its way to the writer. `CVPixelBuffer` isn't
/// `Sendable`; each buffer belongs to one task at a time (the drawing task, then the writer).
private struct DrawnFrame: @unchecked Sendable {
    let index: Int
    let buffer: CVPixelBuffer
}
