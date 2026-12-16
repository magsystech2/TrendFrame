import CoreGraphics
import Foundation

// MARK: - Drawing steps

/// An sRGB color with straight alpha.
struct RGBA: Equatable {
    var r: Double, g: Double, b: Double, a: Double

    init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) {
        self.r = r
        self.g = g
        self.b = b
        self.a = min(max(a, 0), 1)
    }

    /// From 0–255 channels.
    static func rgb(_ r: Double, _ g: Double, _ b: Double, _ alpha: Double) -> RGBA {
        RGBA(r / 255, g / 255, b / 255, alpha)
    }

    static func white(_ alpha: Double) -> RGBA { RGBA(1, 1, 1, alpha) }
    static func black(_ alpha: Double) -> RGBA { RGBA(0, 0, 0, alpha) }

    /// The same color at another opacity. Gradients fade to this rather than to "clear", so
    /// no renderer can drag a dark fringe in from black.
    func alpha(_ value: Double) -> RGBA { RGBA(r, g, b, value) }

    var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
}

struct GradientStop: Equatable {
    var location: Double
    var color: RGBA

    init(_ location: Double, _ color: RGBA) {
        self.location = location
        self.color = color
    }
}

/// Blend modes that CoreGraphics and SwiftUI's `GraphicsContext` define the same way.
enum FrameBlend {
    case normal, screen, plusLighter, multiply, softLight, overlay, saturation
}

/// One drawing step, in frame coordinates (points, origin top left, y down).
///
/// `FrameComposer` emits them; `CGFrameRenderer` (the export) and `CanvasFrameRenderer`
/// (the live preview) each draw them with the same geometry, colors and blend modes.
enum DrawOp {
    /// The photo, aspect-filled into the frame, under `transform`, with the template's
    /// `FrameComposer.photoGrade` applied.
    case photo(transform: CGAffineTransform, alpha: Double, blend: FrameBlend)
    /// One color over the whole frame.
    case fill(RGBA, blend: FrameBlend)
    /// A radial gradient from `center` out to `radius`, keeping its last color beyond.
    case radial(center: CGPoint, radius: Double, stops: [GradientStop], blend: FrameBlend)
    /// A linear gradient over the whole frame, keeping its end colors past either end.
    case linear(from: CGPoint, to: CGPoint, stops: [GradientStop], blend: FrameBlend)
    /// A round-capped stroke from `from` to `to`, shaded along its length.
    case streak(from: CGPoint, to: CGPoint, width: Double, stops: [GradientStop], blend: FrameBlend)
    /// Film grain: `GrainTile` repeated over the frame at `tileSize` points, shifted by `offset`.
    case grain(offset: CGPoint, tileSize: Double, alpha: Double, blend: FrameBlend)

    /// Steps that would draw nothing are dropped before rendering.
    var isVisible: Bool {
        switch self {
        case .photo(_, let alpha, _), .grain(_, _, let alpha, _):
            alpha > 0.002
        case .fill(let color, _):
            color.a > 0.002
        case .radial(_, _, let stops, _), .linear(_, _, let stops, _), .streak(_, _, _, let stops, _):
            stops.contains { $0.color.a > 0.002 }
        }
    }
}

/// A look applied to the photo itself, before any motion. Grades don't change over the clip,
/// so the export bakes them into the photo once and the preview applies them as it draws.
enum GradeStep: Equatable {
    /// The photo drawn over itself (clarity: more local contrast).
    case selfBlend(alpha: Double, blend: FrameBlend)
    /// One color over the whole photo.
    case fill(RGBA, blend: FrameBlend)
}

// MARK: - Composer

