import CoreGraphics
import CoreText
import Foundation

/// Draws a `TextLayout` into the bitmap the finish composites over the frame: the text
/// layer, with the style's stroke, shadows, pills or glow, and the optional scrim.
///
/// The layer is drawn from the canonical layout with a scaled CTM, so it is the same picture
/// at every resolution, and the bitmap is exactly the layer rect: anything that would spill
/// past it is clipped, so text can never leave the safe zone. Bitmaps are 8-bit sRGB,
/// premultiplied BGRA, like every other CoreGraphics bitmap in the app.
///
/// Shadow offsets and blurs are in device pixels, so they are scaled by `s` here; stroke
/// widths and shapes are in layer units and scale with the CTM.
enum TextLayerRenderer {
    /// The layer bitmap for a frame drawn at `s` pixels per canonical unit (render height /
    /// 1920), its top-left corner `fractionalOrigin` into the bitmap (`LayerPlacement`).
    ///
    /// `revealed` is Typewriter's count of graphemes showing; nil shows them all. Glyphs are
    /// drawn from the full layout, so they keep their final places as they appear, and 0
    /// draws no layer at all (nil).
    static func render(_ layout: TextLayout, color: HexColor, backdrop: TextBackdrop, revealed: Int?,
                       scale s: CGFloat, fractionalOrigin: CGPoint) -> CGImage? {
        guard !layout.lines.isEmpty, s > 0 else { return nil }
        // Glyphs whose UTF-16 index is below the cutoff show.
        var cutoff = layout.utf16Length
        if let revealed {
            guard revealed > 0 else { return nil }
            if revealed < layout.graphemeCount { cutoff = layout.graphemeUTF16Starts[revealed] }
        }
        let width = pixels(layout.layerSize.width * s + fractionalOrigin.x)
        let height = pixels(layout.layerSize.height * s + fractionalOrigin.y)
        guard width > 0, height > 0, let ctx = makeContext(width: width, height: height) else { return nil }
        // Layer units with y down, the layer's top-left corner at the fractional origin.
        ctx.translateBy(x: fractionalOrigin.x, y: CGFloat(height) - fractionalOrigin.y)
        ctx.scaleBy(x: s, y: -s)
        draw(layout, color: color, backdrop: backdrop, cutoff: cutoff, deviceScale: s, in: ctx)
        return ctx.makeImage()
    }

    /// The editor's style tile: "Aa" in `preset` and `color`, centered on a transparent
    /// bitmap of `pixelSize`, drawn by the same code as the video, so the tile is exact.
    /// Every style gets the same em (0.40 of the tile's shorter side) unless its decorations
    /// need more room, in which case it shrinks to fit.
    static func styleTile(_ preset: TextStylePreset, color: HexColor, pixelSize: CGSize) -> CGImage? {
        let layout = TextLayout.make("Aa", preset: preset)
        let width = Int(pixelSize.width.rounded()), height = Int(pixelSize.height.rounded())
        guard width > 0, height > 0, let ctx = makeContext(width: width, height: height) else { return nil }
        let size = layout.layerSize
        let s = min(0.40 * min(pixelSize.width, pixelSize.height) / layout.fontSize,
                    CGFloat(width) / size.width, CGFloat(height) / size.height)
        let origin = CGPoint(x: (CGFloat(width) - size.width * s) / 2, y: (CGFloat(height) - size.height * s) / 2)
        ctx.translateBy(x: origin.x, y: CGFloat(height) - origin.y)
        ctx.scaleBy(x: s, y: -s)
        draw(layout, color: color, backdrop: .none, cutoff: layout.utf16Length, deviceScale: s, in: ctx)
        return ctx.makeImage()
    }

    // MARK: - Passes

