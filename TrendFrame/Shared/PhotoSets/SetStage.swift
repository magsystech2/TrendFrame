import CoreGraphics
import CoreImage
import Foundation

/// Draws a design's shots: the layouts, the background, what falls in front, and the move from one shot to the next.
struct SetStage: @unchecked Sendable {
    struct Shot { var dressing: Dressing; var placed: SetPlacing; var index: Int; var length: Double; var layers: SetLayers? = nil }

    let size: CGSize
    private let paper: CIImage?
    private let far: CIImage?
    private let near: CIImage?
    private let fall: Double
    /// One long flight through all the photos.
    private let flies: Bool

    init(_ set: PhotoSet, size: CGSize) {
        self.size = size
        flies = set == .moments
        if case .colors(let top, let bottom) = set.paper { paper = Self.gradient(top, bottom, size) } else { paper = nil }
        switch set.decor {
        case .none: (far, near, fall) = (nil, nil, 0)
        case .confetti: (far, near, fall) = (Self.sprites(size, 46, seed: 3, Self.confetti(0.011)), Self.sprites(size, 14, seed: 8, Self.confetti(0.017)), 0.14)
        case .snow: (far, near, fall) = (Self.sprites(size, 70, seed: 5, Self.dot(0.002...0.005, 0.7)), Self.sprites(size, 22, seed: 9, Self.dot(0.004...0.009, 0.85)), 0.09)
        case .glow: (far, near, fall) = (nil, Self.sprites(size, 12, seed: 4, Self.dot(0.03...0.08, 0.1)), -0.03)
        }
    }

    /// How long a shot takes to come in.
    static func entry(_ dressing: Dressing, length: Double) -> Double {
        switch dressing.entrance { case .cut: 0; case .flash: min(0.25, length * 0.6); case .through: min(0.55, length * 0.5); default: min(0.45, length * 0.5) }
    }
    /// Whether the shot before is still seen while this one comes in.
    static func showsBefore(_ entrance: Dressing.Entrance) -> Bool { entrance != .cut && entrance != .flash }