/// Builds each frame of a template: the photo under its camera move, then the template's
/// effects in a fixed order (photo passes, color, exposure, light, particles, shade, grain,
/// fades and flashes).
///
/// Pure and deterministic: the same config, time and size always give the same steps, which
/// is what keeps the preview and the exported video identical.
enum FrameComposer {
    /// The steps for normalized time `t` (0...1) in a frame of `size` points.
    static func ops(for config: ModelConfig, at t: Double, size: CGSize) -> [DrawOp] {
        guard size.width > 0, size.height > 0 else { return [] }
        let t = min(max(t, 0), 1)
        let aspect = Double(size.width / size.height)
        let frame = MotionEngine.frame(for: config, at: t, aspect: aspect)
        let fx = EffectContext(config: config, t: t, size: size, frame: frame)
        let on = Set(config.effects)
        let photo = photoTransform(frame, size: size)
        // Black first, so a photo with transparency looks the same in the preview and the export.
        var ops: [DrawOp] = [.fill(.black(1), blend: .normal), .photo(transform: photo, alpha: 1, blend: .normal)]

        // Echoes of where the camera just was. Fixed color looks are in `photoGrade`.
        if on.contains(.motionBlur) { ops += motionBlur(fx, aspect: aspect) }

        // Color that changes over the clip: starts muted and comes into full color.
        if on.contains(.colorLift) {
            ops.append(.fill(RGBA(0.5, 0.5, 0.5, 0.8 * min(fx.k, 1) * (1 - fx.progress)), blend: .saturation))
        }

        // Exposure.
        if on.contains(.gradualLight) { ops += gradualLight(fx) }
        if on.contains(.brightnessLift) { ops += brightnessLift(fx) }

        // Light.
        if on.contains(.lensGlow) { ops += lensGlow(fx) }
        if on.contains(.warmFlare) { ops += warmFlare(fx) }
        if on.contains(.lightBloom) { ops.append(lightBloom(fx)) }
        if on.contains(.centerLight) { ops.append(centerLight(fx)) }
        if on.contains(.lightLeak) { ops += lightLeak(fx) }
        if on.contains(.shine) { ops += shine(fx) }

        // Particles.
        if on.contains(.floatingParticles) { ops += particles(fx, style: .floating) }
        if on.contains(.particleDrift) { ops += particles(fx, style: .drift) }
        if on.contains(.parallax) || on.contains(.depthParallax) { ops += particles(fx, style: .bokeh) }
        if on.contains(.starOverlay) { ops += fallingStars(fx) }
        if on.contains(.rippleRings) || on.contains(.particleRings) {
            ops += ripples(fx, rings: on.contains(.rippleRings), dots: on.contains(.particleRings))
        }

        // Shade.
        if on.contains(.softVignette) {
            ops.append(vignette(fx, clearUntil: 0.55, alpha: 0.36 * fx.k * (1 + 0.6 * frame.pulse)))
        }
        if on.contains(.edgeDarken) {
            ops.append(vignette(fx, clearUntil: 0.38, alpha: 0.62 * fx.k * Easing.smoothstep(0, 0.8, t)))
        }

        // Grain.
        if on.contains(.subtleGrain) { ops.append(grain(fx, alpha: 0.1 * fx.k)) }
        if on.contains(.filmGrain) { ops.append(grain(fx, alpha: 0.18 * fx.k)) }

        // Fades and flashes.
        if on.contains(.softFade) {
            let edges = (1 - Easing.smoothstep(0, 0.14, t)) + Easing.smoothstep(0.86, 1, t)
            ops.append(.fill(.black(0.5 * fx.k * edges), blend: .normal))
        }
        if on.contains(.flash) {
            ops.append(.fill(.white(min(0.9, 0.55 * fx.k * frame.pulse)), blend: .normal))
        }
        if on.contains(.dropFlash) {
            let flash = max(0.8 * fx.k * pow(frame.drop, 4), 0.08 * frame.pulse * (1 - frame.drop))
            ops.append(.fill(.white(min(0.9, flash)), blend: .normal))
        }

        return ops.filter(\.isVisible)
    }

