import CoreGraphics
import CoreText
import Foundation

/// Type a scene can set. All of these faces come with iOS.
enum SceneFont: String, Sendable {
    case masthead = "Didot-Bold"
    case label = "AvenirNextCondensed-DemiBold"
    case handwriting = "BradleyHandITCTT-Bold"

    func font(_ size: Double) -> CTFont { CTFontCreateWithName(rawValue as CFString, CGFloat(size), nil) }

    func line(_ text: String, size: Double, color: CGColor) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font(size),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]))
    }

    /// The width of `text` set at 1 point.
    func unitWidth(_ text: String) -> Double {
        CTLineGetTypographicBounds(line(text, size: 100, color: CGColor(gray: 0, alpha: 1)), nil, nil, nil) / 100
    }

    var capHeight: Double { Double(CTFontGetCapHeight(font(100))) / 100 }
}

/// Builds the frames of the layered templates: the ones with a `scene` in their
/// `model_config`. Where the other templates move one flat photo, a scene moves the subject
/// apart from its background, or sets the photo in a print, a strip or a contact sheet.
///
/// Pure and deterministic, like `FrameComposer`.
enum SceneComposer {
    /// The layers a scene draws from, for `SubjectLayers.make`.
    static func layers(for scene: SceneType) -> Set<PhotoLayer> {
        switch scene {
        case .depth, .orbit, .dollyZoom: [.photo, .subject, .farPlate]
        case .drop: [.photo, .subject, .plate, .softPlate]
        case .colorPop: [.photo, .subject, .mono]
        case .cover: [.photo, .subject, .plate]
        case .photobooth: [.photo, .mono, .softPhoto]
        case .instantPrint: [.photo, .mono]
        case .superEight: [.photo, .film]
        case .contactSheet: [.photo, .mono]
        case .flash: [.photo, .subject, .litSubject, .subjectShadow, .plate]
        default: []
        }
    }

    static func ops(for scene: SceneType, config: ModelConfig, at t: Double, size: CGSize, info: SceneInfo) -> [DrawOp] {
        let stage = Stage(config: config, t: t, size: size, info: info)
        let ops: [DrawOp] = switch scene {
        case .depth: stage.depth()
        case .orbit: stage.orbit()
        case .dollyZoom: stage.dollyZoom()
        case .drop: stage.drop()
        case .colorPop: stage.colorPop()
        case .cover: stage.cover()
        case .photobooth: stage.photobooth()
        case .instantPrint: stage.instantPrint()
        case .superEight: stage.superEight()
        case .contactSheet: stage.contactSheet()
        case .flash: stage.flash()
        default: []
        }
        return ([.fill(.black(1), blend: .normal)] + ops).filter(\.isVisible)
    }
}

/// One frame of a scene.
private struct Stage {
    let config: ModelConfig
    let t: Double
    let size: CGSize
    let info: SceneInfo

    var w: Double { Double(size.width) }
    var h: Double { Double(size.height) }
    var seconds: Double { t * config.clipDuration }
    var hasSubject: Bool { info.subject != nil }
    /// The photo's rect in the frame before any move.
    var photoRect: CGRect { FrameComposer.photoRect(photoSize: info.photoSize, in: size) }

    // MARK: Helpers

    /// A slow, even move that starts and lands softly.
    var glide: Double { 0.5 - 0.5 * cos(.pi * t) }

    func step(_ from: Double, _ to: Double) -> Double { Easing.smoothstep(from, to, t) }
    func mix(_ a: Double, _ b: Double, _ p: Double) -> Double { a + (b - a) * p }

