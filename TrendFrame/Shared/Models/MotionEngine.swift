import CoreGraphics
import Foundation

/// One frame of camera motion, independent of output size.
///
/// `FrameComposer` turns it, plus the template's effects, into drawing steps that both the
/// live preview (`MotionPreview`) and the exporter (`VideoRenderer`) draw, so what the user
/// previews is exactly what they export.
struct MotionFrame: Equatable, Sendable {
    /// Zoom on top of an aspect-fill of the photo. `MotionEngine` keeps it high enough that
    /// the photo always covers the frame.
    var scale: Double = 1
    /// Offset as a fraction of the frame size, in screen coordinates (+x right, +y down).
    var offset: CGPoint = .zero
    /// Clockwise rotation, in degrees.
    var rotation: Double = 0
    /// Envelope of the current beat or pulse, 0...1 (1 on the hit). Effects use it to react
    /// to the rhythm.
    var pulse: Double = 0
    /// 1 at a beat drop, decaying after it; 0 for motions without a drop.
    var drop: Double = 0
    /// Zoom the engine added on top of the template's own, the same on every frame of a clip,
    /// so a pan or a zoom below 1 never shows the photo's edge. Already part of `scale`.
    var overscan: Double = 1
}

/// Turns a template's `model_config` into camera motion.
///
/// Most motion types are one smooth move between the camera's start and end values; the
/// rhythmic and stylized ones (pulse, orbit, handheld...) add their own shape on top. When a
/// cloud model replaces the mock pipeline, this stays as the instant on-device preview.
enum MotionEngine {
    /// Ripples per clip for `radial_expansion`. `FrameComposer` draws one ring per swell.
    static let rippleCount = 3

    /// Camera motion at normalized time `t` (0...1) through the clip, for a frame whose
    /// width divided by its height is `aspect`.
    static func frame(for config: ModelConfig, at t: Double, aspect: Double = 9.0 / 16.0) -> MotionFrame {
        frame(for: config, at: t, aspect: aspect, overscan: overscan(for: config, aspect: aspect))
    }

    /// The same, with the clip's `overscan` already worked out (it's one value per clip, so
    /// callers drawing many frames compute it once).
    static func frame(for config: ModelConfig, at t: Double, aspect: Double, overscan: Double) -> MotionFrame {
        var frame = rawFrame(config, t: min(max(t, 0), 1))
        frame.scale *= overscan
        frame.overscan = overscan
        // Rotation can need a touch more on some frames; this lets a spin-in still land at
        // its own zoom instead of carrying its widest frame's zoom through the whole clip.
        frame.scale = max(frame.scale, coverageScale(for: frame, aspect: aspect))
        return frame
    }

    /// The extra zoom a clip needs so its pans, sways and zoom-outs keep the photo covering
    /// the frame: 1 when the template's own zoom already does (every bundled template), more
    /// for a row in plain spec form like a pan at zoom 1.0. One value for the whole clip, so
    /// the move never pumps in and out to hide an edge. Rotation is left to the per-frame check.
    static func overscan(for config: ModelConfig, aspect: Double) -> Double {
        let samples = 48
        var needed = 1.0
        for i in 0...samples {
            var frame = rawFrame(config, t: Double(i) / Double(samples))
            frame.rotation = 0
            needed = max(needed, coverageScale(for: frame, aspect: aspect) / max(frame.scale, 0.01))
        }
        return needed
    }

    /// Beats in the clip: `duration_seconds` at the template's tempo (96 bpm when it has none),
    /// rounded to a whole number so the loop has no seam; at least one. Beat-based clips then
    /// run exactly this many beats (`ModelConfig.clipDuration`), so every beat is on tempo.
    static func beatCount(_ config: ModelConfig) -> Int {
        max(1, Int((config.durationSeconds * (config.bpm ?? 96) / 60).rounded()))
    }