    /// The template's fixed color looks, applied to the photo itself before any motion.
    static func photoGrade(for config: ModelConfig) -> [GradeStep] {
        let on = Set(config.effects)
        let k = config.intensity.strength
        var steps: [GradeStep] = []
        if on.contains(.clarity) {
            // Soft light of the photo over itself: more local contrast, so it reads sharper.
            steps.append(.selfBlend(alpha: min(1, 0.4 * k), blend: .softLight))
        }
        if on.contains(.colorLift) {
            // The warmth it ends on. Early frames are muted on top of this (see `ops`).
            steps.append(.fill(.rgb(255, 176, 120, 0.22 * k), blend: .softLight))
        }
        if on.contains(.fadedFilm) {
            // Lifted warm blacks and softer color, like a print that's lived in an album.
            steps += [
                .fill(.rgb(46, 32, 26, 0.9 * k), blend: .screen),
                .fill(RGBA(0.5, 0.5, 0.5, 0.28 * k), blend: .saturation),
                .fill(.rgb(255, 178, 112, 0.30 * k), blend: .softLight),
            ]
        }
        if on.contains(.warmGrade) { steps.append(.fill(.rgb(255, 146, 62, 0.42 * k), blend: .softLight)) }
        if on.contains(.coolGrade) {
            // Moonlight: blue midtones, shadows lifted toward navy.
            steps += [.fill(.rgb(70, 112, 214, 0.5 * k), blend: .softLight), .fill(.rgb(16, 26, 58, 0.8 * k), blend: .screen)]
        }
        if on.contains(.lensGlow) {
            // The haze of a bright sun just out of frame.
            steps.append(.fill(.rgb(255, 190, 120, 0.07 * k), blend: .screen))
        }
        return steps
    }

    /// The photo's rect when aspect-filled into a frame of `size`: the automatic 9:16 crop.
    static func photoRect(photoSize: CGSize, in size: CGSize) -> CGRect {
        guard photoSize.width > 0, photoSize.height > 0 else { return CGRect(origin: .zero, size: size) }
        let fill = max(size.width / photoSize.width, size.height / photoSize.height)
        let width = photoSize.width * fill, height = photoSize.height * fill
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    /// Scale, then rotate, then offset, about the frame's center (y down, clockwise).
    static func photoTransform(_ frame: MotionFrame, size: CGSize) -> CGAffineTransform {
        let cx = size.width / 2, cy = size.height / 2
        return CGAffineTransform(translationX: cx + frame.offset.x * size.width, y: cy + frame.offset.y * size.height)
            .rotated(by: CGFloat(frame.rotation * .pi / 180))
            .scaledBy(x: CGFloat(frame.scale), y: CGFloat(frame.scale))
            .translatedBy(x: -cx, y: -cy)
    }
}

// MARK: - Effects

/// What every effect needs to know about the current frame.
private struct EffectContext {
    let config: ModelConfig
    let t: Double
    let size: CGSize
    let frame: MotionFrame

    var w: Double { Double(size.width) }
    var h: Double { Double(size.height) }
    /// Effect strength from the template's intensity.
    var k: Double { config.intensity.strength }
    var seconds: Double { t * config.durationSeconds }
    var eased: Double { Easing.inOut(t) }
    var center: CGPoint { CGPoint(x: w / 2, y: h / 2) }
    var diagonal: Double { hypot(w, h) }
    /// 0 → 1 over the first three quarters of the clip: how far a transformation has got.
    var progress: Double { Easing.smoothstep(0.05, 0.75, t) }
}

private enum ParticleStyle {
    /// Warm dust motes catching the light.
    case floating
    /// Sparse, cool and slow.
    case drift
    /// Big out-of-focus discs close to the lens: they move the most.
    case bokeh
}

private extension FrameComposer {
    /// A soft disc of light: `color` at the center, fading out by `radius`.
    static func glow(_ center: CGPoint, radius: Double, color: RGBA, core: Double, blend: FrameBlend = .screen) -> DrawOp {
        .radial(center: center, radius: radius, stops: [
            GradientStop(0, color),
            GradientStop(core, color.alpha(color.a * 0.45)),
            GradientStop(1, color.alpha(0)),
        ], blend: blend)
    }

    /// A soft ring of `width` around `radius`.
    static func ring(_ center: CGPoint, radius: Double, width: Double, color: RGBA, blend: FrameBlend) -> DrawOp {
        let outer = radius + width
        let inner = max(0, radius - width) / outer
        return .radial(center: center, radius: outer, stops: [
            GradientStop(0, color.alpha(0)),
            GradientStop(inner, color.alpha(0)),
            GradientStop(max(inner, radius / outer), color),
            GradientStop(1, color.alpha(0)),
        ], blend: blend)
    }