    /// Scrim, then Label's pills, then the style's glyph passes (§4.1), in layer units.
    private static func draw(_ layout: TextLayout, color: HexColor, backdrop: TextBackdrop, cutoff: Int,
                             deviceScale s: CGFloat, in ctx: CGContext) {
        let em = layout.fontSize
        // P: the shadow, stroke or glyph color that goes with the swatch.
        let partner = ColorMath.partner(for: color)
        let darkPartner = partner == Swatch.ink.hex
        ctx.textMatrix = .identity

        // The scrim: a soft rounded box around the whole glyph block, there from the first
        // grapheme. Drawn as a shadow only: the box itself is filled far outside the bitmap
        // and only its blurred shadow lands, offset back into place.
        let block = layout.glyphBlock
        if backdrop == .scrim, block.width > 0 {
            let box = block.insetBy(dx: -0.20 * em, dy: -0.20 * em)
            let away: CGFloat = 10_000  // device pixels
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: away, height: 0), blur: 0.30 * em * s,
                          color: darkPartner ? black(0.40) : cgColor(Swatch.white.hex, alpha: 0.50))
            ctx.addPath(roundedRect(box.offsetBy(dx: -away / s, dy: 0), radius: 0.35 * em))
            ctx.setFillColor(black(1))
            ctx.fillPath()
            ctx.restoreGState()
        }

        // Label: one pill per line, all filled as one path so overlaps don't double up. A
        // pill is the line box, 0.01 em taller at each end (consecutive lines touch), with
        // 0.42 em of padding either side. It appears whole with the line's first grapheme; an
        // empty line (two line breaks in a row) gets none.
        if layout.preset.treatment == .label {
            let pills = CGMutablePath()
            for i in layout.lines.indices where layout.lineRanges[i].location < cutoff && layout.lineWidths[i] > 0 {
                let line = layout.lineBox(i)
                pills.addPath(roundedRect(line.insetBy(dx: -0.42 * em, dy: -0.01 * em), radius: 0.30 * em))
            }
            ctx.addPath(pills)
            ctx.setFillColor(cgColor(color))
            ctx.fillPath(using: .winding)
        }

        switch layout.preset.treatment {
        case .legibility:
            // L(P): an ambient halo cast by a transparency layer that holds the contact shadow
            // and the single glyph fill, so the halo surrounds both.
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: 0.40 * em * s, color: cgColor(partner, alpha: darkPartner ? 0.38 : 0.45))
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.setShadow(offset: CGSize(width: 0, height: -0.035 * em * s), blur: 0.08 * em * s,
                          color: cgColor(partner, alpha: darkPartner ? 0.60 : 0.35))
            ctx.setFillColor(cgColor(color))
            drawGlyphs(layout, cutoff: cutoff, in: ctx)
            ctx.endTransparencyLayer()
            ctx.restoreGState()

        case .outline:
            // A 0.17 em stroke in P (0.085 em shows outside the glyph), then the fill on top.
            ctx.saveGState()
            ctx.setLineJoin(.round)
            ctx.setLineWidth(0.17 * em)
            ctx.setStrokeColor(cgColor(partner))
            ctx.setTextDrawingMode(.stroke)
            drawGlyphs(layout, cutoff: cutoff, in: ctx)
            ctx.setTextDrawingMode(.fill)
            ctx.setFillColor(cgColor(color))
            drawGlyphs(layout, cutoff: cutoff, in: ctx)
            ctx.restoreGState()

        case .label:
            ctx.setFillColor(cgColor(partner))
            drawGlyphs(layout, cutoff: cutoff, in: ctx)

        case .neon:
            // Glow color G: the swatch, or white for Ink (black can't glow). A dark backing,
            // a wide glow and a tight glow, each cast by the glyphs in G; then the hot core.
            let glow = color == Swatch.ink.hex ? Swatch.white.hex : color
            let passes: [(blur: CGFloat, shadow: CGColor)] = [
                (0.50, black(0.35)),
                (0.90, cgColor(glow, alpha: 0.75)),
                (0.28, cgColor(glow, alpha: 0.95)),
            ]
            for pass in passes {
                ctx.saveGState()
                ctx.setShadow(offset: .zero, blur: pass.blur * em * s, color: pass.shadow)
                ctx.setFillColor(cgColor(glow))
                drawGlyphs(layout, cutoff: cutoff, in: ctx)
                ctx.restoreGState()
            }
            let core = ColorMath.mix(glow, Swatch.white.hex, 0.70)
            ctx.setFillColor(CGColor(srgbRed: core.r, green: core.g, blue: core.b, alpha: 1))
            drawGlyphs(layout, cutoff: cutoff, in: ctx)
        }
    }

    /// Draws the glyphs whose UTF-16 index is below `cutoff`, each line flipped upright at
    /// its pen origin. Lines are in reading order, so the first unrevealed line ends it.
    private static func drawGlyphs(_ layout: TextLayout, cutoff: Int, in ctx: CGContext) {
        for (i, line) in layout.lines.enumerated() {
            let range = layout.lineRanges[i]
            guard range.location < cutoff else { break }
            let origin = layout.lineOrigins[i]
            ctx.saveGState()
            ctx.translateBy(x: origin.x, y: origin.y)
            ctx.scaleBy(x: 1, y: -1)
            ctx.textPosition = .zero
            if range.location + range.length <= cutoff {
                CTLineDraw(line, ctx)
            } else {
                drawRevealedGlyphs(of: line, cutoff: cutoff, in: ctx)
            }
            ctx.restoreGState()
        }
    }

    /// Typewriter's partial line: every run's glyphs tested one by one against the cutoff,
    /// and drawn in contiguous stretches. Testing each glyph, rather than cutting the run at
    /// an index, also handles RTL runs and reordered Indic vowels; a ligature shows with its
    /// first grapheme. (`CTRunDraw` over a whole line is pixel-identical to `CTLineDraw`.)
    private static func drawRevealedGlyphs(of line: CTLine, cutoff: Int, in ctx: CGContext) {
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { return }
        for run in runs {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            var indices = [CFIndex](repeating: 0, count: count)
            CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
            var first: Int?
            for glyph in 0...count {
                let shows = glyph < count && indices[glyph] < cutoff
                if shows, first == nil { first = glyph }
                if !shows, let start = first {
                    CTRunDraw(run, ctx, CFRange(location: start, length: glyph - start))
                    first = nil
                }
            }
        }
    }

    // MARK: - Helpers

    /// An 8-bit sRGB, premultiplied BGRA bitmap context.
    static func makeContext(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }

    /// Whole pixels to hold `length`: rounded up, ignoring float noise in the last digits.
    static func pixels(_ length: CGFloat) -> Int {
        Int((length - 1e-6).rounded(.up))
    }

    /// `hex` at `alpha`, in sRGB.
    private static func cgColor(_ hex: HexColor, alpha: CGFloat = 1) -> CGColor {
        let c = ColorMath.components(hex)
        return CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: alpha)
    }

    /// Pure black at `alpha` (the scrim and Neon's backing are black, not Ink).
    private static func black(_ alpha: CGFloat) -> CGColor {
        CGColor(srgbRed: 0, green: 0, blue: 0, alpha: alpha)
    }

    /// A rounded rect whose corners never exceed half its sides (a one-letter scrim is narrow).
    private static func roundedRect(_ rect: CGRect, radius: CGFloat) -> CGPath {
        CGPath(roundedRect: rect, cornerWidth: min(radius, rect.width / 2), cornerHeight: min(radius, rect.height / 2),
               transform: nil)
    }
}