    /// Scale and turn about `anchor`, then shift by fractions of the frame.
    func move(_ scale: Double, dx: Double = 0, dy: Double = 0, turn: Double = 0, about anchor: CGPoint) -> CGAffineTransform {
        CGAffineTransform(translationX: anchor.x + dx * w, y: anchor.y + dy * h)
            .rotated(by: turn * .pi / 180)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -anchor.x, y: -anchor.y)
    }

    /// Somewhere in the frame, from fractions of the photo.
    func place(_ rect: CGRect) -> CGRect {
        let p = photoRect
        return CGRect(x: p.minX + rect.minX * p.width, y: p.minY + rect.minY * p.height,
                      width: rect.width * p.width, height: rect.height * p.height)
    }

    /// What the eye goes to: the face, else the top of the subject, else a little above center.
    var focus: CGPoint {
        var point = CGPoint(x: w * 0.5, y: h * 0.42)
        if let face = info.face.map(place) {
            point = CGPoint(x: face.midX, y: face.midY)
        } else if let subject = info.subject.map(place) {
            point = CGPoint(x: subject.midX, y: subject.minY + min(subject.height * 0.3, w * 0.3))
        }
        // Kept inside the frame, so a zoom about it covers every edge evenly enough.
        return CGPoint(x: min(max(point.x, w * 0.3), w * 0.7), y: min(max(point.y, h * 0.25), h * 0.65))
    }

    func vignette(_ alpha: Double, clear: Double = 0.5) -> DrawOp {
        .radial(center: CGPoint(x: w / 2, y: h / 2), radius: hypot(w, h) / 2, stops: [
            GradientStop(0, .black(0)), GradientStop(clear, .black(0)), GradientStop(1, .black(alpha)),
        ], blend: .normal)
    }

    func grain(_ alpha: Double, fps: Double = 24) -> DrawOp {
        let index = Int(seconds * fps), tile = w * 0.12
        return .grain(offset: CGPoint(x: Noise.unit(index, 1) * tile, y: Noise.unit(index, 2) * tile),
                      tileSize: tile, alpha: alpha, blend: .overlay)
    }

    /// A flash that went off `since` seconds ago.
    func burst(_ since: Double, strength: Double = 0.9, speed: Double = 9) -> DrawOp {
        .fill(.white(since < 0 ? 0 : strength * exp(-since * speed)), blend: .normal)
    }

    /// Background, then subject, each under its own move. Without a clear subject the photo
    /// takes the subject's move, so the clip still has a camera.
    func apart(back: CGAffineTransform, front: CGAffineTransform, blur: Double, between: [DrawOp] = []) -> [DrawOp] {
        guard hasSubject else { return [.layer(.photo, transform: back, alpha: 1, blend: .normal)] + between }
        return [
            .layer(.plate, transform: back, alpha: 1, blend: .normal),
            .layer(.softPlate, transform: back, alpha: blur, blend: .normal),
        ] + between + [.layer(.subject, transform: front, alpha: 1, blend: .normal)]
    }

    // MARK: 3D

    /// The photo as a camera sees it that moved: far things, the ground and the subject each by
    /// how near they are. `cover` keeps the photo's edges out of the frame, and `zoom` closes in
    /// on the whole picture on top of that.
    func relief(_ camera: (Relief) -> Relief.Camera, cover: (Relief) -> Double, zoom: Double) -> [DrawOp] {
        guard let relief = info.relief else { return [.layer(.photo, transform: move(1.04 * zoom, about: focus), alpha: 1, blend: .normal)] }
        var camera = camera(relief)
        camera.toward = CGPoint(x: (focus.x - photoRect.minX) / photoRect.width, y: (focus.y - photoRect.minY) / photoRect.height)
        let place = move(cover(relief), about: CGPoint(x: w / 2, y: h / 2)).concatenating(move(zoom, about: focus))
        let back = relief.bend(front: false, camera)
        guard hasSubject else { return [.relief(.photo, bend: back, transform: place, alpha: 1)] }
        return [.relief(.farPlate, bend: back, transform: place, alpha: 1),
                .relief(.subject, bend: relief.bend(front: true, camera), transform: place, alpha: 1)]
    }

    /// The camera slides past the photo from one side to the other and closes in on the subject.
    func depth() -> [DrawOp] {
        let p = glide, reach = 0.045
        return relief({ _ in Relief.Camera(x: mix(-reach, reach, p), push: 0.05 * p) }, cover: { $0.cover(x: reach, push: 0.05) }, zoom: mix(1, 1.08, p))
            + [vignette(0.24 * step(0, 0.6)), grain(0.05)]
    }

    /// A small circle around the subject. Ends where it starts.
    func orbit() -> [DrawOp] {
        let a = 2 * .pi * t, reach = 0.042, rise = 0.014
        return relief({ _ in Relief.Camera(x: -reach * cos(a), y: -rise * sin(a), push: 0.02 + 0.02 * sin(a)) },
                      cover: { $0.cover(x: reach, y: rise, push: 0.04) }, zoom: 1.01 + 0.01 * sin(a))
            + [vignette(0.22)]
    }

    /// The film trick: the subject holds still while the world behind stretches.
    func dollyZoom() -> [DrawOp] {
        let p = Easing.inOut(t)
        // Without a subject there is nothing to hold still, so the camera only closes in.
        guard hasSubject else { return [.layer(.photo, transform: move(mix(1.02, 1.4, p), about: focus), alpha: 1, blend: .normal), vignette(0.2 + 0.25 * p), grain(0.05)] }
        // Half again as large at the end, as far away as the photo goes.
        return relief({ Relief.Camera(push: -0.52 * p / max(Double($0.pivot), 0.2), onlyBehind: true) }, cover: { _ in 1 }, zoom: mix(1.03, 1.005, p))
            + [vignette(0.2 + 0.25 * p), grain(0.05)]
    }

    /// Builds on the beat, then the subject jumps out of a dark, blurred background.
    func drop() -> [DrawOp] {
        let frame = MotionEngine.frame(for: config, at: t, aspect: w / h, overscan: 1)
        let landed = t >= 0.5 ? 1 - exp(-(t - 0.5) * config.clipDuration * 9) : 0
        let kick = frame.drop
        let back = move(1.06 + 0.5 * (frame.scale - 1) + 0.05 * landed, about: focus)
        let front = move(1.02 + (frame.scale - 1) * 0.9 + 0.08 * landed, turn: frame.rotation, about: focus)
        guard hasSubject else {
            return [.layer(.photo, transform: move(1.02 + (frame.scale - 1) + 0.04 * landed, turn: frame.rotation, about: focus),
                           alpha: 1, blend: .normal),
                    vignette(0.5 * landed), .fill(.white(0.7 * pow(kick, 5)), blend: .normal)]
        }
        // Copies that fly outward and fade as it lands.
        let echoes: [DrawOp] = kick > 0.05 ? [0.34, 0.2, 0.09].map { reach in
            .layer(.subject, transform: move(1.1 + reach * (1.25 - kick) + (frame.scale - 1), about: focus),
                   alpha: 0.42 * kick, blend: .screen)
        } : []
        return [
            .layer(.plate, transform: back, alpha: 1, blend: .normal),
            .layer(.softPlate, transform: back, alpha: landed, blend: .normal),
            // Deep violet, not gray, so a bright sky turns to night instead of fog.
            .fill(.rgb(96, 62, 150, landed), blend: .multiply),
            .fill(.rgb(10, 4, 24, 0.45 * landed), blend: .normal),
            vignette(0.6 * landed, clear: 0.3),
        ] + echoes + [
            .layer(.subject, transform: front, alpha: 1, blend: .normal),
            .fill(.white(0.65 * pow(kick, 6)), blend: .normal),
        ]
    }

    // MARK: Color

    /// The world drains to black and white; the subject keeps its color.
    func colorPop() -> [DrawOp] {
        let kick = t < 0.2 ? 0 : exp(-(t - 0.2) * config.clipDuration * 5)
        let camera = move(mix(1.0, 1.08, glide) + 0.025 * kick, about: focus)
        let drained = step(0.2, 0.32)
        guard hasSubject else {
            // Nothing to hold in color, so the whole photo comes back into it.
            return [.layer(.photo, transform: camera, alpha: 1, blend: .normal),
                    .layer(.mono, transform: camera, alpha: 1 - step(0.35, 0.75), blend: .normal), vignette(0.3)]
        }
        return [
            .layer(.photo, transform: camera, alpha: 1, blend: .normal),
            .layer(.mono, transform: camera, alpha: drained, blend: .normal),
            .fill(.black(0.22 * drained), blend: .normal),
            vignette(0.42 * drained, clear: 0.42),
            .layer(.subject, transform: camera, alpha: 1, blend: .normal),
        ]
    }

    // MARK: Cover

    /// A magazine cover: one big word that the subject stands in front of.
    func cover() -> [DrawOp] {
        let word = String((config.headline ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(SceneType.cover.headlineLimit)).uppercased()
        let p = glide
        let back = move(mix(1.03, 1.07, p), about: focus)
        let front = move(mix(1.03, 1.1, p), about: focus)
        guard !word.isEmpty else { return apart(back: back, front: front, blur: 0) + [vignette(0.3)] }

        let font = SceneFont.masthead
        // As wide as the frame allows, drawn taller than it's set, like a masthead.
        let stretch = 1.5
        let fitted = min(0.92 * w / max(font.unitWidth(word), 0.1), 0.19 * h / (font.capHeight * stretch))
        let tall = font.capHeight * fitted * stretch
        // The head covers the lower part of the letters, never most of them.
        let top = info.subject.map { Double(place($0).minY) } ?? h * 0.42
        let highest = h * 0.1 + tall / 2, lowest = h * 0.62
        var center = min(max(top + tall * 0.12, highest), lowest)
        var isBehind = true
        if covered(center, tall) > 0.42 {
            // The subject would hide too many letters here: the clearest place, or in front.
            let best = stride(from: highest, through: lowest, by: h * 0.02).min { covered($0, tall) < covered($1, tall) } ?? center
            isBehind = covered(best, tall) <= 0.42
            center = isBehind ? best : h * 0.62
        }
        let arrive = step(0.03, 0.24)
        let color: RGBA = info.isBrightAbove && isBehind ? .rgb(24, 22, 22, 1) : .rgb(255, 253, 248, 1)
        let settle = CGAffineTransform(translationX: w / 2, y: center + 0.05 * h * (1 - arrive) - 0.008 * h * p)
            .scaledBy(x: 1, y: stretch)
        let text = DrawOp.text(word, font: font, size: fitted, color: color, transform: settle, alpha: arrive)
        // A touch of shade behind the word keeps it readable on a busy sky.
        let shade = RGBA(info.isBrightAbove ? 1 : 0, info.isBrightAbove ? 1 : 0, info.isBrightAbove ? 1 : 0, 0.3 * arrive)
        let veil = DrawOp.linear(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: h * 0.55), stops: [
            GradientStop(0, shade), GradientStop(1, shade.alpha(0)),
        ], blend: .normal)
        return apart(back: back, front: front, blur: 0, between: isBehind ? [veil, text] : [])
            + (isBehind ? [] : [.fill(.black(0.22 * arrive), blend: .normal), text]) + [vignette(0.24), grain(0.05)]
    }

    /// The share of a line of type, `tall` points high about `center`, that the subject hides.
    func covered(_ center: Double, _ tall: Double) -> Double {
        guard !info.cover.isEmpty else { return 0 }
        let p = photoRect, n = Double(info.cover.count)
        let rows = [center - tall / 2, center + tall / 2].map { Int(min(max((($0 - p.minY) / p.height) * n, 0), n - 1)) }
        let band = info.cover[rows[0]...max(rows[0], rows[1])]
        return band.reduce(0, +) / Double(band.count)
    }

    // MARK: Prints

    /// A crop of the photo `share` of the frame wide around the focus, `ratio` wide to high.
    func crop(_ share: Double, ratio: Double, dx: Double = 0, dy: Double = 0) -> CGRect {
        let width = w * share, height = width / ratio
        let x = focus.x + dx * w - width / 2, y = focus.y + dy * h - height * 0.46
        return CGRect(x: min(max(x, 0), w - width), y: min(max(y, 0), h - height), width: width, height: height)
    }

    /// Four flashes in the booth, then the strips drop out of the slot.
    func photobooth() -> [DrawOp] {
        let shot = 0.62, count = 4
        // The four poses: how close, where, and how the head tilts.
        let poses: [(share: Double, dx: Double, dy: Double)] = [(0.96, 0, 0.02), (0.62, 0.05, 0), (0.78, -0.07, 0.03), (0.5, 0, -0.01)]
        let index = Int(seconds / shot)
        if index < count {
            let since = seconds - Double(index) * shot
            let pose = poses[index]
            let area = crop(pose.share, ratio: w / h, dx: pose.dx, dy: pose.dy)
            let zoom = 1 + 0.03 * since
            return [
                .panel(.mono, source: area, rect: CGRect(x: 0, y: 0, width: w, height: h), corner: 0,
                       transform: move(zoom, about: CGPoint(x: w / 2, y: h / 2)), alpha: 1),
                vignette(0.5, clear: 0.42), grain(0.12), burst(since, strength: 0.92, speed: 8),
            ]
        }
        let since = seconds - Double(count) * shot
        let left = max(config.clipDuration - Double(count) * shot, 0.1)
        let push = 1 + 0.05 * Easing.smoothstep(0, 1, since / left)
        var ops: [DrawOp] = [
            .layer(.softPhoto, transform: move(1.2, about: CGPoint(x: w / 2, y: h / 2)), alpha: 1, blend: .normal),
            .fill(.rgb(20, 14, 12, 0.62), blend: .normal), vignette(0.5, clear: 0.3),
        ]
        let photo = 0.385 * w, ratio = 1.18, gap = 0.022 * w, margin = 0.026 * w
        let cell = photo / ratio, foot = 0.1 * w
        let strip = CGSize(width: photo + margin * 2, height: cell * 4 + gap * 3 + margin + foot)
        for (layer, delay, x, turn) in [(PhotoLayer.photo, 0.16, 0.64, 5.0), (.mono, 0, 0.37, -4.0)] {
            // Falls in, swings a little, and rests.
            let s = max(0, since - delay)
            let land = 1 - exp(-s * 6.5) * cos(s * 9)
            let y = -0.75 * (1 - land)
            let origin = CGPoint(x: w * x - strip.width / 2, y: h * (x < 0.5 ? 0.49 : 0.52) - strip.height / 2)
            let camera = move(push, dy: y, turn: turn * (0.4 + 0.6 * land), about: CGPoint(x: w * x, y: h * 0.5))
            let paper = CGRect(origin: origin, size: strip)
            ops.append(.shape([paper], corner: 0.006 * w, color: .rgb(247, 244, 238, 1), shadow: 0.05 * w, transform: camera))
            for (i, pose) in poses.enumerated() {
                let rect = CGRect(x: origin.x + margin, y: origin.y + margin + Double(i) * (cell + gap), width: photo, height: cell)
                ops.append(.panel(layer, source: crop(pose.share, ratio: ratio, dx: pose.dx, dy: pose.dy), rect: rect, corner: 0.004 * w,
                                  transform: camera, alpha: 1))
            }
        }
        return ops + [grain(0.08)]
    }

    /// An instant print on a sunlit table, developing from nothing to full color.
    func instantPrint() -> [DrawOp] {
        // High enough that the caption stays clear of the free plan's watermark (0.72-0.75 H).
        let center = CGPoint(x: w / 2, y: h * 0.405)
        let picture = CGSize(width: 0.7 * w, height: 0.84 * w), side = 0.045 * w, foot = 0.17 * w
        let paper = CGRect(x: center.x - picture.width / 2 - side, y: center.y - (picture.height + side + foot) / 2,
                           width: picture.width + side * 2, height: picture.height + side + foot)
        let rect = CGRect(x: paper.minX + side, y: paper.minY + side, width: picture.width, height: picture.height)
        let land = 1 - pow(1 - min(t / 0.12, 1), 3)
        let camera = move(mix(1.1, 1, land) + 0.04 * glide, dy: -0.004 * glide, turn: mix(-7, -2.6, land) + 1.4 * glide, about: center)
        let source = crop(1, ratio: Double(picture.width / picture.height), dy: 0.03)

        var ops: [DrawOp] = [
            .linear(from: CGPoint(x: 0, y: 0), to: CGPoint(x: w, y: h), stops: [
                GradientStop(0, .rgb(226, 214, 198, 1)), GradientStop(1, .rgb(190, 172, 152, 1)),
            ], blend: .normal),
            .shape([paper], corner: 0.012 * w, color: .rgb(250, 248, 243, 1), shadow: mix(0.16, 0.06, land) * w, transform: camera),
            .shape([rect], corner: 0.004 * w, color: .rgb(44, 50, 47, 1), shadow: 0, transform: camera),
            // Shapes first, in gray; then the dyes come up.
            .panel(.mono, source: source, rect: rect, corner: 0.004 * w, transform: camera, alpha: 0.85 * step(0.04, 0.28)),
            .panel(.photo, source: source, rect: rect, corner: 0.004 * w, transform: camera, alpha: step(0.18, 0.62)),
            .shape([rect], corner: 0.004 * w, color: .rgb(206, 196, 158, 0.42 * step(0.06, 0.2) * (1 - step(0.3, 0.72))), shadow: 0, transform: camera),
        ]
        let words = String((config.headline ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(SceneType.instantPrint.headlineLimit))
        if !words.isEmpty {
            let font = SceneFont.handwriting
            let set = min(0.085 * w, 0.92 * picture.width / max(font.unitWidth(words), 0.1))
            ops.append(.text(words, font: font, size: set, color: .rgb(48, 46, 62, 1),
                             transform: CGAffineTransform(translationX: center.x, y: paper.maxY - foot * 0.5).concatenating(camera),
                             alpha: 0.9 * step(0.46, 0.6)))
        }
        // Window light lying across the table and the print, drifting.
        let slide = 0.05 * w * glide
        for (at, wide) in [(0.1, 0.2), (0.44, 0.2), (0.78, 0.2)] {
            let from = CGPoint(x: w * at * 1.3 + slide - 0.2 * w, y: h * at * 0.8), dx = w * wide * 1.3, dy = h * wide * 0.42
            let light = RGBA.rgb(255, 240, 212, 0.2)
            ops.append(.linear(from: from, to: CGPoint(x: from.x + dx, y: from.y + dy), stops: [
                GradientStop(0, light.alpha(0)), GradientStop(0.2, light), GradientStop(0.8, light), GradientStop(1, light.alpha(0)),
            ], blend: .softLight))
        }
        return ops + [vignette(0.22), grain(0.05)]
    }

    /// Home-movie film: the gate, its weave, red glow around lights, dust and a burned-out start.
    func superEight() -> [DrawOp] {
        // Film holds each picture for 1/18 s; the weave and flicker change with it.
        let picture = Int(seconds * 18)
        func n(_ salt: Int) -> Double { Noise.unit(picture, salt) - 0.5 }
        let camera = move(mix(1.05, 1.11, glide), dx: 0.004 * n(1), dy: 0.006 * n(2), turn: 0.25 * n(3), about: focus)
        var ops: [DrawOp] = [
            .layer(.film, transform: camera, alpha: 1, blend: .normal),
            .fill(.black(0.05 + 0.07 * (n(4) + 0.5)), blend: .normal),
        ]
        // Light getting in at the start of the roll, and once near the end.
        let start = exp(-seconds * 2.6), late = exp(-pow((t - 0.86) * 13, 2)) * 0.55
        for (amount, x) in [(start, 0.0), (late, 1.0)] where amount > 0.01 {
            let edge = CGPoint(x: w * x, y: h * 0.5), inside = CGPoint(x: w * (x < 0.5 ? 0.95 : 0.2), y: h * 0.42)
            ops.append(.linear(from: edge, to: inside, stops: [
                GradientStop(0, .rgb(255, 236, 190, amount)), GradientStop(0.35, .rgb(255, 128, 44, 0.75 * amount)),
                GradientStop(1, .rgb(210, 40, 20, 0)),
            ], blend: .screen))
        }
        // Specks and a hair, on some pictures only.
        for i in 0..<3 where Noise.unit(picture, 20 + i) > 0.62 {
            let at = CGPoint(x: Noise.unit(picture, 30 + i) * w, y: Noise.unit(picture, 40 + i) * h)
            let r = (0.002 + 0.004 * Noise.unit(picture, 50 + i)) * w
            ops.append(.shape([CGRect(x: at.x - r, y: at.y - r * 0.8, width: r * 2, height: r * 1.6)], corner: r * 0.8,
                              color: i == 0 ? .rgb(20, 14, 10, 0.75) : .rgb(255, 246, 226, 0.7), shadow: 0, transform: .identity))
        }
        let inset = 0.026 * w
        return ops + [
            grain(0.2, fps: 18), vignette(0.5, clear: 0.42),
            .gate(CGRect(x: inset + 0.003 * w * n(5), y: inset + 0.003 * w * n(6), width: w - inset * 2, height: h - inset * 2), corner: 0.075 * w),
        ]
    }

    /// Pulls back from one frame to the photographer's whole contact sheet, and circles it.
    func contactSheet() -> [DrawOp] {
        let cell = CGSize(width: 0.232 * w, height: 0.348 * w), pitch = 0.372 * w, strip = 0.314 * w, gutter = 0.33 * w
        let hero = CGPoint(x: w / 2, y: h * 0.47)
        // At the start the hero frame fills the screen. Zoom moves evenly to the eye when it's
        // eased as a power, not a sum.
        let fill = max(w / cell.width, 2 * max(hero.y, h - hero.y) / cell.height) * 1.03
        let p = Easing.inOut(min(max((t - 0.1) / 0.5, 0), 1))
        let camera = move(pow(fill, 1 - p) * (1 + 0.035 * t), turn: -2.4 * p, about: hero)
        let ratio = Double(cell.width / cell.height)

        var ops: [DrawOp] = [.fill(.rgb(12, 12, 13, 1), blend: .normal)]
        var holes: [CGRect] = [], labels: [DrawOp] = []
        for column in -1...1 {
            let x = hero.x + Double(column) * gutter
            let shift = column == 0 ? 0 : 0.11 * w * Double(column)
            ops.append(.shape([CGRect(x: x - strip / 2, y: -h, width: strip, height: h * 3)], corner: 0, color: .rgb(27, 25, 25, 1), shadow: 0, transform: camera))
            for row in -3...3 {
                let y = hero.y + Double(row) * pitch + shift
                let rect = CGRect(x: x - cell.width / 2, y: y - cell.height / 2, width: cell.width, height: cell.height)
                let isHero = column == 0 && row == 0
                let k = (row + 3) * 3 + column + 1
                func n(_ salt: Int) -> Double { Noise.unit(k, salt) }
                let source = isHero ? crop(1, ratio: ratio) : crop(0.55 + 0.42 * n(1), ratio: ratio, dx: 0.16 * (n(2) - 0.5), dy: 0.1 * (n(3) - 0.5))
                ops.append(.panel(isHero ? .photo : .mono, source: source, rect: rect, corner: 0.004 * w, transform: camera, alpha: 1))
                if !isHero {
                    // Every exposure a little different.
                    let off = n(4) - 0.5
                    ops.append(.shape([rect], corner: 0.004 * w, color: off > 0 ? .white(off * 0.3) : .black(-off * 0.8), shadow: 0, transform: camera))
                }
                let number = 12 + column * 7 + row
                labels.append(.text("\(number)", font: .label, size: 0.017 * w, color: .rgb(236, 168, 74, 1),
                                    transform: CGAffineTransform(translationX: x - strip / 2 + 0.012 * w, y: y - cell.height * 0.36)
                                        .rotated(by: .pi / 2).concatenating(camera), alpha: 0.85))
                for hole in 0..<8 {
                    let at = y - pitch / 2 + (Double(hole) + 0.5) * pitch / 8
                    for edge in [x - strip / 2 + 0.0225 * w, x + strip / 2 - 0.0225 * w] where !(edge < x && abs(at - (y - cell.height * 0.36)) < 0.02 * w) {
                        holes.append(CGRect(x: edge - 0.0085 * w, y: at - 0.0115 * w, width: 0.017 * w, height: 0.023 * w))
                    }
                }
            }
        }
        ops.append(.shape(holes, corner: 0.005 * w, color: .rgb(226, 222, 214, 1), shadow: 0, transform: camera))
        ops += labels
        // The red grease pencil: one quick, uneven loop that overlaps itself.
        let drawn = Easing.outCubic(min(max((t - 0.62) / 0.14, 0), 1))
        if drawn > 0 {
            let points = (0...Int(72 * drawn)).map { i in
                let a = -2.2 + Double(i) / 72 * 2 * .pi * 1.12
                let wobble = 1 + 0.03 * sin(a * 2 + 0.6) + 0.05 * Double(i) / 72
                return CGPoint(x: hero.x + cos(a) * cell.width * 0.66 * wobble, y: hero.y + sin(a) * cell.height * 0.6 * wobble)
            }
            ops.append(.stroke(points, width: 0.0135 * w, color: .rgb(226, 40, 34, 0.92), transform: camera))
        }
        return ops + [vignette(0.35 * p), grain(0.1)]
    }

    // MARK: Flash

    /// A party camera in the dark: two flashes, a bright subject, a hard shadow, night behind.
    func flash() -> [DrawOp] {
        let first = 0.75, second = first + 2.0
        let lit = seconds >= first ? 1.0 : 0.0
        let close = seconds >= second
        let since = seconds - (close ? second : first)
        let hand = 0.004
        let sway = CGPoint(x: hand * sin(seconds * 2.3) + hand * 0.5 * sin(seconds * 5.1), y: hand * sin(seconds * 1.9 + 1))
        let base = (close ? 1.26 : 1.05) + 0.02 * max(since, 0)
        let camera = move(base, dx: sway.x, dy: sway.y, turn: close ? -3 : 0, about: focus)
        guard hasSubject else {
            return [.layer(.photo, transform: camera, alpha: 1, blend: .normal),
                    .fill(.rgb(8, 10, 24, lit > 0 ? 0 : 0.66), blend: .normal), vignette(0.75, clear: 0.28), grain(0.13),
                    burst(seconds - first), burst(seconds - second)]
        }
        let shadow = camera.concatenating(CGAffineTransform(translationX: 0.022 * w, y: 0.012 * h))
        return [
            .layer(.plate, transform: camera, alpha: 1, blend: .normal),
            .fill(.rgb(8, 10, 26, lit > 0 ? 0.56 : 0.7), blend: .normal),
            .layer(.subjectShadow, transform: shadow, alpha: 0.62 * lit, blend: .normal),
            .layer(.subject, transform: camera, alpha: 1, blend: .normal),
            .layer(.litSubject, transform: camera, alpha: lit, blend: .normal),
            .fill(.rgb(6, 8, 22, 0.62 * (1 - lit)), blend: .normal),
            vignette(0.6, clear: 0.4), grain(0.13),
            burst(seconds - first), burst(seconds - second),
        ]
    }
}