    /// Where a point floating in the scene lands after the camera move. `depth` above 1 is
    /// nearer the lens than the photo, so it moves (and spreads) more: that's the parallax.
    static func project(_ point: CGPoint, _ fx: EffectContext, depth: Double) -> CGPoint {
        let base = max(0.5, min(fx.config.camera.zoomStart, fx.config.camera.zoomEnd))
        let zoom = pow(fx.frame.scale / base, depth)
        return CGPoint(
            x: fx.center.x + (point.x - fx.center.x) * zoom + fx.frame.offset.x * fx.w * depth,
            y: fx.center.y + (point.y - fx.center.y) * zoom + fx.frame.offset.y * fx.h * depth
        )
    }

    static func motionBlur(_ fx: EffectContext, aspect: Double) -> [DrawOp] {
        // Echoes of where the camera just was: invisible on slow moves, a zoom or spin blur
        // on fast ones (beat kicks, the spin-in).
        let duration = max(fx.config.durationSeconds, 0.1)
        return [(0.045, 0.30), (0.09, 0.15)].map { lag, alpha in
            let past = MotionEngine.frame(for: fx.config, at: max(0, fx.t - lag / duration), aspect: aspect)
            return .photo(transform: photoTransform(past, size: fx.size), alpha: alpha * fx.k, blend: .normal)
        }
    }

    static func gradualLight(_ fx: EffectContext) -> [DrawOp] {
        // Opens dim, then light spills in from above as the scene is revealed.
        let lift = Easing.smoothstep(0, 0.75, fx.t)
        let warm = RGBA.rgb(255, 228, 196, 0.30 * fx.k * Easing.smoothstep(0.15, 1, fx.t))
        return [
            .fill(.black(0.45 * fx.k * (1 - lift)), blend: .normal),
            glow(CGPoint(x: fx.w * 0.5, y: -fx.h * 0.08), radius: fx.h * 1.05, color: warm, core: 0.35),
        ]
    }

    static func brightnessLift(_ fx: EffectContext) -> [DrawOp] {
        // From a little dim to bright, with light gathering at the top.
        let p = fx.progress
        return [
            .fill(.black(0.26 * fx.k * (1 - p)), blend: .normal),
            .fill(.white(0.07 * fx.k * p), blend: .plusLighter),
            glow(CGPoint(x: fx.w * 0.5, y: fx.h * 0.1), radius: fx.h * 0.8,
                 color: .rgb(255, 238, 214, 0.26 * fx.k * p), core: 0.4),
        ]
    }

    static func lensGlow(_ fx: EffectContext) -> [DrawOp] {
        // A low sun just out of frame, top right, blooming over everything.
        let sun = CGPoint(x: fx.w * 0.8, y: fx.h * (0.14 + 0.03 * fx.eased))
        let rise = 0.7 + 0.3 * fx.eased
        return [
            .radial(center: sun, radius: fx.w * 1.25, stops: [
                GradientStop(0, .rgb(255, 222, 160, 0.62 * fx.k * rise)),
                GradientStop(0.3, .rgb(255, 170, 92, 0.26 * fx.k * rise)),
                GradientStop(1, .rgb(255, 170, 92, 0)),
            ], blend: .screen),
        ]
    }

