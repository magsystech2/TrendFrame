import SwiftUI
import UIKit

/// Live, looping preview of a template applied to an image.
///
/// Draws the same `FrameComposer` steps as the exported video, so what the user previews is
/// what they export: the camera move from the template's `model_config` and every effect in
/// it. Plays at the export's 30 fps, and shows one still frame under Reduce Motion.
struct MotionPreview: View {
    let image: Image
    let config: ModelConfig
    var isPlaying = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// When this preview appeared, so the loop starts from the first frame.
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !isPlaying || reduceMotion)) { timeline in
            let t = reduceMotion ? MotionEngine.thumbnailTime(for: config) : loopTime(at: timeline.date)
            Canvas { context, size in
                CanvasFrameRenderer.draw(FrameComposer.ops(for: config, at: t, size: size),
                                         photo: context.resolve(image), grade: FrameComposer.photoGrade(for: config),
                                         in: context, size: size)
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }

    private func loopTime(at date: Date) -> Double {
        let duration = max(config.clipDuration, 0.1)
        return max(0, date.timeIntervalSince(start)).truncatingRemainder(dividingBy: duration) / duration
    }
}

/// Draws composer steps in a SwiftUI `Canvas`: the live preview. It mirrors
/// `CGFrameRenderer` (the export) step for step.
enum CanvasFrameRenderer {
    static func draw(_ ops: [DrawOp], photo: GraphicsContext.ResolvedImage, grade: [GradeStep],
                     in context: GraphicsContext, size: CGSize) {
        let photoRect = FrameComposer.photoRect(photoSize: photo.size, in: size)
        let frame = Path(CGRect(origin: .zero, size: size))

        for op in ops {
            // A copy has its own opacity, blend mode and transform, so each step starts clean.
            var ctx = context
            switch op {
            case let .photo(transform, alpha, blend):
                drawPhoto(photo, grade: grade, rect: photoRect, transform: transform, alpha: alpha, blend: blend, in: ctx)

            case let .softPhoto(transform, alpha, radius):
                // The export blurs its photo once by the same radius (`CGFrameRenderer.prepare`).
                ctx.opacity = alpha
                ctx.drawLayer { layer in
                    layer.addFilter(.blur(radius: radius))
                    drawPhoto(photo, grade: grade, rect: photoRect, transform: transform, alpha: 1, blend: .normal, in: layer)
                }

            case let .clearPhoto(transform, alpha, clarity):
                // The export makes this photo once by the same recipe (`CGFrameRenderer.clarified`).
                ctx.opacity = alpha
                ctx.drawLayer { layer in
                    drawPhoto(photo, grade: grade, rect: photoRect, transform: transform, alpha: 1, blend: .normal, in: layer)
                    drawPhoto(photo, grade: grade, rect: photoRect, transform: transform, alpha: clarity, blend: .softLight, in: layer)
                }

            case let .photoBand(transform, center, inner, outer, alpha):
                ctx.clip(to: Path(CGFrameRenderer.band(center: center, inner: inner, outer: outer)),
                         style: FillStyle(eoFill: true))
                drawPhoto(photo, grade: grade, rect: photoRect, transform: transform, alpha: alpha, blend: .normal, in: ctx)

            case let .fill(color, blend):
                ctx.blendMode = blend.graphicsBlendMode
                ctx.fill(frame, with: .color(color.color))

            case let .radial(center, radius, stops, blend):
                guard radius > 0 else { continue }
                ctx.blendMode = blend.graphicsBlendMode
                // One that fades to nothing only changes its own square.
                let area = (stops.last?.color.a ?? 1) <= 0.002
                    ? Path(CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
                    : frame
                ctx.fill(area, with: .radialGradient(gradient(stops), center: center, startRadius: 0, endRadius: radius))

            case let .linear(from, to, stops, blend):
                ctx.blendMode = blend.graphicsBlendMode
                ctx.fill(frame, with: .linearGradient(gradient(stops), startPoint: from, endPoint: to))

            case let .streak(from, to, width, stops, blend):
                ctx.blendMode = blend.graphicsBlendMode
                var line = Path()
                line.move(to: from)
                line.addLine(to: to)
                ctx.stroke(line, with: .linearGradient(gradient(stops), startPoint: from, endPoint: to),
                           style: StrokeStyle(lineWidth: width, lineCap: .round))

            case let .grain(offset, tileSize, alpha, blend):
                guard let tile = GrainTile.image else { continue }
                ctx.opacity = alpha
                ctx.blendMode = blend.graphicsBlendMode
                ctx.fill(frame, with: .tiledImage(Image(decorative: tile, scale: 1),
                                                  origin: CGPoint(x: -offset.x, y: -offset.y),
                                                  scale: tileSize / Double(GrainTile.pixelSize)))

            case .layer, .relief, .panel, .shape, .text, .stroke, .gate:
                // Only in layered scenes, whose previews show `CGFrameRenderer`'s own frames.
                assertionFailure("A layered scene needs TemplateSample or FinishedMotionPreview")
            }
        }
    }

    /// The photo under `transform`, with the template's grade applied to the photo alone,
    /// like the export's baked photo.
    private static func drawPhoto(_ photo: GraphicsContext.ResolvedImage, grade: [GradeStep], rect: CGRect,
                                  transform: CGAffineTransform, alpha: Double, blend: FrameBlend,
                                  in context: GraphicsContext) {
        var ctx = context
        ctx.opacity = alpha
        ctx.blendMode = blend.graphicsBlendMode
        ctx.transform = transform.concatenating(ctx.transform)
        guard !grade.isEmpty else {
            ctx.draw(photo, in: rect)
            return
        }
        ctx.drawLayer { layer in
            layer.draw(photo, in: rect)
            for case let .fill(color, blend) in grade {
                var step = layer
                step.blendMode = blend.graphicsBlendMode
                step.fill(Path(rect), with: .color(color.color))
            }
        }
    }

    private static func gradient(_ stops: [GradientStop]) -> Gradient {
        Gradient(stops: stops.map { Gradient.Stop(color: $0.color.color, location: $0.location) })
    }
}

extension RGBA {
    var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }
}