    /// A good moment for the history thumbnail: mid-clip, between beats and clear of flashes.
    static func thumbnailTime(for config: ModelConfig) -> Double {
        if let scene = config.knownScene { return scene.thumbnailTime }
        switch config.motionType {
        case .beatDrop, .rhythmicPulse, .rhythmicZoom, .strobeZoom, .stepZoom:
            let beats = Double(beatCount(config))
            let beat = floor(beats / 2) + (config.motionType == .beatDrop ? 1 : 0)
            return min(1, (beat + 0.5) / beats)
        default:
            return 0.5
        }
    }

    /// The smallest zoom at which the photo still covers the whole frame, given the frame's
    /// offset and rotation. It assumes the photo exactly fills the frame (true for a 9:16
    /// photo; any other shape only adds room), so it can only err toward a touch more zoom.
    static func coverageScale(for frame: MotionFrame, aspect: Double) -> Double {
        guard aspect > 0 else { return 1 }
        let halfW = aspect / 2, halfH = 0.5
        let dx = Double(frame.offset.x) * aspect, dy = Double(frame.offset.y)
        let angle = frame.rotation * .pi / 180
        let cosA = cos(angle), sinA = sin(angle)
        var needed = 1.0
        for cornerX in [-halfW, halfW] {
            for cornerY in [-halfH, halfH] {
                // The frame's corner, taken back into the photo's own unrotated space.
                let vx = cornerX - dx, vy = cornerY - dy
                let ux = vx * cosA + vy * sinA
                let uy = -vx * sinA + vy * cosA
                needed = max(needed, abs(ux) / halfW, abs(uy) / halfH)
            }
        }
        return needed
    }

    // MARK: Motion types

    private static func rawFrame(_ config: ModelConfig, t: Double) -> MotionFrame {
        let camera = config.camera
        let zs = camera.zoomStart, ze = camera.zoomEnd
        let rs = camera.rotationStart ?? 0, re = camera.rotationEnd ?? 0
        let e = Easing.inOut(t)
        let beats = beatCount(config)
        let strength = config.intensity.strength

        switch config.motionType {
        case .rhythmicPulse:
            // A "lub-dub" double beat on every beat: rest at zoom_start, peak at zoom_end.
            let phase = Easing.frac(t * Double(beats))
            let beat = max(Easing.thump(phase), 0.6 * Easing.thump(phase - 0.22))
            return MotionFrame(scale: zs + (ze - zs) * beat, pulse: beat)

        case .rhythmicZoom:
            // One sharp kick per beat.
            let kick = Easing.kick(t, beats: beats)
            return MotionFrame(scale: zs + (ze - zs) * kick, pulse: kick)

        case .beatDrop:
            return beatDrop(config, t: t, beats: beats)

        case .circularOrbit:
            let angle = (camera.orbitDegrees ?? 360) * .pi / 180 * t
            let radius = camera.orbitRadius ?? 0.035
            return MotionFrame(
                scale: zs + (ze - zs) * e + 0.04 * sin(angle),
                offset: CGPoint(x: radius * cos(angle), y: radius * sin(angle)),
                rotation: rs + (re - rs) * e + 100 * radius * sin(angle)
            )

        case .inOutScale:
            // Rest, peak at mid-clip, rest: it loops without a seam.
            let breath = pow(sin(.pi * t), 2)
            return MotionFrame(scale: zs + (ze - zs) * breath, pulse: breath)

        case .radialExpansion:
            // A soft swell each time a ripple leaves the center.
            let phase = Easing.frac(t * Double(rippleCount))
            let swell = phase < 0.5 ? pow(sin(.pi * phase / 0.5), 2) : 0
            return MotionFrame(scale: zs + (ze - zs) * swell, pulse: swell)

        case .strobeZoom:
            let kick = Easing.kick(t, beats: beats)
            return MotionFrame(scale: zs + (ze - zs) * e + 0.05 * kick, pulse: kick)

        case .stepZoom:
            // Snaps to a tighter crop on each beat, with a small overshoot; the last step is zoom_end.
            let step = min(floor(t * Double(beats)), Double(beats - 1)) / Double(max(beats - 1, 1))
            let kick = Easing.kick(t, beats: beats)
            return MotionFrame(scale: zs + (ze - zs) * step + 0.03 * kick, pulse: kick)

        case .handheld:
            // Layered sines read as organic hand shake without true randomness, so the
            // preview and the export match frame for frame.
            let x = 0.010 * strength * (sin(t * 23) + 0.5 * sin(t * 61 + 1.3))
            let y = 0.010 * strength * (sin(t * 19 + 0.7) + 0.5 * sin(t * 53))
            return MotionFrame(
                scale: zs + (ze - zs) * e,
                offset: CGPoint(x: x, y: y),
                rotation: rs + (re - rs) * e + 0.9 * strength * sin(t * 29)
            )

        case .float:
            let angle = 2 * Double.pi * t
            return MotionFrame(
                scale: zs + (ze - zs) * e + 0.03 * sin(angle),
                offset: CGPoint(x: camera.panX / 2 * cos(angle), y: camera.panY / 2 * sin(angle)),
                rotation: rs + (re - rs) * e + 1.2 * sin(angle)
            )

        case .spinIn:
            // Lands in the first 55% of the clip, then holds.
            let landed = Easing.outCubic(min(t / 0.55, 1))
            return MotionFrame(scale: zs + (ze - zs) * landed, rotation: rs + (re - rs) * landed)

        case .dollyZoom:
            let p = e * e
            return MotionFrame(scale: zs + (ze - zs) * p, rotation: rs + (re - rs) * p)

        default:
            // Push in, pull out, pans, tilts, light reveal, and any type this build doesn't
            // know: one eased move between the camera's start and end values.
            var end = ze
            if !config.motionType.isKnown, zs == ze, camera.panX == 0, camera.panY == 0, rs == re {
                // A newer type whose motion lives in keys this build doesn't read: a gentle
                // push-in, so the clip still moves.
                end = zs * 1.08
            }
            return MotionFrame(
                scale: zs + (end - zs) * e,
                offset: CGPoint(x: camera.panX * (e - 0.5), y: -camera.panY * (e - 0.5)),
                rotation: rs + (re - rs) * e
            )
        }
    }

