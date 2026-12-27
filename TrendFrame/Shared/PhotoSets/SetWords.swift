import CoreImage
import CoreText
import Foundation

/// Draws a design's words onto frames.
final class SetWords: @unchecked Sendable {
    struct Layer: Sendable {
        let id: Int
        var text: String
        /// The middle, from the top left, as a share of the picture.
        var x = 0.5, y: Double
        /// Share of the picture's short side.
        var size: Double
        var face: PhotoSet.Face, color: PhotoSet.Tint, back: PhotoSet.Back, motion: PhotoSet.Motion
        var start: Double, end: Double
    }
    let layers: [Layer]
    private let lock = NSLock()
    private var cache: [String: CIImage] = [:]

    init(_ layers: [Layer]) { self.layers = layers }

    func paint(_ frame: CIImage, at time: Double, size: CGSize) -> CIImage {
        var out = frame
        for layer in layers where time >= layer.start - 0.001 && time < layer.end {
            let overlay = layer
            if overlay.back == .photo || overlay.motion == .words {
                // The words share the first part of the time, so there is time left to read them all.
                let count = overlay.text.split(whereSeparator: \.isWhitespace).count, each = min(0.35, (layer.end - layer.start) * 0.55 / Double(max(1, count)))
                let place = (time - layer.start) / max(0.01, each), number = overlay.motion == .words ? min(count, Int(place) + 1) : count
                guard number > 0, let now = image(overlay, words: number, size: size) else { continue }
                // The very first word is there from the first frame, which is also the cover people see.
                let fresh = overlay.motion == .words && number == Int(place) + 1 && (number > 1 || layer.start > 0) ? min(1, (place - Double(number - 1)) * each / 0.12) : 1
                let off = min(1, (layer.end - time) / 0.3)
                var words = Self.clear(now, fresh)
                if number > 1, fresh < 1, let old = image(overlay, words: number - 1, size: size) { words = words.composited(over: old) }
                if overlay.back == .photo {
                    let black = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size))
                    // Dark photos are lifted inside the letters, or the words would sink into the black.
                    let lit = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.2)).cropped(to: black.extent).composited(over: out.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 0.75]))
                    let cut = lit.applyingFilter("CIBlendWithAlphaMask", parameters: [kCIInputBackgroundImageKey: black, kCIInputMaskImageKey: words])
                    // At the end the black goes and the whole picture is there.
                    out = Self.clear(cut, off).composited(over: out).cropped(to: CGRect(origin: .zero, size: size))
                } else { out = Self.clear(words, off).composited(over: out) }
                continue
            }
            if let image = image(layer, size: size) { out = Self.move(image, motion: layer.motion, start: layer.start, end: layer.end, at: time, size: size).composited(over: out) }
        }
        return out
    }

    private static func clear(_ image: CIImage, _ alpha: Double) -> CIImage {
        alpha >= 1 ? image : image.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: max(0, alpha))])
    }

    private static func move(_ image: CIImage, motion: PhotoSet.Motion, start: Double, end: Double, at time: Double, size: CGSize) -> CIImage {
        guard motion != .none else { return image }
        func ease(_ share: Double) -> Double { let x = min(1, max(0, share)); return 1 - (1 - x) * (1 - x) }
        let quick = min(0.3, (end - start) / 3)
        let on = ease((time - start + 0.02) / quick), off = ease((end - time) / quick)
        var out = image
        let x = image.extent.midX, y = image.extent.midY
        switch motion {
        case .pop:
            // Overshoots a little, then settles.
            let scale = on < 1 ? max(0.05, 1.12 * on) : 1 + 0.12 * max(0, 1 - (time - start - quick) / 0.12)
            out = out.transformed(by: CGAffineTransform(translationX: -x, y: -y).concatenating(CGAffineTransform(scaleX: scale, y: scale)).concatenating(CGAffineTransform(translationX: x, y: y)))
        case .rise: out = out.transformed(by: CGAffineTransform(translationX: 0, y: -(1 - on) * size.height * 0.05))
        case .fade, .none, .words: break
        }
        let alpha = min(on, off)
        return alpha >= 1 ? out : out.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)])
    }

    private func cached(_ key: String, _ make: () -> CIImage?) -> CIImage? {
        lock.lock()
        defer { lock.unlock() }
        if let hit = cache[key] { return hit }
        guard let made = make() else { return nil }
        if cache.count > 24 { cache.removeAll() }
        cache[key] = made
        return made
    }

    func image(_ overlay: Layer, size: CGSize) -> CIImage? {
        image(overlay, words: nil, size: size)
    }

    /// With a number, only that many words are drawn, each in its final place.
    private func image(_ overlay: Layer, words: Int?, size: CGSize) -> CIImage? {
        cached("overlay \(overlay.id) \(words ?? -1)") {
            let short = min(size.width, size.height)
            let middle = CGPoint(x: overlay.x * size.width, y: (1 - overlay.y) * size.height)
            if overlay.back == .photo { return Self.letters(overlay, words: words, size: size) }
            let points = overlay.size * short
            let line = NSMutableAttributedString(string: overlay.text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): Self.font(points, overlay.face),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: overlay.color.rgb.0, green: overlay.color.rgb.1, blue: overlay.color.rgb.2, alpha: 1),
            ])
            return Self.render(line, points: points, back: overlay.back, widest: size.width * 0.9, middle: middle, shown: words.flatMap { Self.end(of: $0, in: overlay.text) })
        }
    }

    static func font(_ points: Double, _ face: PhotoSet.Face) -> CTFont {
        switch face {
        case .clean: break
        case .rounded: return CTFontCreateWithName("ArialRoundedMTBold" as CFString, points, nil)
        case .serif: return CTFontCreateWithName("Georgia-Bold" as CFString, points, nil)
        case .poster: return CTFontCreateWithName("AvenirNextCondensed-Heavy" as CFString, points * 1.1, nil)
        case .script: return CTFontCreateWithName("SnellRoundhand-Black" as CFString, points * 1.15, nil)
        case .typed: return CTFontCreateWithName("Courier-Bold" as CFString, points, nil)
        }
        return CTFontCreateUIFontForLanguage(.emphasizedSystem, points, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, points, nil)
    }

    private static func render(_ text: NSMutableAttributedString, points: Double, back: PhotoSet.Back, widest: Double, middle: CGPoint, shown: Int? = nil) -> CIImage? {
        guard text.length > 0 else { return nil }
        let shown = NSRange(location: 0, length: min(text.length, shown ?? text.length)), hidden = NSRange(location: shown.length, length: text.length - shown.length)
        if hidden.length > 0 { text.addAttribute(NSAttributedString.Key(kCTForegroundColorAttributeName as String), value: CGColor(gray: 0, alpha: 0), range: hidden) }
        var align = CTTextAlignment.center
        let paragraph = withUnsafePointer(to: &align) {
            CTParagraphStyleCreate([CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: $0)], 1)
        }
        text.addAttribute(NSAttributedString.Key(kCTParagraphStyleAttributeName as String), value: paragraph, range: NSRange(location: 0, length: text.length))

        let setter = CTFramesetterCreateWithAttributedString(text)
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(), nil, CGSize(width: widest, height: 10000), nil)
        let pad = points * 0.45
        let area = CGRect(x: pad, y: pad, width: ceil(fit.width), height: ceil(fit.height))
        let frame = CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: area, transform: nil), nil)
        // A script "j" swings out past its own room. The picture grows on both sides for it, so the words stay where they were.
        let spill = max(0, (reach(frame) + points * 0.25 - area.width / 2 - pad).rounded(.up))
        let box = CGSize(width: area.width + (pad + spill) * 2, height: area.height + pad * 2)
        guard let context = CGContext(data: nil, width: Int(box.width), height: Int(box.height), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        if back == .dark || back == .light {
            context.setFillColor(back == .dark ? CGColor(srgbRed: 0.11, green: 0.1, blue: 0.08, alpha: 0.88) : CGColor(gray: 1, alpha: 0.95))
            context.addPath(CGPath(roundedRect: CGRect(origin: .zero, size: CGSize(width: Int(box.width), height: Int(box.height))),
                                   cornerWidth: pad * 0.6, cornerHeight: pad * 0.6, transform: nil))
            context.fillPath()
        } else if back == .shadow {
            context.setShadow(offset: CGSize(width: 0, height: -points * 0.03), blur: points * 0.22, color: CGColor(gray: 0, alpha: 0.95))
        }
        context.translateBy(x: spill, y: 0)
        if back == .outline {
            // The same letters drawn fat and black, then the real ones on top.
            let edge = NSMutableAttributedString(attributedString: text), all = shown
            edge.addAttribute(NSAttributedString.Key(kCTForegroundColorAttributeName as String), value: CGColor(gray: 0, alpha: 1), range: all)
            edge.addAttribute(NSAttributedString.Key(kCTStrokeColorAttributeName as String), value: CGColor(gray: 0, alpha: 1), range: all)
            edge.addAttribute(NSAttributedString.Key(kCTStrokeWidthAttributeName as String), value: -18, range: all)
            context.setLineJoin(.round)
            CTFrameDraw(CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(edge), CFRange(), CGPath(rect: area, transform: nil), nil), context)
        }
        CTFrameDraw(frame, context)
        if back == .shadow { CTFrameDraw(frame, context) } // a second pass firms up the shadow on bright video
        guard let image = context.makeImage() else { return nil }
        return CIImage(cgImage: image).transformed(by: CGAffineTransform(
            translationX: (middle.x - box.width / 2).rounded(), y: (middle.y - box.height / 2).rounded()))
    }

    /// How far the letters go from the middle of their line, on the side they go furthest.
    static func reach(_ frame: CTFrame) -> Double {
        (CTFrameGetLines(frame) as? [CTLine] ?? []).map { line in
            let half = (CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)) / 2, ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            return ink.isEmpty || ink.isInfinite ? half : max(half - ink.minX, ink.maxX - half)
        }.max() ?? 0
    }

    /// Where a number of words ends, counted the way attributed strings count.
    private static func end(of words: Int, in text: String) -> Int {
        var left = words, at = text.startIndex, inside = false
        while at < text.endIndex {
            if text[at].isWhitespace { if inside { left -= 1; if left == 0 { return NSRange(text.startIndex..<at, in: text).length } }; inside = false } else { inside = true }
            at = text.index(after: at)
        }
        return (text as NSString).length
    }

    /// Words stacked into a block, every row as wide as the block and stretched to fill its height.
    private static func letters(_ overlay: Layer, words shown: Int?, size: CGSize) -> CIImage? {
        let words = overlay.text.uppercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return nil }
        // Short words share a row, so no row turns into a giant.
        let most = max(6, words.map(\.count).max() ?? 6)
        var rows: [[Int]] = []
        for (index, word) in words.enumerated() {
            if let last = rows.last, last.reduce(0, { $0 + words[$1].count + 1 }) + word.count <= most, last.contains(where: { words[$0].count < 4 }) || word.count < 4 { rows[rows.count - 1].append(index) }
            else { rows.append([index]) }
        }
        let font = font(200, overlay.face)
        /// The outlines of some words on one line. Words not said yet keep their room.
        func path(_ row: [Int], all: Bool) -> CGPath {
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: row.map { words[$0] }.joined(separator: " "), attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
            var limit = 0
            for (place, index) in row.enumerated() where all || index < shown ?? .max { limit += (words[index] as NSString).length + (place > 0 ? 1 : 0) }
            let out = CGMutablePath()
            for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
                let count = CTRunGetGlyphCount(run)
                var glyphs = [CGGlyph](repeating: 0, count: count), places = [CGPoint](repeating: .zero, count: count), from = [CFIndex](repeating: 0, count: count)
                CTRunGetGlyphs(run, CFRange(), &glyphs); CTRunGetPositions(run, CFRange(), &places); CTRunGetStringIndices(run, CFRange(), &from)
                let used = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName as String] as! CTFont
                for at in 0..<count where from[at] < limit {
                    if let glyph = CTFontCreatePathForGlyph(used, glyphs[at], nil) { out.addPath(glyph, transform: CGAffineTransform(translationX: places[at].x, y: places[at].y)) }
                }
            }
            return out
        }
        let wide = min(0.94, overlay.size * 2) * size.width, gap = wide * 0.022
        let boxes = rows.map { path($0, all: true).boundingBoxOfPath }
        guard !boxes.contains(where: { $0.isEmpty || $0.isInfinite }) else { return nil }
        let natural = boxes.reduce(0) { $0 + $1.height * wide / $1.width }, room = size.height * 0.8 - gap * Double(rows.count - 1)
        let stretch = min(1.5, room / natural), tall = natural * stretch + gap * Double(rows.count - 1)
        guard let context = CGContext(data: nil, width: Int(wide.rounded(.up)), height: Int(tall.rounded(.up)), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        var top = tall
        for (row, box) in zip(rows, boxes) {
            let x = wide / box.width, y = x * stretch
            top -= box.height * y
            var place = CGAffineTransform(a: x, b: 0, c: 0, d: y, tx: -box.minX * x, ty: top - box.minY * y)
            if let moved = path(row, all: false).copy(using: &place) { context.addPath(moved); context.fillPath() }
            top -= gap
        }
        return context.makeImage().map { CIImage(cgImage: $0).transformed(by: CGAffineTransform(translationX: (overlay.x * size.width - wide / 2).rounded(), y: ((1 - overlay.y) * size.height - tall / 2).rounded())) }
    }
}