    func draw(_ shot: Shot, _ frame: CIImage, at: Double, now: Double, before: (shot: Shot, frame: CIImage)?) -> CIImage {
        if flies { return flown(shot, frame, at: at, now: now, before: before) }
        var (back, front) = parts(shot, frame, at: at)
        let entry = Self.entry(shot.dressing, length: shot.length), share = entry > 0 ? min(1, max(0, at / entry)) : 1
        if share < 1, let before, Self.showsBefore(shot.dressing.entrance) {
            let ease = 1 - pow(1 - share, 3)
            let old = parts(before.shot, before.frame, at: before.shot.length)
            if paper != nil, let new = front, let gone = old.front {
                // The background stays, and only the prints trade places.
                front = move(shot.dressing.entrance, ease, gone, new, loose: true)
            } else {
                back = move(shot.dressing.entrance, ease, flat(old.back, old.front), flat(back, front), loose: false).cropped(to: whole)
                front = nil
            }
        }
        var out = back
        if let far { out = falling(far, now, 1).composited(over: out) }
        if let front { out = front.composited(over: out) }
        if let near { out = falling(near, now, 1.7).composited(over: out) }
        if share < 1, shot.dressing.entrance == .flash { out = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.85 * (1 - share) * (1 - share))).cropped(to: whole).composited(over: out) }
        return out.cropped(to: whole)
    }

    // MARK: Flying through

    /// The next photo is already there while the one before goes by: first its background, then whoever stands in front, large and out of focus.
    private func flown(_ shot: Shot, _ frame: CIImage, at: Double, now: Double, before: (shot: Shot, frame: CIImage)?) -> CIImage {
        let new = passed(shot, frame, share: at / max(0.1, shot.length))
        var out = flat(new.back, new.front)
        let entry = Self.entry(shot.dressing, length: shot.length), t = min(1, max(0, at / max(0.01, entry)))
        if t < 1, let before, shot.dressing.entrance == .through {
            // It never stops, or the jump would start with a jolt.
            let old = passed(before.shot, before.frame, share: 1 + at / max(0.1, before.shot.length))
            func smooth(_ from: Double, _ to: Double) -> Double { let x = min(1, max(0, (t - from) / (to - from))); return x * x * (3 - 2 * x) }
            func gone(_ image: CIImage, _ scale: Double, _ alpha: Double, blur: Double) -> CIImage {
                guard alpha > 0.004 else { return .empty() }
                let soft = blur > 0.0005 ? image.clampedToExtent().applyingGaussianBlur(sigma: blur * size.width).cropped(to: whole) : image, x = old.toward.x * size.width, y = (1 - old.toward.y) * size.height
                return clear(soft.transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: x * (1 - scale), ty: y * (1 - scale))).cropped(to: whole), alpha)
            }
            // With nobody in front all of it goes by, or the jump would only be a fade.
            let back = old.front == nil ? gone(old.back, 1 + 0.35 * t + 1.6 * t * t, 1 - smooth(0.15, 0.9), blur: 0.02 * t) : gone(old.back, 1 + 0.15 * t + 0.75 * t * t, 1 - smooth(0, 0.62), blur: 0.012 * t)
            out = back.composited(over: out)
            if let front = old.front { out = gone(front, 1 + 0.2 * t + 2 * t * t, 1 - smooth(0.35, 1), blur: 0.03 * t * t).composited(over: out) }
        }
        // One look over all of them, so nothing changes from photo to photo.
        let edge = CIFilter(name: "CIRadialGradient", parameters: [kCIInputCenterKey: CIVector(x: size.width / 2, y: size.height / 2), "inputRadius0": size.height * 0.26, "inputRadius1": size.height * 0.62,
                                                                   "inputColor0": CIColor(red: 0, green: 0, blue: 0, alpha: 0), "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: 0.24)])?.outputImage
        return FilmFinish.grain(edge?.cropped(to: whole).composited(over: out) ?? out, strength: 0.2, at: now, size: size).cropped(to: whole)
    }

    /// A photo's two parts as the camera sees them, and the point it flies to.
    private func passed(_ shot: Shot, _ frame: CIImage, share: Double) -> (back: CIImage, front: CIImage?, toward: CGPoint) {
        let turn = shot.index % 2 == 0 ? 1.0 : -1, t = min(1.4, max(0, share)), low = shot.dressing.wordsOnTop
        if let layers = shot.layers, let seen = layers.pass(t, turn: turn) {
            // The shade is behind the words but over everyone.
            guard low else { return (seen.back, seen.front, layers.toward) }
            return (shaded(seen.back), seen.front.map { shaded($0).applyingFilter("CIBlendWithAlphaMask", parameters: [kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: $0]) }, layers.toward)
        }
        // A video can't be pulled apart, so all of it moves.
        let picture = shot.placed.place(frame).cropped(to: whole), scale = 1.1 + 0.08 * t, side = turn * 0.08 * (t - 0.5) * size.width
        let moved = about(picture, scale: scale).transformed(by: CGAffineTransform(translationX: side, y: 0)).cropped(to: whole)
        return (low ? shaded(moved) : moved, nil, CGPoint(x: 0.5, y: 0.5))
    }

    // MARK: Prints and full pictures

    private var whole: CGRect { CGRect(origin: .zero, size: size) }
    private func flat(_ back: CIImage, _ front: CIImage?) -> CIImage { (front.map { $0.composited(over: back) } ?? back).cropped(to: whole) }

    private func parts(_ shot: Shot, _ frame: CIImage, at: Double) -> (back: CIImage, front: CIImage?) {
        let share = min(1, max(0, at / max(0.1, shot.length)))
        func gray(_ image: CIImage, _ color: Double) -> CIImage { color >= 1 ? image : image.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: max(0, color)]) }
        switch shot.dressing.layout {
        case .blur: return (dark(blurred(shot.placed.place(frame).cropped(to: whole)), shot.dressing.dim), nil)
        case .inset:
            let back = dark(gray(shot.placed.place(frame).cropped(to: whole), 0), 0.25)
            return (back, put(print(shot.placed.upright(frame)), at: CGPoint(x: size.width / 2, y: size.height / 2), turn: 0, scale: (roomy ? 0.86 : 0.72) + 0.08 * share))
        case .full, .develop, .card, .stack: break
        }
        let low = shot.dressing.wordsOnTop
        guard shot.dressing.layout == .card || shot.dressing.layout == .stack else {
            // Every picture drifts a little, in and out by turns, so photos don't look frozen.
            var placed = shot.placed
            placed.zoom *= shot.index % 2 == 0 ? 1 + 0.09 * share : 1.09 - 0.09 * share
            // Black and white first, then the color comes.
            let color = shot.dressing.layout == .develop ? (share - 0.35) / 0.3 : 1
            let picture = dark(gray(placed.place(frame).cropped(to: whole), color), shot.dressing.dim)
            return (low ? shaded(picture) : picture, nil)
        }
        let print = print(shot.placed.upright(frame), low: low), tilt = shot.dressing.tilt + (shot.index % 2 == 0 ? 1.5 : -1.5) * share
        let stacked = shot.dressing.layout == .stack
        let middle = CGPoint(x: size.width / 2, y: size.height * (roomy ? (stacked ? 0.43 : 0.5) : low ? 0.447 : 0.485)), grow = 1 + 0.04 * share
        var front = put(print, at: middle, turn: tilt, scale: grow)
        if stacked {
            let left = put(print, at: CGPoint(x: middle.x - size.width * 0.15, y: middle.y + size.height * (roomy || low ? 0.05 : 0.1)), turn: tilt + 13 - 3 * share, scale: 0.8)
            let right = put(print, at: CGPoint(x: middle.x + size.width * 0.16, y: middle.y - size.height * (roomy ? 0.04 : 0.09)), turn: tilt - 11 + 3 * share, scale: 0.8)
            front = put(print, at: middle, turn: tilt, scale: grow * 0.86).composited(over: right).composited(over: left)
        }
        let back = paper ?? blurred(shot.placed.place(frame).cropped(to: whole))
        // Words over it need the whole picture darker.
        return shot.dressing.dim > 0 ? (dark(flat(back, front), shot.dressing.dim), nil) : (back, front)
    }

    /// A wide picture without a border of its own has room for larger prints.
    private var roomy: Bool { size.width > size.height && paper == nil }

    /// The picture with a white edge and a soft shadow, around its own middle.
    private func print(_ picture: CIImage, low: Bool = false) -> CIImage {
        let scale = min(size.width * 0.76 / picture.extent.width, size.height * (roomy ? 0.76 : low ? 0.47 : 0.54) / picture.extent.height), edge = roomy ? size.height * 0.02 : size.width * 0.024
        let small = picture.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let centered = small.transformed(by: CGAffineTransform(translationX: -small.extent.midX, y: -small.extent.midY))
        let sheet = centered.extent.insetBy(dx: -edge, dy: -edge)
        let shadow = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.45)).cropped(to: sheet.offsetBy(dx: 0, dy: -edge * 0.5)).applyingGaussianBlur(sigma: edge * 0.7)
        return centered.composited(over: CIImage(color: CIColor(red: 0.99, green: 0.985, blue: 0.97)).cropped(to: sheet)).composited(over: shadow)
    }

    private func put(_ image: CIImage, at: CGPoint, turn: Double, scale: Double) -> CIImage {
        image.transformed(by: CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(rotationAngle: turn * .pi / 180)).concatenating(CGAffineTransform(translationX: at.x, y: at.y)), highQualityDownsample: false)
    }

    /// Around the middle of the frame.
    private func about(_ image: CIImage, scale: Double, turn: Double = 0) -> CIImage {
        put(image.transformed(by: CGAffineTransform(translationX: -size.width / 2, y: -size.height / 2)), at: CGPoint(x: size.width / 2, y: size.height / 2), turn: turn, scale: scale)
    }

    private func move(_ entrance: Dressing.Entrance, _ ease: Double, _ old: CIImage, _ new: CIImage, loose: Bool) -> CIImage {
        func shift(_ image: CIImage, _ x: Double, _ y: Double) -> CIImage { image.transformed(by: CGAffineTransform(translationX: x * size.width, y: y * size.height)) }
        let leaving = loose ? clear(old, 1 - ease) : old
        switch entrance {
        case .cut, .flash: return new
        case .fade: return clear(new, ease).composited(over: leaving)
        case .slide: return shift(new, (1 - ease) * 1.2, 0).composited(over: shift(old, -ease * 1.2, 0)).composited(over: loose ? CIImage.empty() : old)
        case .rise: return shift(new, 0, -(1 - ease)).composited(over: leaving)
        case .zoom, .through: return clear(about(new, scale: 1 + 0.4 * (1 - ease)), ease).composited(over: loose ? leaving : about(old, scale: 1 + 0.3 * ease))
        case .strips:
            guard !loose else { return clear(new, ease).composited(over: leaving) }
            var out = old
            let count = 7, tall = size.height / Double(count)
            for index in 0..<count {
                // From left and right by turns, one a little after the other.
                let on = min(1, max(0, ease * 1.6 - 0.6 * Double(index) / Double(count - 1)))
                guard on > 0 else { continue }
                let strip = new.cropped(to: CGRect(x: 0, y: (Double(index) * tall).rounded(), width: size.width, height: tall.rounded(.up)))
                out = shift(strip, (index % 2 == 0 ? -1 : 1) * (1 - on), 0).composited(over: out)
            }
            return out
        case .sweep:
            guard !loose else { return clear(new, ease).composited(over: leaving) }
            let edge = ease * size.width * 1.1, wide = size.width * 0.05
            let light = CIImage(color: CIColor(red: 1, green: 0.96, blue: 0.88, alpha: 0.95)).cropped(to: CGRect(x: edge - wide, y: -wide * 4, width: wide, height: size.height + wide * 8)).applyingGaussianBlur(sigma: wide * 0.6)
            return light.composited(over: new.cropped(to: CGRect(x: 0, y: 0, width: max(1, edge - wide / 2), height: size.height)).composited(over: old))
        case .spin: return clear(about(new, scale: 0.6 + 0.4 * ease, turn: -40 * (1 - ease)), min(1, ease * 2)).composited(over: leaving)
        }
    }

    private func clear(_ image: CIImage, _ alpha: Double) -> CIImage {
        alpha >= 1 ? image : image.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: max(0, alpha))])
    }
    private func dark(_ image: CIImage, _ dim: Double) -> CIImage {
        dim <= 0 ? image : CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: dim)).cropped(to: whole).composited(over: image)
    }
    /// White words at the top would be lost on a bright sky.
    private func shaded(_ image: CIImage) -> CIImage {
        let shade = CIFilter(name: "CISmoothLinearGradient", parameters: ["inputPoint0": CIVector(x: 0, y: size.height), "inputPoint1": CIVector(x: 0, y: size.height * 0.58),
                                                                          "inputColor0": CIColor(red: 0, green: 0, blue: 0, alpha: 0.62), "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: 0)])?.outputImage
        return shade?.cropped(to: whole).composited(over: image) ?? image
    }
    /// Made small first: a blur hides that, and it is many times quicker.
    private func blurred(_ image: CIImage) -> CIImage {
        let shrunk = image.transformed(by: CGAffineTransform(scaleX: 0.125, y: 0.125))
        // Whole pixels only, or a half-clear edge spreads into a dark band.
        let small = shrunk.cropped(to: shrunk.extent.insetBy(dx: 2, dy: 2).integral)
        let soft = small.clampedToExtent().applyingGaussianBlur(sigma: size.width * 0.005).cropped(to: small.extent)
        return dark(soft.clampedToExtent().transformed(by: CGAffineTransform(scaleX: 8, y: 8)).cropped(to: whole), 0.3)
    }

    /// Two copies, one above the other, so it never runs out.
    private func falling(_ sprites: CIImage, _ now: Double, _ speed: Double) -> CIImage {
        var down = (now * fall * speed).truncatingRemainder(dividingBy: 1)
        if down < 0 { down += 1 }
        let sway = sin(now * 0.9 * speed) * size.width * 0.012
        func copy(_ y: Double) -> CIImage { sprites.transformed(by: CGAffineTransform(translationX: sway, y: y * size.height)) }
        return copy(-down).composited(over: copy(1 - down))
    }

    // MARK: Drawing

    private static func canvas(_ size: CGSize, _ draw: (CGContext) -> Void) -> CIImage? {
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        draw(context)
        return context.makeImage().map { CIImage(cgImage: $0) }
    }

    private static func gradient(_ top: (Double, Double, Double), _ bottom: (Double, Double, Double), _ size: CGSize) -> CIImage? {
        canvas(size) { context in
            func color(_ c: (Double, Double, Double)) -> CGColor { CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1) }
            guard let fade = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color(top), color(bottom)] as CFArray, locations: [0, 1]) else { return }
            context.drawLinearGradient(fade, start: CGPoint(x: 0, y: size.height), end: .zero, options: [])
        }
    }

    /// The same places every time, so preview and export match.
    private static func sprites(_ size: CGSize, _ count: Int, seed: UInt64, _ draw: (CGContext, CGPoint, Double, () -> Double) -> Void) -> CIImage? {
        var state = seed
        func random() -> Double { state = state &* 6364136223846793005 &+ 1442695040888963407; return Double(state >> 33) / Double(1 << 31) }
        for _ in 0..<8 { _ = random() }
        // Wider than the frame, so swaying sideways never shows where the drawing ends.
        let margin = (size.width * 0.02).rounded(.up)
        return canvas(CGSize(width: size.width + margin * 2, height: size.height)) { context in
            context.translateBy(x: margin, y: 0)
            for index in 0..<count {
                // One in each band, so they spread out.
                let point = CGPoint(x: random() * size.width, y: size.height * (0.03 + 0.94 * (Double(index) + random()) / Double(count)))
                // Whatever crosses the seam comes back in on the other side.
                let before = state
                for shift in [-1.0, 0, 1] {
                    state = before
                    draw(context, CGPoint(x: point.x, y: point.y + shift * size.height), min(size.width, size.height), random)
                }
            }
        }?.transformed(by: CGAffineTransform(translationX: -margin, y: 0))
    }
    private static func dot(_ radius: ClosedRange<Double>, _ alpha: Double) -> (CGContext, CGPoint, Double, () -> Double) -> Void {
        { context, at, width, random in
            let r = (radius.lowerBound + random() * (radius.upperBound - radius.lowerBound)) * width
            guard let fade = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [CGColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha), CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0)] as CFArray, locations: [0.45, 1]) else { return }
            context.drawRadialGradient(fade, startCenter: at, startRadius: 0, endCenter: at, endRadius: r * 1.5, options: [])
        }
    }
    private static func confetti(_ share: Double) -> (CGContext, CGPoint, Double, () -> Double) -> Void {
        { context, at, width, random in
            let colors = [(1.0, 0.84, 0.2), (0.35, 0.68, 1), (0.35, 0.9, 0.55), (1, 1, 1), (0.93, 0.27, 0.45), (0.6, 0.4, 0.95)]
            let color = colors[min(colors.count - 1, Int(random() * Double(colors.count)))], side = share * width
            context.saveGState()
            context.translateBy(x: at.x, y: at.y)
            context.rotate(by: random() * .pi)
            context.setFillColor(CGColor(srgbRed: color.0, green: color.1, blue: color.2, alpha: 1))
            let shape = CGRect(x: -side, y: -side * 0.5, width: side * 2, height: side * (0.5 + random() * 0.6))
            if random() < 0.35 { context.fillEllipse(in: CGRect(x: -side * 0.6, y: -side * 0.6, width: side * 1.2, height: side * 1.2)) } else { context.fill(shape) }
            context.restoreGState()
        }
    }
}

