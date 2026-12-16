import AVFoundation
import CoreGraphics
import CoreText
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Renders a real, shareable H.264 MP4 from one photo plus a `MotionStyle`.
///
/// This is what makes the mock pipeline feel real: the user gets an actual vertical video
/// they can post. When a cloud model is wired in, the mock service stops calling this and
/// downloads the model's output instead; the thumbnail helper can stay.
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
        motion: MotionStyle,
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
        let frameCount = max(1, Int(settings.duration * Double(settings.fps)))

        do {
            for index in 0..<frameCount {
                try Task.checkCancellation()
                while !input.isReadyForMoreMediaData {
                    try await Task.sleep(nanoseconds: 2_000_000)
                }
                guard let pool = adaptor.pixelBufferPool else { throw RenderError.noPixelBuffer }
                var buffer: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
                guard let buffer else { throw RenderError.noPixelBuffer }

                CVPixelBufferLockBaseAddress(buffer, [])
                if let ctx = CGContext(
                    data: CVPixelBufferGetBaseAddress(buffer),
                    width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                ) {
                    let t = Double(index) / Double(max(frameCount - 1, 1))
                    drawFrame(in: ctx, image: image, frame: motion.frame(at: t), size: settings.size, watermark: watermark)
                }
                CVPixelBufferUnlockBaseAddress(buffer, [])

                let time = CMTime(value: CMTimeValue(index), timescale: settings.fps)
                guard adaptor.append(buffer, withPresentationTime: time) else {
                    throw RenderError.writerFailed(writer.error?.localizedDescription ?? "append")
                }
                progress(Double(index + 1) / Double(frameCount))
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

    /// Draws one frame: aspect-fill the photo into the 9:16 canvas (automatic vertical crop),
    /// apply the motion transform, then a subtle vignette, flash and optional watermark.
    static func drawFrame(in ctx: CGContext, image: CGImage, frame: MotionFrame, size: CGSize, watermark: CGImage?) {
        let canvas = CGRect(origin: .zero, size: size)
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(canvas)

        let imageSize = CGSize(width: image.width, height: image.height)
        let fill = max(size.width / imageSize.width, size.height / imageSize.height)
        let drawn = CGSize(width: imageSize.width * fill, height: imageSize.height * fill)

        ctx.saveGState()
        ctx.interpolationQuality = .high
        // CoreGraphics is y-up and rotates counter-clockwise, so flip y-offset and angle
        // to match SwiftUI's `.offset` / `.rotationEffect` used by the live preview.
        ctx.translateBy(x: size.width / 2 + frame.offset.x * size.width,
                        y: size.height / 2 - frame.offset.y * size.height)
        ctx.rotate(by: -frame.rotation * .pi / 180)
        ctx.scaleBy(x: frame.scale, y: frame.scale)
        ctx.draw(image, in: CGRect(x: -drawn.width / 2, y: -drawn.height / 2, width: drawn.width, height: drawn.height))
        ctx.restoreGState()

        // Gentle vignette for a more "graded" look.
        if let vignette = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 0.35)] as CFArray,
            locations: [0.55, 1]
        ) {
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            ctx.drawRadialGradient(vignette, startCenter: center, startRadius: 0, endCenter: center,
                                   endRadius: hypot(size.width, size.height) / 2, options: [.drawsAfterEndLocation])
        }

        if frame.flash > 0.001 {
            ctx.setFillColor(CGColor(gray: 1, alpha: min(frame.flash, 1)))
            ctx.fill(canvas)
        }

        if let watermark {
            // Bottom-right corner of the "safe for text" zone (see SafeZoneOverlay): left of
            // the TikTok / Reels action buttons and above the caption area, so it stays visible.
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
    static func still(image: CGImage, motion: MotionStyle, at t: Double, size: CGSize) -> CGImage? {
        guard let ctx = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        drawFrame(in: ctx, image: image, frame: motion.frame(at: t), size: size, watermark: nil)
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
