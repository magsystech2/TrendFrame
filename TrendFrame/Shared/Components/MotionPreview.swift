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
        let duration = max(config.durationSeconds, 0.1)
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
                ctx.opacity = alpha
                ctx.blendMode = blend.graphicsBlendMode
                ctx.transform = transform.concatenating(ctx.transform)
                if grade.isEmpty {
                    ctx.draw(photo, in: photoRect)
                } else {
                    // The grade applies to the photo alone, like the export's baked photo.
                    ctx.drawLayer { layer in
                        layer.draw(photo, in: photoRect)
                        for step in grade {
                            var stepContext = layer
                            switch step {
                            case let .selfBlend(alpha, blend):
                                stepContext.opacity = alpha
                                stepContext.blendMode = blend.graphicsBlendMode
                                stepContext.draw(photo, in: photoRect)
                            case let .fill(color, blend):
                                stepContext.blendMode = blend.graphicsBlendMode
                                stepContext.fill(Path(photoRect), with: .color(color.color))
                            }
                        }
                    }
                }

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
    private static var thumbnails: [String: Image] = [:]

    /// Small artwork for cards and previews.
    static func image(for template: MotionTemplate) -> Image {
        if let cached = thumbnails[template.id] { return cached }
        let image = SampleArtwork.make(palette: template.palette.map(\.rgb), style: template.artwork,
                                       size: CGSize(width: 432, height: 768))
            .map { Image(decorative: $0, scale: 1) } ?? Image(systemName: "photo")
        thumbnails[template.id] = image
        return image
    }

    /// Full-resolution sample photo for "Try a sample".
    static func samplePhoto(for template: MotionTemplate) -> UIImage? {
        SampleArtwork.make(palette: template.palette.map(\.rgb), style: template.artwork,
                           size: CGSize(width: 1440, height: 2560))
            .map { UIImage(cgImage: $0) }
    }
}

#Preview {
    let template = TemplateCatalog.template(id: "beat-drop") ?? TemplateCatalog.all[0]
    return MotionPreview(image: ArtworkCache.image(for: template), config: template.modelConfig)
        .aspectRatio(9 / 16, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding()
}
