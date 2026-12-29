import CoreGraphics
import CoreText
import Foundation

/// A text block laid out once, in canonical 1080 × 1920 units (1 unit is 1 px at 1080p).
///
/// Nothing here depends on the render size: `TextLayerRenderer` draws these same lines with
/// a scaled CTM, so line breaks are identical at 540p, 1080p and 4K, and the editor preview
/// and the export can't disagree about where a line breaks. Fonts come from the preset at
/// the fitted size; text keeps the case the user typed, and lines are centered.
///
/// Layer coordinates have y pointing down, with (0, 0) at the layer's top-left corner.
/// (`CTLine` is immutable, so a layout can be shared across threads.)
struct TextLayout: @unchecked Sendable {
    /// The text as laid out.
    let text: String
    let preset: TextStylePreset
    /// The fitted scale: 1, 0.975, 0.95 … down to the preset's floor (the editor rule), or to
    /// 0.30 for stored text (the render rule).
    let scale: Double
    /// The font size in canonical units, `round(preset.size × 1920 × scale × 2) / 2`. Every
    /// "em" in the style recipes is this size.
    let fontSize: CGFloat
    /// At most 3 lines, in reading order.
    let lines: [CTLine]
    /// Each line's UTF-16 range in `text`.
    let lineRanges: [CFRange]
    /// Each line's width without its trailing whitespace.
    let lineWidths: [CGFloat]
    /// Where each line's pen starts, in layer units: x centers the line (Core Text's flush
    /// offset, which also handles RTL lines and trailing whitespace), y is the baseline.
    let lineOrigins: [CGPoint]
    /// The fixed height of every line box: the preset's line height × em.
    let lineHeight: CGFloat
    /// The transparent border on every side of the layer, where shadows, strokes, pills,
    /// glows and the scrim draw: the preset's margin × em.
    let margin: CGFloat
    /// The layer in canonical units: (widest line + 2 margins) × (lines × line height + 2
    /// margins), never more than 777.6 × 576 (0.72 W × 0.30 H).
    let layerSize: CGSize
    /// `graphemeUTF16Starts[k]` is the UTF-16 offset where grapheme k starts. Typewriter
    /// reveals text by graphemes and draws glyphs by their UTF-16 string index.
    let graphemeUTF16Starts: [Int]
    /// `text.utf16.count`.
    let utf16Length: Int
    /// The text didn't fit even at scale 0.30, so the render rule kept the first 3 lines and
    /// ended the third with "…". Only stored text can get here (after an OS font change, say).
    let isOverLimit: Bool

    /// Graphemes (`String.count`), counting spaces and line breaks.
    var graphemeCount: Int { graphemeUTF16Starts.count }

    /// The layer as fractions of the frame's width and height, for `SafeZone.layerRect`.
    var normalizedSize: CGSize {
        CGSize(width: layerSize.width / SafeZone.canonicalSize.width,
               height: layerSize.height / SafeZone.canonicalSize.height)
    }

    /// Line `i`'s box in layer units: its visible width, centered, by the fixed line height.
    func lineBox(_ i: Int) -> CGRect {
        let inner = layerSize.width - 2 * margin
        return CGRect(x: margin + (inner - lineWidths[i]) / 2, y: margin + CGFloat(i) * lineHeight,
                      width: lineWidths[i], height: lineHeight)
    }

    /// The glyph block: the bounding box of the line boxes, in layer units. The scrim is drawn
    /// around it and the readability check samples the video under it.
    var glyphBlock: CGRect {
        guard !lines.isEmpty else { return CGRect(x: margin, y: margin, width: 0, height: 0) }
        return lines.indices.map(lineBox).reduce(CGRect.null) { $0.union($1) }
    }

    /// The resting layer's rect on the frame at `position` (normalized, y down).
    func layerRect(at position: TextPosition) -> CGRect {
        SafeZone.layerRect(normalizedSize: normalizedSize, position: position)
    }

    /// The glyph block on the frame at `position` (normalized, y down).
    func glyphBlockRect(at position: TextPosition) -> CGRect {
        let layer = layerRect(at: position), block = glyphBlock
        let unit = SafeZone.canonicalSize
        return CGRect(x: layer.minX + block.minX / unit.width, y: layer.minY + block.minY / unit.height,
                      width: block.width / unit.width, height: block.height / unit.height)
    }

    /// The resting layer's rect for `text`: its preset, or where the user dragged it, at the size
    /// the user pinched it to.
    func layerRect(for text: TextOverlay) -> CGRect {
        SafeZone.layerRect(normalizedSize: normalizedSize, position: text.position, anchor: text.anchor,
                           sizeScale: text.sizeScale)
    }

    /// Where a 16:9 frame puts `text`'s layer, and what its drawing is scaled by (`SafeZone.wide`).
    func wide(for text: TextOverlay) -> (rect: CGRect, map: CGAffineTransform, scale: CGFloat) {
        SafeZone.wide(normalizedSize: normalizedSize, position: text.position, anchor: text.anchor, sizeScale: text.sizeScale)
    }

