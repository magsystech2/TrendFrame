import SwiftUI
import UIKit

/// Live, looping preview of a `MotionStyle` applied to an image.
///
/// Uses the exact same `MotionStyle.frame(at:)` math as `VideoRenderer`, so the
/// preview matches the exported video frame for frame. Respects Reduce Motion.
struct MotionPreview: View {
    let image: Image
    let motion: MotionStyle
    var duration: Double = 5
    var isPlaying = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation(paused: !isPlaying || reduceMotion)) { context in
                let t = reduceMotion
                    ? 0.4
                    : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: duration) / duration
                let frame = motion.frame(at: t)

                image
                    .resizable()
                    .scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .scaleEffect(frame.scale)
                    .rotationEffect(.degrees(frame.rotation))
                    .offset(x: frame.offset.x * geo.size.width, y: frame.offset.y * geo.size.height)
                    .overlay(Color.white.opacity(frame.flash))
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }
}

/// Caches the procedurally drawn sample artwork per template (it's drawn once, on demand).
@MainActor
enum ArtworkCache {
    private static var thumbnails: [String: Image] = [:]

    /// Small artwork for cards and previews.
    static func image(for template: MotionTemplate) -> Image {
        if let cached = thumbnails[template.id] { return cached }
        let image = SampleArtwork.make(palette: template.palette, size: CGSize(width: 432, height: 768))
            .map { Image(decorative: $0, scale: 1) } ?? Image(systemName: "photo")
        thumbnails[template.id] = image
        return image
    }

    /// Full-resolution sample photo for "Try a sample".
    static func samplePhoto(for template: MotionTemplate) -> UIImage? {
        SampleArtwork.make(palette: template.palette, size: CGSize(width: 1440, height: 2560))
            .map { UIImage(cgImage: $0) }
    }
}

#Preview {
    MotionPreview(image: ArtworkCache.image(for: TemplateCatalog.all[1]), motion: .heartbeat)
        .aspectRatio(9 / 16, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding()
}