// MARK: - Placement

/// Where a layer bitmap lands on a frame (§4.6). The layer's rect, scaled to the render size,
/// starts at a whole pixel plus a fraction: the bitmap starts at the whole pixel, and the
/// renderer draws the fraction inside it, so placement is exact at every resolution.
struct LayerPlacement: Equatable, Sendable {
    /// The bitmap's top-left pixel, y down: (floor(x), floor(y)).
    let origin: CGPoint
    /// x − floor(x), y − floor(y): the `fractionalOrigin` to render with.
    let fraction: CGPoint

    /// For a layer at `rect` (normalized, y down) on a frame of `renderSize` pixels.
    init(normalizedRect rect: CGRect, renderSize: CGSize) {
        // To a millionth of a pixel, so 567.99999999 lands on 568 rather than a sliver short.
        func snapped(_ v: CGFloat) -> CGFloat { (v * 1_000_000).rounded() / 1_000_000 }
        let x = snapped(rect.minX * renderSize.width), y = snapped(rect.minY * renderSize.height)
        origin = CGPoint(x: x.rounded(.down), y: y.rounded(.down))
        fraction = CGPoint(x: x - origin.x, y: y - origin.y)
    }

    /// Where Core Image (y up) puts the bottom-left corner of a bitmap `bitmapHeight` pixels
    /// tall: `ciY = H − yTop − bh`.
    func ciOrigin(bitmapHeight: Int, renderHeight: CGFloat) -> CGPoint {
        CGPoint(x: origin.x, y: renderHeight - origin.y - CGFloat(bitmapHeight))
    }
}

