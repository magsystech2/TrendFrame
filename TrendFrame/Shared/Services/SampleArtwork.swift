import CoreGraphics
import Foundation

/// Procedurally drawn sample photos in a template's palette: a landscape (sky, sun and
/// layered hills), the same hills at night with no sun, or a backlit head-and-shoulders portrait.
///
/// Used for template thumbnails, onboarding, and the "Try a sample" button, so the app
/// looks complete if a sample photo is missing, and works with an empty photo library.
/// Pure CoreGraphics: no UIKit, so it also runs in macOS tests.
enum SampleArtwork {
    private typealias Colors = (top: UInt32, mid: UInt32, glow: UInt32)

    static func make(palette: [UInt32], style: ArtworkStyle = .landscape, size: CGSize) -> CGImage? {
        let width = Int(size.width), height = Int(size.height)
        guard width > 0, height > 0,
              let ctx = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              )
        else { return nil }

        let colors: Colors = (palette[safe: 0] ?? 0x111111, palette[safe: 1] ?? 0x555555, palette[safe: 2] ?? 0xFFFFFF)
        // Deterministic pseudo-random numbers, so every render of a template matches.
        var random = SeededRandom(state: UInt64(truncatingIfNeeded: Int(colors.top) &* 31 &+ Int(colors.glow)))
        switch style {
        case .landscape: drawLandscape(in: ctx, size: size, colors: colors, random: &random)
        case .night: drawLandscape(in: ctx, size: size, colors: colors, random: &random, sun: false)
        case .portrait: drawPortrait(in: ctx, size: size, colors: colors, random: &random)
        }
        return ctx.makeImage()
    }

    /// Sky, stars, a sun and three ridges. CoreGraphics is y-up: y = h is the top. Without the
    /// sun, only a faint glow is left on the horizon.
    private static func drawLandscape(in ctx: CGContext, size: CGSize, colors: Colors, random: inout SeededRandom,
                                      sun showsSun: Bool = true) {
        let w = size.width, h = size.height
        let (top, mid, glow) = colors

        let sky = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: [Palette.cg(top), Palette.cg(mid), Palette.cg(Palette.mix(mid, glow, 0.35))] as CFArray,
            locations: [0, 0.62, 1]
        )!
        ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: h * 0.3), options: [.drawsAfterEndLocation])

        for _ in 0..<70 {
            let r = (0.6 + random.next() * 1.6) * w / 1080
            let p = CGPoint(x: random.next() * w, y: h * (0.62 + random.next() * 0.38))
            ctx.setFillColor(CGColor(gray: 1, alpha: 0.25 + random.next() * 0.5))
            ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
        }

        // Sun with a soft halo.
        let sun = CGPoint(x: w * 0.64, y: h * 0.5)
        let sunR = w * 0.17
        let halo = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: [Palette.cg(glow, alpha: 0.55), Palette.cg(glow, alpha: 0)] as CFArray,
            locations: [0, 1]
        )!
        if showsSun {
            ctx.drawRadialGradient(halo, startCenter: sun, startRadius: sunR * 0.8, endCenter: sun, endRadius: sunR * 3.2, options: [])
            ctx.setFillColor(Palette.cg(Palette.mix(glow, 0xFFFFFF, 0.25)))
            ctx.fillEllipse(in: CGRect(x: sun.x - sunR, y: sun.y - sunR, width: sunR * 2, height: sunR * 2))
        } else {
            ctx.setAlpha(0.45)
            ctx.drawRadialGradient(halo, startCenter: CGPoint(x: sun.x, y: h * 0.44), startRadius: 0,
                                   endCenter: CGPoint(x: sun.x, y: h * 0.44), endRadius: sunR * 3.4, options: [])
            ctx.setAlpha(1)
        }

        // Three ridge layers, back to front, getting darker.
        let layers: [(base: CGFloat, amp: CGFloat, freq: CGFloat, phase: CGFloat, color: UInt32)] = [
            (0.46, 0.07, 2.1, 0.4, Palette.mix(mid, top, 0.55)),
            (0.36, 0.09, 1.4, 2.0, Palette.mix(top, 0x000000, 0.25)),
            (0.22, 0.06, 2.8, 4.1, Palette.mix(top, 0x000000, 0.6)),
        ]
        for layer in layers {
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0, y: 0))
            let steps = 48
            for i in 0...steps {
                let x = CGFloat(i) / CGFloat(steps)
                let ridge = sin(x * .pi * layer.freq + layer.phase) * 0.6 + sin(x * .pi * layer.freq * 2.7 + layer.phase) * 0.4
                path.addLine(to: CGPoint(x: x * w, y: h * (layer.base + layer.amp * ridge)))
            }
            path.addLine(to: CGPoint(x: w, y: 0))
            path.closeSubpath()
            ctx.addPath(path)
            ctx.setFillColor(Palette.cg(layer.color))
            ctx.fillPath()
        }
    }

    /// A backlit head-and-shoulders silhouette against soft out-of-focus lights, for the
    /// templates made for faces. CoreGraphics is y-up: y = h is the top.
    private static func drawPortrait(in ctx: CGContext, size: CGSize, colors: Colors, random: inout SeededRandom) {
        let w = size.width, h = size.height
        let (top, mid, glow) = colors
        let space = CGColorSpace(name: CGColorSpace.sRGB)

        // Backdrop: the palette's darkest tone at the top, warming toward the bottom.
        let backdrop = CGGradient(
            colorsSpace: space,
            colors: [Palette.cg(top), Palette.cg(Palette.mix(top, mid, 0.5)), Palette.cg(Palette.mix(top, mid, 0.8))] as CFArray,
            locations: [0, 0.55, 1]
        )!
        ctx.drawLinearGradient(backdrop, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: 0), options: [])

        // Out-of-focus lights behind the subject.
        for _ in 0..<18 {
            let r = (0.025 + 0.07 * random.next() * random.next()) * w
            let p = CGPoint(x: random.next() * w, y: h * (0.3 + random.next() * 0.7))
            let alpha = 0.07 + random.next() * 0.2
            let disc = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
            ctx.setFillColor(Palette.cg(glow, alpha: alpha))
            ctx.fillEllipse(in: disc)
            ctx.setStrokeColor(Palette.cg(glow, alpha: alpha * 0.8))
            ctx.setLineWidth(r * 0.08)
            ctx.strokeEllipse(in: disc.insetBy(dx: r * 0.04, dy: r * 0.04))
        }

        // Backlight behind the head.
        let head = CGPoint(x: w * 0.5, y: h * 0.585)
        let halo = CGGradient(
            colorsSpace: space,
            colors: [Palette.cg(Palette.mix(glow, 0xFFFFFF, 0.3), alpha: 0.95), Palette.cg(glow, alpha: 0.4), Palette.cg(glow, alpha: 0)] as CFArray,
            locations: [0, 0.35, 1]
        )!
        ctx.drawRadialGradient(halo, startCenter: head, startRadius: 0, endCenter: head, endRadius: w * 0.72, options: [])

        // Shoulders: arms falling away at the frame edges, rounded shoulder caps, and the
        // trapezius sloping up to the neck.
        let shoulders = CGMutablePath()
        shoulders.move(to: CGPoint(x: -0.02 * w, y: -1))
        shoulders.addLine(to: CGPoint(x: -0.02 * w, y: 0.25 * h))
        shoulders.addCurve(to: CGPoint(x: 0.13 * w, y: 0.352 * h),
                           control1: CGPoint(x: 0.0 * w, y: 0.32 * h), control2: CGPoint(x: 0.05 * w, y: 0.348 * h))
        shoulders.addCurve(to: CGPoint(x: 0.42 * w, y: 0.405 * h),
                           control1: CGPoint(x: 0.25 * w, y: 0.36 * h), control2: CGPoint(x: 0.36 * w, y: 0.385 * h))
        shoulders.addLine(to: CGPoint(x: 0.58 * w, y: 0.405 * h))
        shoulders.addCurve(to: CGPoint(x: 0.87 * w, y: 0.352 * h),
                           control1: CGPoint(x: 0.64 * w, y: 0.385 * h), control2: CGPoint(x: 0.75 * w, y: 0.36 * h))
        shoulders.addCurve(to: CGPoint(x: 1.02 * w, y: 0.25 * h),
                           control1: CGPoint(x: 0.95 * w, y: 0.348 * h), control2: CGPoint(x: 1.0 * w, y: 0.32 * h))
        shoulders.addLine(to: CGPoint(x: 1.02 * w, y: -1))
        shoulders.closeSubpath()

        // The silhouette, rim-lit by a glow-colored shadow. The transparency layer gives the
        // head, neck and shoulders one shared outline.
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: w * 0.07, color: Palette.cg(glow, alpha: 0.9))
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setFillColor(Palette.cg(Palette.mix(top, 0x000000, 0.5)))
        ctx.fillEllipse(in: CGRect(x: head.x - w * 0.145, y: head.y - h * 0.105, width: w * 0.29, height: h * 0.21))
        ctx.fill(CGRect(x: w * 0.44, y: h * 0.38, width: w * 0.12, height: h * 0.13))
        ctx.addPath(shoulders)
        ctx.fillPath()
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }
}

/// The sample art's deterministic pseudo-random numbers (a 64-bit LCG), in 0..<1.
private struct SeededRandom {
    var state: UInt64

    mutating func next() -> CGFloat {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return CGFloat((state >> 33) % 10_000) / 10_000
    }
}

/// Hex color helpers that work without UIKit.
enum Palette {
    static func cg(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
        CGColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    /// Linear blend between two hex colors, `t` = 0 → a, 1 → b.
    static func mix(_ a: UInt32, _ b: UInt32, _ t: CGFloat) -> UInt32 {
        func channel(_ shift: UInt32) -> UInt32 {
            let ca = CGFloat((a >> shift) & 0xFF), cb = CGFloat((b >> shift) & 0xFF)
            return UInt32((ca + (cb - ca) * t).rounded()) << shift
        }
        return channel(16) | channel(8) | channel(0)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