    static func warmFlare(_ fx: EffectContext) -> [DrawOp] {
        // A warm source drifting across the top, with an anamorphic streak and lens ghosts
        // mirrored through the center.
        let a = fx.k * (0.92 + 0.08 * sin(2 * .pi * 3 * fx.t))
        let source = CGPoint(x: fx.w * (0.84 - 0.24 * fx.eased), y: fx.h * (0.2 + 0.04 * fx.eased))
        let streak = RGBA.rgb(255, 206, 150, 0.38 * a)
        var ops: [DrawOp] = [
            glow(source, radius: fx.w * 0.8, color: .rgb(255, 186, 120, 0.45 * a), core: 0.3),
            glow(source, radius: fx.w * 0.1, color: .rgb(255, 246, 226, 0.8 * a), core: 0.35),
            .streak(from: CGPoint(x: source.x - fx.w, y: source.y), to: CGPoint(x: source.x + fx.w, y: source.y),
                    width: fx.h * 0.012,
                    stops: [GradientStop(0, streak.alpha(0)), GradientStop(0.5, streak), GradientStop(1, streak.alpha(0))],
                    blend: .screen),
        ]
        let ghosts: [(distance: Double, radius: Double, color: RGBA)] = [
            (0.4, 0.05, .rgb(255, 190, 130, 0.14 * a)),
            (0.75, 0.03, .rgb(255, 230, 180, 0.12 * a)),
            (1.15, 0.09, .rgb(210, 170, 255, 0.08 * a)),
        ]
        for ghost in ghosts {
            let point = CGPoint(x: fx.center.x + (fx.center.x - source.x) * ghost.distance,
                                y: fx.center.y + (fx.center.y - source.y) * ghost.distance)
            ops.append(glow(point, radius: fx.w * ghost.radius, color: ghost.color, core: 0.7))
        }
        return ops
    }

    static func lightBloom(_ fx: EffectContext) -> DrawOp {
        // A soft warm wash of light from the top left that slowly breathes.
        let breathe = 0.85 + 0.15 * sin(2 * .pi * fx.t)
        return .radial(center: CGPoint(x: fx.w * 0.26, y: fx.h * 0.12), radius: fx.w * 1.15, stops: [
            GradientStop(0, .rgb(255, 218, 178, 0.46 * fx.k * breathe)),
            GradientStop(0.45, .rgb(255, 192, 146, 0.18 * fx.k * breathe)),
            GradientStop(1, .rgb(255, 192, 146, 0)),
        ], blend: .screen)
    }

    static func centerLight(_ fx: EffectContext) -> DrawOp {
        // Light gathers on the subject and tightens, like a follow spot finding focus.
        let r = Easing.smoothstep(0, 0.7, fx.t)
        return .radial(center: CGPoint(x: fx.w * 0.5, y: fx.h * 0.42), radius: fx.w * (0.78 - 0.3 * fx.eased), stops: [
            GradientStop(0, .rgb(255, 242, 222, 0.38 * fx.k * r)),
            GradientStop(0.6, .rgb(255, 232, 206, 0.12 * fx.k * r)),
            GradientStop(1, .rgb(255, 232, 206, 0)),
        ], blend: .screen)
    }

    static func lightLeak(_ fx: EffectContext) -> [DrawOp] {
        // Two warm leaks that swell and fade, as if light got into the camera.
        let side = 0.42 * fx.k * pow(0.55 + 0.45 * sin(2 * .pi * (fx.t + 0.1)), 2)
        let corner = 0.26 * fx.k * (0.5 + 0.5 * sin(2 * .pi * (fx.t + 0.6)))
        let orange = RGBA.rgb(255, 112, 58, side)
        let pink = RGBA.rgb(255, 120, 150, corner)
        return [
            .linear(from: CGPoint(x: 0, y: fx.h * 0.35), to: CGPoint(x: fx.w * 0.6, y: fx.h * 0.5), stops: [
                GradientStop(0, orange), GradientStop(0.45, orange.alpha(side * 0.35)), GradientStop(1, orange.alpha(0)),
            ], blend: .screen),
            .linear(from: CGPoint(x: fx.w, y: 0), to: CGPoint(x: fx.w * 0.45, y: fx.h * 0.28), stops: [
                GradientStop(0, pink), GradientStop(1, pink.alpha(0)),
            ], blend: .screen),
        ]
    }

    static func shine(_ fx: EffectContext) -> [DrawOp] {
        // A diagonal sheen sweeps across once the transformation lands.
        let s = (fx.t - 0.55) / 0.35
        guard s > 0, s < 1 else { return [] }
        let white = RGBA.white(0.42 * fx.k * sin(.pi * s))
        let along = -0.3 + 1.6 * s
        let center = CGPoint(x: fx.w * along, y: fx.h * along)
        let half = 0.18 // of the diagonal
        let dx = fx.w * half, dy = fx.h * half
        return [.linear(from: CGPoint(x: center.x - dx, y: center.y - dy), to: CGPoint(x: center.x + dx, y: center.y + dy), stops: [
            GradientStop(0, white.alpha(0)), GradientStop(0.5, white), GradientStop(1, white.alpha(0)),
        ], blend: .screen)]
    }

