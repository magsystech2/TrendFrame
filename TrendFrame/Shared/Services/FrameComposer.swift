import CoreGraphics
import CoreImage
import CoreText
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
    /// The same photo out of focus: a Gaussian blur of `radius` frame points. The export
    /// blurs it once per clip (`CGFrameRenderer.prepare`), the preview as it draws.
    case softPhoto(transform: CGAffineTransform, alpha: Double, radius: Double)
    /// The same photo with more local contrast: drawn over itself in soft light at `clarity`.
    /// The export makes it once per clip, the preview as it draws.
    case clearPhoto(transform: CGAffineTransform, alpha: Double, clarity: Double)
    /// The photo under `transform`, only inside the ring from `inner` to `outer` around
    /// `center`: a band of slightly magnified image that reads as the picture bending.
    case photoBand(transform: CGAffineTransform, center: CGPoint, inner: Double, outer: Double, alpha: Double)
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

    // The steps below are only in the layered scenes (`SceneComposer`). The export's
    // renderers draw them: the live preview of a scene shows its frames (see `MotionPreview`).

    /// One layer of the photo, aspect-filled like `photo`.
    case layer(PhotoLayer, transform: CGAffineTransform, alpha: Double, blend: FrameBlend)
    /// A layer in 3D: aspect-filled like `photo`, with its parts moved apart by how near they are.
    case relief(PhotoLayer, bend: Relief.Bend, transform: CGAffineTransform, alpha: Double)
    /// A crop of a layer set into `rect`. `source` is in frame points, over the photo's own
    /// 9:16 framing.
    case panel(PhotoLayer, source: CGRect, rect: CGRect, corner: Double, transform: CGAffineTransform, alpha: Double)
    /// Rounded rects in one color, over a soft shadow of `shadow` points.
    case shape([CGRect], corner: Double, color: RGBA, shadow: Double, transform: CGAffineTransform)
    /// One line of type, centered on the origin of `transform`.
    case text(String, font: SceneFont, size: Double, color: RGBA, transform: CGAffineTransform, alpha: Double)
    /// A hand-drawn line through `points`.
    case stroke([CGPoint], width: Double, color: RGBA, transform: CGAffineTransform)
    /// Black everywhere outside a rounded rect, with a slightly soft edge: a film camera's gate.
    case gate(CGRect, corner: Double)

    /// Steps that would draw nothing are dropped before rendering.
    var isVisible: Bool {
        switch self {
        case .photo(_, let alpha, _), .softPhoto(_, let alpha, _), .clearPhoto(_, let alpha, _), .grain(_, _, let alpha, _):
            alpha > 0.002
        case .photoBand(_, _, let inner, let outer, let alpha):
            alpha > 0.002 && outer > inner
        case .fill(let color, _):
            color.a > 0.002
        case .radial(_, _, let stops, _), .linear(_, _, let stops, _), .streak(_, _, _, let stops, _):
            stops.contains { $0.color.a > 0.002 }
        case .layer(_, _, let alpha, _), .relief(_, _, _, let alpha), .panel(_, _, _, _, _, let alpha), .text(_, _, _, _, _, let alpha):
            alpha > 0.002
        case .shape(let rects, _, let color, _, _):
            color.a > 0.002 && !rects.isEmpty
        case .stroke(let points, _, let color, _):
            color.a > 0.002 && points.count > 1
        case .gate:
            true
        }
    }
}