// MARK: - Watermark

/// The free plan's "▶ TrendFrame" badge, drawn last in the finish (§4.6).
///
/// Laid out once in canonical units, like the text, and drawn with a scaled CTM, so it is the
/// same picture at every resolution: at 1080p it is the old `VideoRenderer` badge pixel for
/// pixel (296 × 85), and at 4K exactly twice that. Its right edge is at 0.80 W and its bottom
/// at 0.75 H, in the band below the keep-out line that text never enters.
enum WatermarkBadge {
    /// 0.036 W at 1080p, computed exactly as the old badge did.
    static let fontSize: CGFloat = SafeZone.canonicalSize.width * 0.036

    /// The badge in canonical units (y down): the label plus half an em of padding all round,
    /// rounded up to whole units as the old badge's bitmap was.
    static let canonicalRect: CGRect = {
        let size = CGSize(width: (label.width + 2 * padding).rounded(.up),
                          height: (label.ascent + label.descent + 2 * padding).rounded(.up))
        return CGRect(x: SafeZone.watermarkMaxX * SafeZone.canonicalSize.width - size.width,
                      y: SafeZone.watermarkMaxY * SafeZone.canonicalSize.height - size.height,
                      width: size.width, height: size.height)
    }()

    /// The badge as fractions of the frame (y down): x 0.5259–0.8000, y 0.7057–0.7500.
    static var normalizedRect: CGRect {
        let unit = SafeZone.canonicalSize
        return CGRect(x: canonicalRect.minX / unit.width, y: canonicalRect.minY / unit.height,
                      width: canonicalRect.width / unit.width, height: canonicalRect.height / unit.height)
    }

    /// On a 16:9 frame nothing covers the bottom right corner, so it goes there, as large against
    /// the short side as on a 9:16 one.
    static func normalizedRect(wide: Bool) -> CGRect {
        guard wide else { return normalizedRect }
        let unit = SafeZone.canonicalSize, width = canonicalRect.width / unit.height, height = canonicalRect.height / unit.width
        return CGRect(x: 0.97 - width, y: 0.95 - height, width: width, height: height)
    }

    /// The badge bitmap at `s` pixels per canonical unit, its top-left corner
    /// `fractionalOrigin` into the bitmap (`LayerPlacement` of `normalizedRect`).
    static func render(scale s: CGFloat, fractionalOrigin: CGPoint) -> CGImage? {
        let size = canonicalRect.size
        let width = TextLayerRenderer.pixels(size.width * s + fractionalOrigin.x)
        let height = TextLayerRenderer.pixels(size.height * s + fractionalOrigin.y)
        guard s > 0, width > 0, height > 0,
              let ctx = TextLayerRenderer.makeContext(width: width, height: height) else { return nil }
        // Badge units with y up, from the badge's bottom-left corner: at 1080p this is the
        // identity, exactly the old badge's drawing.
        ctx.translateBy(x: fractionalOrigin.x, y: CGFloat(height) - fractionalOrigin.y - size.height * s)
        ctx.scaleBy(x: s, y: s)
        ctx.setShadow(offset: CGSize(width: 0, height: -fontSize * 0.06 * s), blur: fontSize * 0.3 * s,
                      color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.6))
        ctx.textPosition = CGPoint(x: padding, y: padding + label.descent)
        CTLineDraw(label.line, ctx)
        return ctx.makeImage()
    }

    private static var padding: CGFloat { fontSize * 0.5 }

    /// "▶ TrendFrame" in the system's emphasized UI font, white at α 0.88.
    private static let label: (line: CTLine, ascent: CGFloat, descent: CGFloat, width: CGFloat) = {
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, fontSize, nil)
            ?? SystemFont.ctFont(design: .standard, weight: .bold, width: .standard, size: fontSize)
        let text = NSAttributedString(string: "▶ TrendFrame", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 0.88),
        ])
        let line = CTLineCreateWithAttributedString(text)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        return (line, ascent, descent, width)
    }()
}