    static func particles(_ fx: EffectContext, style: ParticleStyle) -> [DrawOp] {
        let count: Int, seed: Int, color: RGBA
        let radius: ClosedRange<Double>, alpha: ClosedRange<Double>, depth: ClosedRange<Double>
        switch style {
        case .floating:
            (count, seed, color) = (24, 11, .rgb(255, 236, 204, 1))
            (radius, alpha, depth) = (0.004...0.016, 0.22...0.55, 0.6...1.4)
        case .drift:
            (count, seed, color) = (14, 29, .rgb(214, 228, 255, 1))
            (radius, alpha, depth) = (0.003...0.011, 0.18...0.45, 0.7...1.2)
        case .bokeh:
            (count, seed, color) = (7, 47, .rgb(255, 240, 220, 1))
            (radius, alpha, depth) = (0.03...0.06, 0.08...0.18, 2.0...2.8)
        }
        func lerp(_ range: ClosedRange<Double>, _ x: Double) -> Double {
            range.lowerBound + (range.upperBound - range.lowerBound) * x
        }
        return (0..<count).map { i in
            func n(_ salt: Int) -> Double { Noise.unit(seed &+ i &* 131, salt) }
            // Whole numbers of trips per clip, so the loop has no seam.
            let trips = style != .drift && n(1) < 0.3 ? 2.0 : 1.0
            let y = Easing.frac(n(2) - fx.t * trips) * 1.1 - 0.05
            let x = n(3) + 0.025 * sin(2 * .pi * (fx.t + n(4)))
            let point = project(CGPoint(x: x * fx.w, y: y * fx.h), fx, depth: lerp(depth, n(5)))
            let twinkle = 0.7 + 0.3 * sin(2 * .pi * (fx.t * (1 + floor(n(7) * 2)) + n(4)))
            return glow(point, radius: lerp(radius, n(6) * n(6)) * fx.w,
                        color: color.alpha(lerp(alpha, n(8)) * twinkle * fx.k),
                        core: style == .bokeh ? 0.75 : 0.5)
        }
    }

    static func fallingStars(_ fx: EffectContext) -> [DrawOp] {
        var ops: [DrawOp] = []
        for i in 0..<16 {
            func n(_ salt: Int) -> Double { Noise.unit(73 &+ i &* 131, salt) }
            let trips = n(1) < 0.35 ? 2.0 : 1.0
            let fall = Easing.frac(n(2) + fx.t * trips) // wraps above and below the frame
            let length = (0.05 + 0.09 * n(3)) * fx.h
            let head = project(CGPoint(x: (n(4) * 1.1 - 0.05 - 0.06 * fall) * fx.w, y: (fall * 1.3 - 0.15) * fx.h), fx, depth: 1)
            let tail = CGPoint(x: head.x + length * 0.2, y: head.y - length)
            let width = (0.0022 + 0.0034 * n(5)) * fx.w
            let a = (0.5 + 0.45 * n(6)) * fx.k
            let trail = RGBA.rgb(222, 234, 255, a)
            ops.append(.streak(from: tail, to: head, width: width,
                               stops: [GradientStop(0, trail.alpha(0)), GradientStop(1, trail)], blend: .screen))
            ops.append(glow(head, radius: width * 4, color: .white(min(1, a * 1.2)), core: 0.3))
            if n(7) > 0.7 {
                // The brightest ones twinkle with a four-point glint.
                let reach = width * 9 * (0.75 + 0.25 * sin(2 * .pi * (fx.t * 2 + n(8))))
                let glint = RGBA.white(a * 0.8)
                let stops = [GradientStop(0, glint.alpha(0)), GradientStop(0.5, glint), GradientStop(1, glint.alpha(0))]
                ops.append(.streak(from: CGPoint(x: head.x - reach, y: head.y), to: CGPoint(x: head.x + reach, y: head.y),
                                   width: width * 0.6, stops: stops, blend: .screen))
                ops.append(.streak(from: CGPoint(x: head.x, y: head.y - reach), to: CGPoint(x: head.x, y: head.y + reach),
                                   width: width * 0.6, stops: stops, blend: .screen))
            }
        }
        return ops
    }