    /// How much larger or smaller than the fitted size `text`'s layer is drawn (1 unless pinched).
    func drawScale(for text: TextOverlay) -> Double {
        SafeZone.effectiveSizeScale(text.sizeScale, normalizedSize: normalizedSize)
    }

    /// The glyph block on the frame for `text` (normalized, y down), following its placement.
    func glyphBlockRect(for text: TextOverlay, wide: Bool) -> CGRect {
        let tall = glyphBlockRect(for: text)
        return wide ? tall.applying(self.wide(for: text).map) : tall
    }

    private func glyphBlockRect(for text: TextOverlay) -> CGRect {
        let layer = layerRect(for: text), block = glyphBlock
        let scale = CGFloat(drawScale(for: text))
        let unit = SafeZone.canonicalSize
        return CGRect(x: layer.minX + block.minX * scale / unit.width, y: layer.minY + block.minY * scale / unit.height,
                      width: block.width * scale / unit.width, height: block.height * scale / unit.height)
    }

    // MARK: - Fitting

    enum Fit {
        case fits(TextLayout)
        /// The text needs more than 3 lines, or a layer larger than 0.72 W × 0.30 H, even at
        /// the preset's floor.
        case doesNotFit
    }

    /// The editor rule: the largest scale, in steps of 0.025 from 1 down to the preset's
    /// floor, at which the text takes at most 3 lines and the layer fits 777.6 × 576.
    /// Deterministic and resolution-independent: it works in canonical units only.
    static func fit(_ text: String, preset: TextStylePreset) -> Fit {
        let starts = graphemeStarts(of: text)
        var k = 0
        while true {
            // In thousandths, so the steps land exactly on the floors (0.45, 0.50, 0.55).
            let scale = Double(1000 - 25 * k) / 1000
            guard scale >= preset.floor else { return .doesNotFit }
            let trial = Trial(text, preset: preset, scale: scale)
            if trial.fits { return .fits(trial.layout(graphemeStarts: starts)) }
            k += 1
        }
    }

    /// The render rule, for stored text: never fails. The same scan, continued below the
    /// floor down to 0.30. Text that still doesn't fit is drawn at 0.30, with its first 3
    /// lines and "…" at the end of the third (`isOverLimit`). The layer bitmap clips anything
    /// else, so even then nothing leaves the safe zone.
    static func make(_ text: String, preset: TextStylePreset) -> TextLayout {
        let starts = graphemeStarts(of: text)
        var k = 0
        while true {
            let scale = Double(1000 - 25 * k) / 1000
            let trial = Trial(text, preset: preset, scale: scale)
            if trial.fits { return trial.layout(graphemeStarts: starts) }
            if scale <= minimumScale { return trial.truncatedLayout(graphemeStarts: starts) }
            k += 1
        }
    }

    /// Whether the editor takes `text` in this style: within `TextLimits`' caps, and fits.
    static func accepts(_ text: String, preset: TextStylePreset) -> Bool {
        guard TextLimits.passesCaps(text) else { return false }
        if case .fits = fit(text, preset: preset) { return true }
        return false
    }

    /// The render rule's smallest scale.
    static let minimumScale = 0.30

    /// The UTF-16 offset where each grapheme starts.
    static func graphemeStarts(of text: String) -> [Int] {
        var starts: [Int] = []
        starts.reserveCapacity(text.count)
        var offset = 0
        for character in text {
            starts.append(offset)
            offset += character.utf16.count
        }
        return starts
    }
}

// MARK: - One scale

/// The text broken into lines at one scale, with the measurements the fit rule checks.
private struct Trial {
    let text: String
    let preset: TextStylePreset
    let scale: Double
    let fontSize: CGFloat
    let font: CTFont
    let margin: CGFloat
    let lineHeight: CGFloat
    /// Up to 4 lines: a 4th means the text needs more than 3.
    let lines: [CTLine]
    let ranges: [CFRange]
    let widths: [CGFloat]

    init(_ text: String, preset: TextStylePreset, scale: Double) {
        self.text = text
        self.preset = preset
        self.scale = scale
        fontSize = CGFloat(preset.fontSize(scale: scale))
        font = SystemFont.ctFont(design: preset.design, weight: preset.weight, width: preset.width, size: fontSize)
        margin = CGFloat(preset.margin) * fontSize
        lineHeight = CGFloat(preset.lineHeight) * fontSize

        let attributed = Self.attributed(text, font: font, tracking: CGFloat(preset.tracking) * fontSize)
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        // Breaks at words, falls back to clusters for a word wider than the line, and honors
        // the line breaks the user typed.
        let innerWidth = Double(SafeZone.maxCanonicalLayerSize.width - 2 * margin)
        var lines: [CTLine] = [], ranges: [CFRange] = []
        var start = 0
        while start < attributed.length, lines.count <= TextLimits.maxLines {
            var count = CTTypesetterSuggestLineBreak(typesetter, start, innerWidth)
            if count <= 0 { count = CTTypesetterSuggestClusterBreak(typesetter, start, innerWidth) }
            guard count > 0 else { break }
            let range = CFRange(location: start, length: count)
            lines.append(CTTypesetterCreateLine(typesetter, range))
            ranges.append(range)
            start += count
        }
        self.lines = lines
        self.ranges = ranges
        widths = lines.map(Self.visibleWidth)
    }