extension FrameBlend {
    var graphicsBlendMode: GraphicsContext.BlendMode {
        switch self {
        case .normal: .normal
        case .screen: .screen
        case .plusLighter: .plusLighter
        case .multiply: .multiply
        case .softLight: .softLight
        case .overlay: .overlay
        case .saturation: .saturation
        }
    }
}

/// Caches the procedurally drawn sample artwork per template (it's drawn once, on demand).
@MainActor
enum ArtworkCache {
    /// The artwork, a photo or (without one) a 432×768 drawing, made once per template and shared by `image(for:)` and `cgImage(for:)`.
    private static var artwork: [String: CGImage] = [:]
    private static var thumbnails: [String: Image] = [:]
    /// Full-size samples are 15 MB each, so only the last few are kept (and the system can
    /// drop them under memory pressure).
    private static let samples: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 4
        return cache
    }()

    /// Small artwork for cards and previews.
    static func image(for template: MotionTemplate) -> Image {
        if let cached = thumbnails[template.id] { return cached }
        let image = cgImage(for: template).map { Image(decorative: $0, scale: 1) } ?? Image(systemName: "photo")
        thumbnails[template.id] = image
        return image
    }

    /// The same 432×768 artwork as `image(for:)`, as a bitmap: what the look preview
    /// (`FinishedMotionPreview`) and the look chips draw when no photo is chosen yet.
    static func cgImage(for template: MotionTemplate) -> CGImage? {
        if let cached = artwork[template.id] { return cached }
        let drawn = SamplePhoto.image(for: template)
            ?? SampleArtwork.make(palette: template.palette.map(\.rgb), style: template.artwork,
                                  size: CGSize(width: 432, height: 768))
        if let drawn { artwork[template.id] = drawn }
        return drawn
    }

    /// A still that shows what the template does, for lists.
    static func poster(for template: MotionTemplate) -> Image {
        TemplateSample.poster(for: template).map { Image(uiImage: $0) } ?? image(for: template)
    }

    /// Full-resolution sample photo for "Try a sample", if it's already been drawn.
    static func cachedSamplePhoto(for template: MotionTemplate) -> UIImage? {
        samples.object(forKey: template.id as NSString)
    }

    /// Full-resolution sample photo for "Try a sample". Drawing 1440×2560 takes a moment, so
    /// it happens off the main thread, once.
    static func samplePhoto(for template: MotionTemplate) async -> UIImage? {
        if let cached = cachedSamplePhoto(for: template) { return cached }
        if let photo = SamplePhoto.image(for: template) {
            let image = UIImage(cgImage: photo)
            samples.setObject(image, forKey: template.id as NSString)
            return image
        }
        let palette = template.palette.map(\.rgb), style = template.artwork
        let drawn = await Task.detached(priority: .userInitiated) {
            SampleArtwork.make(palette: palette, style: style, size: CGSize(width: 1440, height: 2560))
                .map { UIImage(cgImage: $0) }
        }.value
        if let drawn { samples.setObject(drawn, forKey: template.id as NSString) }
        return drawn
    }
}

#Preview {
    let template = TemplateCatalog.template(id: "glow-up") ?? TemplateCatalog.all[0]
    return MotionPreview(image: ArtworkCache.image(for: template), config: template.modelConfig)
        .aspectRatio(9 / 16, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding()
}