    static func ripples(_ fx: EffectContext, rings: Bool, dots: Bool) -> [DrawOp] {
        let perClip = Double(MotionEngine.rippleCount)
        let origin = CGPoint(x: fx.w * 0.5, y: fx.h * 0.46)
        let reach = 0.62 * fx.diagonal
        var ops: [DrawOp] = []
        // Each ring lives for two emission periods, so two are on screen at once; counting
        // from the wrapped time keeps the loop seamless.
        for generation in 0..<2 {
            let born = floor(fx.t * perClip) - Double(generation)
            let age = (fx.t * perClip - born) / 2
            guard age >= 0, age < 1 else { continue }
            // Which of the clip's ripples this is, counted so the last frame matches the first.
            let count = MotionEngine.rippleCount
            let slot = Double((Int(born) % count + count) % count)
            let radius = reach * Easing.outCubic(age)
            let width = fx.w * (0.018 + 0.035 * age)
            let a = 0.45 * fx.k * pow(1 - age, 1.6)
            if rings {
                // A faint shadow just inside the bright edge reads as the image bending.
                ops.append(ring(origin, radius: max(0, radius - width * 1.3), width: width, color: .black(a * 0.35), blend: .normal))
                ops.append(ring(origin, radius: radius, width: width, color: .rgb(205, 240, 255, a), blend: .screen))
            }
            if dots {
                for i in 0..<14 {
                    let angle = 2 * .pi * Double(i) / 14 + age * 0.8 + slot * 0.37
                    let point = CGPoint(x: origin.x + cos(angle) * radius, y: origin.y + sin(angle) * radius)
                    ops.append(glow(point, radius: fx.w * (0.008 + 0.01 * age), color: .white(a * 0.9), core: 0.3))
                }
            }
        }
        return ops
    }

    static func vignette(_ fx: EffectContext, clearUntil: Double, alpha: Double) -> DrawOp {
        .radial(center: fx.center, radius: fx.diagonal / 2, stops: [
            GradientStop(0, .black(0)), GradientStop(clearUntil, .black(0)), GradientStop(1, .black(alpha)),
        ], blend: .normal)
    }

    static func grain(_ fx: EffectContext, alpha: Double) -> DrawOp {
        // A fresh grain pattern 24 times a second, like film, at the same moments in the
        // preview and the export.
        let index = Int(fx.seconds * 24)
        let tile = max(fx.w, 1) * 0.12
        return .grain(offset: CGPoint(x: Noise.unit(index, 1) * tile, y: Noise.unit(index, 2) * tile),
                      tileSize: tile, alpha: alpha, blend: .overlay)
    }
}

// MARK: - Shared helpers

/// Deterministic pseudo-random numbers in 0..<1, so every render of a frame is identical.
enum Noise {
    static func unit(_ a: Int, _ b: Int) -> Double {
        var x = (UInt64(bitPattern: Int64(a)) &* 0x9E37_79B9_7F4A_7C15) ^ (UInt64(bitPattern: Int64(b)) &* 0xC2B2_AE3D_27D4_EB4F)
        x ^= x >> 31
        x &*= 0xBF58_476D_1CE4_E5B9
        x ^= x >> 27
        x &*= 0x94D0_49BB_1331_11EB
        x ^= x >> 31
        return Double(x >> 11) / Double(UInt64(1) << 53)
    }
}

/// A 128×128 tile of film grain (gray noise around 50%), made once.
enum GrainTile {
    static let pixelSize = 128