/// Fills the frame with a photo, around its faces.
struct SetPlacing: Sendable {
    var size: CGSize
    var zoom = 1.0
    /// From the top left, as a share of the photo.
    var focus = CGPoint(x: 0.5, y: 0.5)

    func upright(_ image: CIImage) -> CIImage { image }

    /// The part of a photo this large that fills the frame, in shares of it, from the top left.
    func part(of photo: CGSize) -> CGRect {
        let base = max(size.width / photo.width, size.height / photo.height), wide = min(1, size.width / (photo.width * base)), tall = min(1, size.height / (photo.height * base))
        return CGRect(x: min(1 - wide, max(0, focus.x - wide / 2)), y: min(1 - tall, max(0, focus.y - tall / 2)), width: wide, height: tall)
    }

    func place(_ image: CIImage) -> CIImage {
        let width = image.extent.width, height = image.extent.height
        let base = max(size.width / width, size.height / height)
        func offset(_ length: Double, _ room: Double, _ point: Double) -> Double {
            func held(_ at: Double, _ scale: Double) -> Double {
                let long = length * scale
                return long <= room ? (room - long) / 2 : min(0, max(room - long, at))
            }
            let still = held(room / 2 - point * length * base, base)
            return held(still + point * length * base - point * length * base * zoom, base * zoom)
        }
        let x = offset(width, size.width, focus.x), y = offset(height, size.height, 1 - focus.y)
        return image.transformed(by: CGAffineTransform(scaleX: base * zoom, y: base * zoom).concatenating(CGAffineTransform(translationX: x, y: y)))
            .composited(over: CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size)))
    }
}