    /// Build-up kicks that grow (and double in speed for the last two beats), a hard punch-in
    /// on the drop halfway through, then steady kicks while the punch settles.
    private static func beatDrop(_ config: ModelConfig, t: Double, beats: Int) -> MotionFrame {
        let zs = config.camera.zoomStart, ze = config.camera.zoomEnd
        let count = Double(beats)
        let dropBeat = max(1, floor(count / 2))
        let dropTime = dropBeat / count

        if t < dropTime {
            let build = t / dropTime
            let riser = t >= (dropBeat - 2) / count
            let kick = Easing.kick(t, beats: riser ? beats * 2 : beats)
            let amount = 0.12 + 0.30 * build * build
            return MotionFrame(
                scale: zs + (ze - zs) * (0.25 * build + 0.6 * amount * kick),
                pulse: kick * amount / 0.42
            )
        }

        let since = (t - dropTime) * config.clipDuration // seconds since the drop
        let drop = exp(-since * 2.2)
        let kick = Easing.kick(t, beats: beats)
        return MotionFrame(
            scale: zs + (ze - zs) * (0.35 + 0.65 * drop + 0.18 * kick * (1 - drop)),
            rotation: 1.4 * drop * sin(since * 20),
            pulse: max(kick * 0.6, drop),
            drop: drop
        )
    }
}

/// Small easing toolkit shared by the motion and the effects.
enum Easing {
    static func inOut(_ t: Double) -> Double {
        t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
    }

    static func outCubic(_ t: Double) -> Double {
        1 - pow(1 - t, 3)
    }

    /// A sharp attack and exponential decay, repeated `beats` times across 0...1.
    static func kick(_ t: Double, beats: Int) -> Double {
        exp(-frac(t * Double(beats)) * 9)
    }

    /// A quick but smooth thump: 0 before `x` = 0, peaks at 1 around 0.03, then decays.
    static func thump(_ x: Double) -> Double {
        guard x > 0 else { return 0 }
        return min(1, (1 - exp(-x * 60)) * exp(-x * 12) / 0.585)
    }

    static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
        return t * t * (3 - 2 * t)
    }

    static func frac(_ x: Double) -> Double {
        x - floor(x)
    }
}