    static let image: CGImage? = {
        let side = pixelSize
        var state: UInt64 = 0x2545_F491_4F6C_DD1D
        func next() -> Double {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Double(state >> 11) / Double(UInt64(1) << 53)
        }
        // Sum of three uniforms: roughly Gaussian grain, centered on mid gray.
        let bytes = (0..<(side * side)).map { _ in
            UInt8(min(max(0.5 + (next() + next() + next() - 1.5) * 0.45, 0), 1) * 255)
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: side,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }()
}

// MARK: - CoreGraphics renderer

/// Draws composer steps with CoreGraphics: the video export and the history thumbnails.
enum CGFrameRenderer {
    /// The photo with a template's grade applied, at the photo's own size. The export calls
    /// this once per clip and draws every frame from the result.
    static func gradedPhoto(_ photo: CGImage, steps: [GradeStep]) -> CGImage {
        guard !steps.isEmpty,
              let ctx = CGContext(
                data: nil, width: photo.width, height: photo.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              )
        else { return photo }
        let rect = CGRect(x: 0, y: 0, width: photo.width, height: photo.height)
        ctx.draw(photo, in: rect)
        for step in steps {
            ctx.saveGState()
            switch step {
            case let .selfBlend(alpha, blend):
                ctx.setAlpha(CGFloat(alpha))
                ctx.setBlendMode(blend.cgBlendMode)
                ctx.draw(photo, in: rect)
            case let .fill(color, blend):
                ctx.setBlendMode(blend.cgBlendMode)
                ctx.setFillColor(color.cgColor)
                ctx.fill(rect)
            }
            ctx.restoreGState()
        }
        return ctx.makeImage() ?? photo
    }

    /// Draws one frame's steps. `photo` is the graded photo from `gradedPhoto`.
    static func draw(_ ops: [DrawOp], photo: CGImage, in ctx: CGContext, size: CGSize) {
        let photoRect = FrameComposer.photoRect(photoSize: CGSize(width: photo.width, height: photo.height), in: size)
        let frameRect = CGRect(origin: .zero, size: size)

        ctx.saveGState()
        // The steps are in y-down frame space; bitmap contexts are y-up.
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)

        for op in ops {
            ctx.saveGState()
            switch op {
            case let .photo(transform, alpha, blend):
                ctx.setAlpha(CGFloat(alpha))
                ctx.setBlendMode(blend.cgBlendMode)
                ctx.interpolationQuality = .high
                ctx.concatenate(transform)
                // Flip about the photo's own rect, so it draws upright in y-down space.
                ctx.translateBy(x: 0, y: photoRect.minY + photoRect.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(photo, in: photoRect)

            case let .fill(color, blend):
                ctx.setBlendMode(blend.cgBlendMode)
                ctx.setFillColor(color.cgColor)
                ctx.fill(frameRect)

            case let .radial(center, radius, stops, blend):
                guard radius > 0, let gradient = gradient(stops) else { break }
                let r = CGFloat(radius)
                ctx.setBlendMode(blend.cgBlendMode)
                if (stops.last?.color.a ?? 1) <= 0.002 {
                    // Fades to nothing: only its own square can change.
                    ctx.clip(to: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                }
                ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: r,
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

            case let .linear(from, to, stops, blend):
                guard let gradient = gradient(stops) else { break }
                ctx.setBlendMode(blend.cgBlendMode)
                ctx.drawLinearGradient(gradient, start: from, end: to,
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

            case let .streak(from, to, width, stops, blend):
                guard let gradient = gradient(stops) else { break }
                ctx.setBlendMode(blend.cgBlendMode)
                ctx.setLineWidth(CGFloat(width))
                ctx.setLineCap(.round)
                ctx.move(to: from)
                ctx.addLine(to: to)
                ctx.replacePathWithStrokedPath()
                ctx.clip()
                ctx.drawLinearGradient(gradient, start: from, end: to,
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

            case let .grain(offset, tileSize, alpha, blend):
                guard let tile = GrainTile.image else { break }
                ctx.setAlpha(CGFloat(alpha))
                ctx.setBlendMode(blend.cgBlendMode)
                ctx.clip(to: frameRect)
                let side = CGFloat(tileSize)
                ctx.draw(tile, in: CGRect(x: -offset.x, y: -offset.y, width: side, height: side), byTiling: true)
            }
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }

    private static func gradient(_ stops: [GradientStop]) -> CGGradient? {
        CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: stops.map(\.color.cgColor) as CFArray,
            locations: stops.map { CGFloat($0.location) }
        )
    }
}

extension FrameBlend {
    var cgBlendMode: CGBlendMode {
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