    /// The attributes every line is set with. The color comes from the context, so each pass
    /// (stroke, shadow, glow, fill) picks its own.
    static func attributed(_ text: String, font: CTFont, tracking: CGFloat) -> NSAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]
        // Only when there is tracking: a kern of exactly 0 would switch the font's pair
        // kerning off ("AV", "To"), where any other value adds to it.
        if tracking != 0 {
            attributes[NSAttributedString.Key(kCTKernAttributeName as String)] = tracking
        }
        return NSAttributedString(string: text, attributes: attributes)
    }

    /// The line's typographic width without its trailing whitespace.
    static func visibleWidth(_ line: CTLine) -> CGFloat {
        max(0, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)))
    }

    var layerSize: CGSize {
        CGSize(width: (widths.max() ?? 0) + 2 * margin, height: CGFloat(lines.count) * lineHeight + 2 * margin)
    }

    /// At most 3 lines, and a layer within 777.6 × 576. The height check matters only for a
    /// font with unusually tall metrics; the hundredth of a unit absorbs rounding.
    var fits: Bool {
        let size = layerSize, limit = SafeZone.maxCanonicalLayerSize
        return lines.count <= TextLimits.maxLines && size.width <= limit.width + 0.01 && size.height <= limit.height + 0.01
    }

    func layout(graphemeStarts: [Int], isOverLimit: Bool = false) -> TextLayout {
        layout(lines: lines, ranges: ranges, widths: widths, graphemeStarts: graphemeStarts, isOverLimit: isOverLimit)
    }

    /// The first 3 lines, the third running on to the end of the text and cut with "…".
    func truncatedLayout(graphemeStarts: [Int]) -> TextLayout {
        let keep = TextLimits.maxLines
        guard lines.count > keep else { return layout(graphemeStarts: graphemeStarts, isOverLimit: true) }
        let last = keep - 1, start = ranges[last].location
        // The rest of the text on one line. Its line breaks become spaces (one UTF-16 unit
        // each, so string indices still match `text` for Typewriter).
        let flattened = String(String.UnicodeScalarView(text.unicodeScalars.map {
            CharacterSet.newlines.contains($0) ? " " : $0
        }))
        let attributed = Self.attributed(flattened, font: font, tracking: CGFloat(preset.tracking) * fontSize)
        let rest = CTTypesetterCreateLine(CTTypesetterCreateWithAttributedString(attributed),
                                          CFRange(location: start, length: attributed.length - start))
        let ellipsis = CTLineCreateWithAttributedString(Self.attributed("\u{2026}", font: font, tracking: 0))
        let innerWidth = Double(SafeZone.maxCanonicalLayerSize.width - 2 * margin)
        var width = innerWidth
        var truncated = CTLineCreateTruncatedLine(rest, width, .end, ellipsis) ?? lines[last]
        // Core Text can overshoot the width by a few units (measured up to 5): cut shorter until
        // the line fits. Each try drops at least a glyph, so this ends within a step or two.
        var tries = 0
        while Double(Self.visibleWidth(truncated)) > innerWidth, tries < 8 {
            width -= Double(Self.visibleWidth(truncated)) - innerWidth + 1
            guard width > 0, let tighter = CTLineCreateTruncatedLine(rest, width, .end, ellipsis) else { break }
            truncated = tighter
            tries += 1
        }
        let newLines = Array(lines.prefix(last)) + [truncated]
        let newRanges = Array(ranges.prefix(last)) + [CFRange(location: start, length: attributed.length - start)]
        return layout(lines: newLines, ranges: newRanges, widths: newLines.map(Self.visibleWidth),
                      graphemeStarts: graphemeStarts, isOverLimit: true)
    }

    private func layout(lines: [CTLine], ranges: [CFRange], widths: [CGFloat], graphemeStarts: [Int],
                        isOverLimit: Bool) -> TextLayout {
        let limit = SafeZone.maxCanonicalLayerSize
        let size = CGSize(width: min((widths.max() ?? 0) + 2 * margin, limit.width),
                          height: min(CGFloat(lines.count) * lineHeight + 2 * margin, limit.height))
        // Fixed line boxes: the baseline sits where the preset font's own ascent and descent
        // center in the box, whatever fallback fonts a line uses, so spacing never varies.
        let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
        let inner = Double(size.width - 2 * margin)
        let origins = lines.enumerated().map { i, line in
            CGPoint(x: margin + CGFloat(CTLineGetPenOffsetForFlush(line, 0.5, inner)),
                    y: margin + CGFloat(i) * lineHeight + (lineHeight - (ascent + descent)) / 2 + ascent)
        }
        return TextLayout(text: text, preset: preset, scale: scale, fontSize: fontSize, lines: lines,
                          lineRanges: ranges, lineWidths: widths, lineOrigins: origins, lineHeight: lineHeight,
                          margin: margin, layerSize: size, graphemeUTF16Starts: graphemeStarts,
                          utf16Length: (text as NSString).length, isOverLimit: isOverLimit)
    }
}