/// A look applied to the photo itself, before any motion. Grades don't change over the clip,
/// so the export bakes them into the photo once and the preview applies them as it draws.
/// (Looks that build over the clip, like clarity, are drawing steps instead.)
enum GradeStep: Equatable {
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
    /// The steps for normalized time `t` (0...1) in a frame of `size` points. `info` says where
    /// the subject is, for the layered scenes (`PreparedPhoto.info`).
    static func ops(for config: ModelConfig, at t: Double, size: CGSize, info: SceneInfo = .empty) -> [DrawOp] {
        guard size.width > 0, size.height > 0 else { return [] }
        let t = min(max(t, 0), 1)
        if let scene = config.knownScene {
            return SceneComposer.ops(for: scene, config: config, at: t, size: size, info: info)
        }
        let aspect = Double(size.width / size.height)
        let overscan = MotionEngine.overscan(for: config, aspect: aspect)
        let frame = MotionEngine.frame(for: config, at: t, aspect: aspect, overscan: overscan)
        let fx = EffectContext(config: config, t: t, size: size, frame: frame)
        let on = Set(config.effects)
        let photo = photoTransform(frame, size: size)
        // Black first, so a photo with transparency looks the same in the preview and the export.
        var ops: [DrawOp] = [.fill(.black(1), blend: .normal), .photo(transform: photo, alpha: 1, blend: .normal)]

        // Photo passes. Fixed color looks are in `photoGrade`.
        if let clarity = clarity(for: config) {
            // Builds as the transformation lands, so the clip ends sharper than it starts:
            // the clearer photo fades in over the plain one, then takes its place.
            if fx.progress >= 1 {
                ops[1] = .clearPhoto(transform: photo, alpha: 1, clarity: clarity)
            } else {
                ops.append(.clearPhoto(transform: photo, alpha: fx.progress, clarity: clarity))
            }
        }
        if on.contains(.focusPull) {
            // Opens out of focus; the lens finds the subject as the light gathers on it.
            ops.append(.softPhoto(transform: photo, alpha: 1 - Easing.smoothstep(0.04, 0.6, t),
                                  radius: focusBlur(for: config, frameWidth: size.width)))
        }
        if on.contains(.softDistortion) { ops += distortion(fx, photo: photo) }
        // Echoes of where the camera just was.
        if on.contains(.motionBlur) { ops += motionBlur(fx, aspect: aspect) }

        // Color that changes over the clip: starts muted and comes into full color.
        if on.contains(.colorLift) {
            ops.append(.fill(RGBA(0.5, 0.5, 0.5, 0.8 * min(fx.k, 1) * (1 - fx.progress)), blend: .saturation))
        }

        // Exposure.
        if on.contains(.gradualLight) { ops += gradualLight(fx) }
        if on.contains(.brightnessLift) { ops += brightnessLift(fx) }

        // Scene.
        if on.contains(.moonRise) { ops += moonRise(fx) }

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
        let hasPulse = config.motionType.hasPulse
        if on.contains(.flash) {
            // Motion without a beat of its own still flashes on one.
            let pulse = hasPulse ? frame.pulse : Easing.kick(t, beats: MotionEngine.beatCount(config))
            ops.append(.fill(.white(min(0.9, 0.55 * fx.k * pulse)), blend: .normal))
        }
        if on.contains(.dropFlash) {
            // Motion without a drop of its own gets one at mid-clip.
            let drop = config.motionType == .beatDrop
                ? frame.drop
                : (t < 0.5 ? 0 : exp(-(t - 0.5) * config.clipDuration * 2.2))
            let flash = max(0.8 * fx.k * pow(drop, 4), 0.08 * (hasPulse ? frame.pulse : 0) * (1 - drop))
            ops.append(.fill(.white(min(0.9, flash)), blend: .normal))
        }

        return ops.filter(\.isVisible)
    }

