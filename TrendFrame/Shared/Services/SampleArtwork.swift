import CoreGraphics
import Foundation

/// Procedurally drawn "sample photo" (sky, sun, layered hills) in a template's palette.
///
/// Used for template thumbnails, onboarding, and the "Try a sample" button, so the app
/// looks complete with no bundled image assets and works with an empty photo library.
/// Pure CoreGraphics: no UIKit, so it also runs in macOS tests.
enum SampleArtwork {
    static func make(palette: [UInt32], size: CGSize) -> CGImage? {
        let width = Int(size.width), height = Int(size.height)
        guard width > 0, height > 0,
              let ctx = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              )
        else { return nil }

        let w = size.width, h = size.height
        let top = palette[safe: 0] ?? 0x111111
        let mid = palette[safe: 1] ?? 0x555555
        let glow = palette[safe: 2] ?? 0xFFFFFF

        // Sky (CoreGraphics is y-up: y = h is the top of the image).
        let sky = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: [Palette.cg(top), Palette.cg(mid), Palette.cg(Palette.mix(mid, glow, 0.35))] as CFArray,
            locations: [0, 0.62, 1]
        )!
        ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: h * 0.3), options: [.drawsAfterEndLocation])

        // Stars: deterministic pseudo-random so every render of a template matches.
        var seed: UInt64 = UInt64(truncatingIfNeeded: Int(top) &* 31 &+ Int(glow))
        func rand() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((seed >> 33) % 10_000) / 10_000
        }
        for _ in 0..<70 {
            let r = (0.6 + rand() * 1.6) * w / 1080
            let p = CGPoint(x: rand() * w, y: h * (0.62 + rand() * 0.38))
            ctx.setFillColor(CGColor(gray: 1, alpha: 0.25 + rand() * 0.5))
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
        ctx.drawRadialGradient(halo, startCenter: sun, startRadius: sunR * 0.8, endCenter: sun, endRadius: sunR * 3.2, options: [])
        ctx.setFillColor(Palette.cg(Palette.mix(glow, 0xFFFFFF, 0.25)))
        ctx.fillEllipse(in: CGRect(x: sun.x - sunR, y: sun.y - sunR, width: sunR * 2, height: sunR * 2))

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

        return ctx.makeImage()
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