    /// The template's fixed color looks, applied to the photo itself before any motion.
    static func photoGrade(for config: ModelConfig) -> [GradeStep] {
        let on = Set(config.effects)
        let k = config.intensity.strength
        var steps: [GradeStep] = []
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

    /// How strong `clarity` gets: the soft-light opacity of the photo over itself. Nil when
    /// the template has no clarity.
    static func clarity(for config: ModelConfig) -> Double? {
        config.effects.contains(.clarity) ? min(1, 0.4 * config.intensity.strength) : nil
    }

    /// How out of focus `focus_pull` starts, in frame points: a Gaussian blur radius.
    static func focusBlur(for config: ModelConfig, frameWidth: CGFloat) -> Double {
        Double(frameWidth) * 0.02 * config.intensity.strength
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
    var seconds: Double { t * config.clipDuration }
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
        // The clip's overscan is zoom the viewer never sees as motion, so it isn't parallax.
        let base = max(0.5, min(fx.config.camera.zoomStart, fx.config.camera.zoomEnd)) * fx.frame.overscan
        let zoom = pow(fx.frame.scale / base, depth)
        return CGPoint(
            x: fx.center.x + (point.x - fx.center.x) * zoom + fx.frame.offset.x * fx.w * depth,
            y: fx.center.y + (point.y - fx.center.y) * zoom + fx.frame.offset.y * fx.h * depth
        )
    }

    static func motionBlur(_ fx: EffectContext, aspect: Double) -> [DrawOp] {
        // Echoes of where the camera just was: invisible on slow moves, a zoom or spin blur
        // on fast ones (beat kicks, the spin-in).
        let duration = max(fx.config.clipDuration, 0.1)
        return [(0.045, 0.30), (0.09, 0.15)].map { lag, alpha in
            let past = MotionEngine.frame(for: fx.config, at: max(0, fx.t - lag / duration), aspect: aspect,
                                          overscan: fx.frame.overscan)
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

    /// A ripple on screen: how far it has spread, how wide its crest is, its age (0 → 1) and
    /// which of the clip's ripples it is.
    struct Ripple {
        let radius: Double, width: Double, age: Double, slot: Double
    }

    static func rippleOrigin(_ fx: EffectContext) -> CGPoint {
        CGPoint(x: fx.w * 0.5, y: fx.h * 0.46)
    }

    static func liveRipples(_ fx: EffectContext) -> [Ripple] {
        let perClip = Double(MotionEngine.rippleCount)
        let reach = 0.62 * fx.diagonal
        // Each ring lives for two emission periods, so two are on screen at once; counting
        // from the wrapped time keeps the loop seamless.
        return (0..<2).compactMap { generation in
            let born = floor(fx.t * perClip) - Double(generation)
            let age = (fx.t * perClip - born) / 2
            guard age >= 0, age < 1 else { return nil }
            // Which of the clip's ripples this is, counted so the last frame matches the first.
            let count = MotionEngine.rippleCount
            return Ripple(radius: reach * Easing.outCubic(age), width: fx.w * (0.018 + 0.035 * age),
                          age: age, slot: Double((Int(born) % count + count) % count))
        }
    }

    static func distortion(_ fx: EffectContext, photo: CGAffineTransform) -> [DrawOp] {
        // Where a ripple passes, the image inside its crest is pushed out a few points, like
        // light bending through a wave: a wide, faint band and a narrow, stronger one, so the
        // bend has soft edges.
        let origin = rippleOrigin(fx)
        var ops: [DrawOp] = []
        for ripple in liveRipples(fx) where ripple.radius > 1 {
            let push = fx.w * 0.014 * fx.k * (1 - ripple.age) // points the image moves outward
            for (spread, share, alpha) in [(2.2, 0.5, 0.5), (1.1, 1.0, 0.8)] {
                let magnify = 1 + min(0.25, push * share / ripple.radius)
                let bend = CGAffineTransform(translationX: origin.x, y: origin.y)
                    .scaledBy(x: magnify, y: magnify)
                    .translatedBy(x: -origin.x, y: -origin.y)
                ops.append(.photoBand(transform: photo.concatenating(bend), center: origin,
                                      inner: max(0, ripple.radius - ripple.width * spread),
                                      outer: ripple.radius + ripple.width * spread * 0.7,
                                      alpha: alpha * min(1, 3 * (1 - ripple.age))))
            }
        }
        return ops
    }

    static func moonRise(_ fx: EffectContext) -> [DrawOp] {
        // A full moon climbing out of the haze, high enough to stay in the sky of most photos
        // (it can't hide behind what's in them). It's far away, so the camera's own move
        // shifts it less than the photo.
        let center = project(CGPoint(x: fx.w * 0.7, y: fx.h * (0.42 - 0.25 * fx.eased)), fx, depth: 0.35)
        let r = fx.w * 0.08
        let a = min(1, 0.95 * fx.k) * Easing.smoothstep(0, 0.3, fx.t)
        let face = RGBA.rgb(246, 248, 255, a)
        var ops: [DrawOp] = [
            glow(center, radius: r * 6, color: .rgb(150, 182, 255, 0.24 * a), core: 0.22),
            .radial(center: center, radius: r, stops: [
                GradientStop(0, face), GradientStop(0.86, face), GradientStop(1, face.alpha(0)),
            ], blend: .screen),
        ]
        // Faint gray seas, so it reads as the moon rather than a lamp.
        for (dx, dy, size) in [(-0.3, -0.18, 0.38), (0.24, 0.1, 0.3), (-0.04, 0.36, 0.24)] {
            ops.append(glow(CGPoint(x: center.x + dx * r, y: center.y + dy * r), radius: r * size,
                            color: .rgb(120, 132, 160, 0.3 * a), core: 0.5, blend: .multiply))
        }
        return ops
    }

    static func ripples(_ fx: EffectContext, rings: Bool, dots: Bool) -> [DrawOp] {
        let origin = rippleOrigin(fx)
        var ops: [DrawOp] = []
        for ripple in liveRipples(fx) {
            let (radius, width, age, slot) = (ripple.radius, ripple.width, ripple.age, ripple.slot)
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

/// The photo as the export draws it, made once per clip by `CGFrameRenderer.prepare`.
/// (`CGImage` is immutable, so frames on several threads can share it.)
struct PreparedPhoto: @unchecked Sendable {
    /// With the template's grade, in 8-bit sRGB.
    var image: CGImage
    /// Out of focus, for `focus_pull`; nil when the template doesn't pull focus.
    var soft: CGImage?
    /// With clarity, for `clarity`; nil when the template has none.
    var clear: CGImage?
    /// The subject, its background and the other layers, for a scene; nil for other templates.
    var layers: SceneLayers?

    var info: SceneInfo { layers?.info ?? .empty }

    /// The picture for `layer`. A photo with no clear subject has no cut-out layers: its
    /// background is then the photo itself.
    func image(_ layer: PhotoLayer) -> CGImage? {
        if layer == .photo { return image }
        if let made = layers?.images[layer] { return made }
        return layer == .plate ? image : nil
    }
}

/// Draws composer steps with CoreGraphics: the video export and the history thumbnails.
enum CGFrameRenderer {
    /// Everything a clip draws its photo from, made once: the graded photo, and an
    /// out-of-focus copy when the template pulls focus, blurred for frames of `frameSize`.
    /// `depth` is the photo's own, for the 3D templates.
    static func prepare(_ photo: CGImage, depth: PhotoDepth? = nil, config: ModelConfig, frameSize: CGSize) -> PreparedPhoto {
        let graded = gradedPhoto(photo, steps: FrameComposer.photoGrade(for: config))
        var prepared = PreparedPhoto(image: graded)
        if let scene = config.knownScene {
            let layers = SubjectLayers.make(SceneComposer.layers(for: scene), from: graded, depth: depth, key: photo, frameSize: frameSize)
            prepared.image = layers.images[.photo] ?? graded
            prepared.layers = layers
            return prepared
        }
        if config.effects.contains(.focusPull), graded.width > 0 {
            // The blur is set in frame points, and each photo pixel covers `fill` of them.
            let rect = FrameComposer.photoRect(photoSize: CGSize(width: graded.width, height: graded.height), in: frameSize)
            let fill = max(Double(rect.width) / Double(graded.width), 0.0001)
            prepared.soft = softened(graded, radius: FrameComposer.focusBlur(for: config, frameWidth: frameSize.width) / fill)
        }
        if let clarity = FrameComposer.clarity(for: config) {
            prepared.clear = clarified(graded, amount: clarity)
        }
        return prepared
    }

    /// The photo drawn over itself in soft light at `amount`: more local contrast.
    static func clarified(_ photo: CGImage, amount: Double) -> CGImage? {
        guard let ctx = CGContext(
            data: nil, width: photo.width, height: photo.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: photo.width, height: photo.height)
        ctx.draw(photo, in: rect)
        ctx.setAlpha(CGFloat(amount))
        ctx.setBlendMode(.softLight)
        ctx.draw(photo, in: rect)
        return ctx.makeImage()
    }

    /// The photo with a template's grade applied, at the photo's own size, in 8-bit sRGB.
    /// An ungraded photo that's already 8-bit sRGB is returned as is. Anything else (a 16-bit
    /// wide-color camera photo, say) is redrawn once here, so no frame has to convert it again:
    /// the same pixels in about half the export time.
    static func gradedPhoto(_ photo: CGImage, steps: [GradeStep]) -> CGImage {
        let isPlainSRGB = photo.bitsPerComponent == 8 && photo.bitsPerPixel == 32
            && photo.colorSpace?.name == CGColorSpace.sRGB
        guard !steps.isEmpty || !isPlainSRGB,
              let ctx = CGContext(
                data: nil, width: photo.width, height: photo.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              )
        else { return photo }
        let rect = CGRect(x: 0, y: 0, width: photo.width, height: photo.height)
        ctx.draw(photo, in: rect)
        for case let .fill(color, blend) in steps {
            ctx.saveGState()
            ctx.setBlendMode(blend.cgBlendMode)
            ctx.setFillColor(color.cgColor)
            ctx.fill(rect)
            ctx.restoreGState()
        }
        return ctx.makeImage() ?? photo
    }

    /// A Gaussian blur of `radius` pixels, with the edges clamped so they don't darken.
    static func softened(_ photo: CGImage, radius: Double) -> CGImage? {
        guard radius >= 0.5 else { return photo }
        let input = CIImage(cgImage: photo)
        let blurred = input.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: input.extent)
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        return CIContext(options: [.outputColorSpace: sRGB, .cacheIntermediates: false])
            .createCGImage(blurred, from: input.extent, format: .BGRA8, colorSpace: sRGB)
    }

    /// Draws one frame's steps from the clip's prepared photo.
    static func draw(_ ops: [DrawOp], photo: PreparedPhoto, in ctx: CGContext, size: CGSize) {
        let image = photo.image
        let photoRect = FrameComposer.photoRect(photoSize: CGSize(width: image.width, height: image.height), in: size)
        let frameRect = CGRect(origin: .zero, size: size)

        ctx.saveGState()
        // The steps are in y-down frame space; bitmap contexts are y-up.
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)

        for op in ops {
            ctx.saveGState()
            switch op {
            case let .photo(transform, alpha, blend):
                drawPhoto(image, rect: photoRect, transform: transform, alpha: alpha, blend: blend, in: ctx)

            case let .softPhoto(transform, alpha, _):
                // Blurred once, in `prepare`, by the same radius.
                guard let soft = photo.soft else { break }
                drawPhoto(soft, rect: photoRect, transform: transform, alpha: alpha, blend: .normal, in: ctx)

            case let .clearPhoto(transform, alpha, _):
                // Made once, in `prepare`, at the same clarity.
                guard let clear = photo.clear else { break }
                drawPhoto(clear, rect: photoRect, transform: transform, alpha: alpha, blend: .normal, in: ctx)

            case let .photoBand(transform, center, inner, outer, alpha):
                ctx.addPath(band(center: center, inner: inner, outer: outer))
                ctx.clip(using: .evenOdd)
                drawPhoto(image, rect: photoRect, transform: transform, alpha: alpha, blend: .normal, in: ctx)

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

            case let .layer(layer, transform, alpha, blend):
                guard let picture = photo.image(layer) else { break }
                drawPhoto(picture, rect: photoRect, transform: transform, alpha: alpha, blend: blend, in: ctx)

            case let .relief(layer, bend, transform, alpha):
                guard let picture = photo.image(layer), let pixels = photo.layers?.pixels.of(layer, picture) else { break }
                // From a pixel of the frame to one of the photo.
                let back = transform.inverted()
                    .concatenating(CGAffineTransform(translationX: -photoRect.minX, y: -photoRect.minY))
                    .concatenating(CGAffineTransform(scaleX: CGFloat(picture.width) / photoRect.width, y: CGFloat(picture.height) / photoRect.height))
                let area = bend.area(of: photo.info.part(layer), photoRect: photoRect, transform, frame: size)
                guard let bent = bend.drawn(pixels, back, area: area) else { break }
                drawPhoto(bent, rect: area, transform: .identity, alpha: alpha, blend: .normal, in: ctx)

            case let .panel(layer, source, rect, corner, transform, alpha):
                guard let picture = photo.image(layer), source.width > 0 else { break }
                ctx.concatenate(transform)
                ctx.addPath(rounded([rect], corner))
                ctx.clip()
                let k = rect.width / source.width
                let whole = CGRect(x: rect.minX + (photoRect.minX - source.minX) * k, y: rect.minY + (photoRect.minY - source.minY) * k,
                                   width: photoRect.width * k, height: photoRect.height * k)
                drawPhoto(picture, rect: whole, transform: .identity, alpha: alpha, blend: .normal, in: ctx)

            case let .shape(rects, corner, color, shadow, transform):
                if shadow > 0 {
                    // Shadows ignore the transform: the offset is in the bitmap's own y-up space.
                    ctx.setShadow(offset: CGSize(width: 0, height: -shadow * 0.45), blur: CGFloat(shadow),
                                  color: CGColor(srgbRed: 0.08, green: 0.05, blue: 0.04, alpha: 0.5))
                }
                ctx.concatenate(transform)
                ctx.addPath(rounded(rects, corner))
                ctx.setFillColor(color.cgColor)
                ctx.fillPath()

            case let .text(string, font, points, color, transform, alpha):
                ctx.setAlpha(CGFloat(alpha))
                ctx.concatenate(transform)
                ctx.scaleBy(x: 1, y: -1)
                let line = font.line(string, size: points, color: color.cgColor)
                let width = CTLineGetTypographicBounds(line, nil, nil, nil)
                ctx.textMatrix = .identity
                ctx.textPosition = CGPoint(x: -width / 2, y: -font.capHeight * points / 2)
                CTLineDraw(line, ctx)

            case let .stroke(points, width, color, transform):
                ctx.concatenate(transform)
                ctx.addLines(between: points)
                ctx.setLineWidth(CGFloat(width))
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.setStrokeColor(color.cgColor)
                ctx.strokePath()

            case let .gate(rect, corner):
                // Three edges a little apart read as one soft one.
                for (grow, alpha) in [(0.0, 0.45), (0.35, 0.6), (0.7, 1.0)] {
                    let by = CGFloat(grow * 0.012) * size.width
                    ctx.addRect(frameRect)
                    ctx.addPath(rounded([rect.insetBy(dx: -by, dy: -by)], corner + Double(by)))
                    ctx.setFillColor(CGColor(gray: 0.02, alpha: CGFloat(alpha)))
                    ctx.fillPath(using: .evenOdd)
                }
            }
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }

    /// The photo under `transform`, upright in the y-down frame space `draw` sets up.
    private static func drawPhoto(_ image: CGImage, rect: CGRect, transform: CGAffineTransform, alpha: Double,
                                  blend: FrameBlend, in ctx: CGContext) {
        ctx.setAlpha(CGFloat(alpha))
        ctx.setBlendMode(blend.cgBlendMode)
        ctx.interpolationQuality = .high
        ctx.concatenate(transform)
        // Flip about the photo's own rect, so it draws upright in y-down space.
        ctx.translateBy(x: 0, y: rect.minY + rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: rect)
    }

    /// The ring between two circles, for an even-odd clip.
    static func band(center: CGPoint, inner: Double, outer: Double) -> CGPath {
        let path = CGMutablePath()
        path.addEllipse(in: CGRect(x: center.x - outer, y: center.y - outer, width: outer * 2, height: outer * 2))
        if inner > 0 {
            path.addEllipse(in: CGRect(x: center.x - inner, y: center.y - inner, width: inner * 2, height: inner * 2))
        }
        return path
    }

    private static func rounded(_ rects: [CGRect], _ corner: Double) -> CGPath {
        let path = CGMutablePath()
        for rect in rects {
            let r = max(0, min(CGFloat(corner), min(rect.width, rect.height) / 2))
            path.addRoundedRect(in: rect, cornerWidth: r, cornerHeight: r)
        }
        return path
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
