import CoreGraphics
import Foundation

/// One frame of camera motion, independent of output size.
///
/// The SwiftUI live preview (`MotionPreview`) and the video renderer (`VideoRenderer`)
/// both read from this same type, so what the user previews is exactly what they export.
struct MotionFrame: Equatable, Sendable {
    /// Zoom factor applied on top of an aspect-fill of the photo. Keep >= 1 to avoid black edges.
    var scale: CGFloat = 1
    /// Offset as a fraction of the frame size, in screen coordinates (+x right, +y down).
    var offset: CGPoint = .zero
    /// Clockwise rotation, in degrees.
    var rotation: Double = 0
    /// Strength of a white flash overlay, 0...1.
    var flash: Double = 0
}

/// The motion "recipes" behind every template.
///
/// When a real model (Kling, Seedance…) replaces the mock pipeline, each style maps to a
/// prompt / preset id on the backend; the local math here can stay as the instant preview.
enum MotionStyle: String, Codable, CaseIterable, Sendable {
    case slowZoom
    case pullBack
    case drift
    case rise
    case orbit
    case heartbeat
    case handheld
    case flashback
    case spinDrop
    case vertigo
    case dreamFloat
    case beatCut

    /// Human-readable label for the motion, shown as a chip on the detail screen.
    var label: String {
        switch self {
        case .slowZoom: "Push in"
        case .pullBack: "Pull out"
        case .drift: "Lateral pan"
        case .rise: "Tilt up"
        case .orbit: "Orbit"
        case .heartbeat: "Beat pulse"
        case .handheld: "Handheld"
        case .flashback: "Strobe zoom"
        case .spinDrop: "Spin in"
        case .vertigo: "Dolly zoom"
        case .dreamFloat: "Float"
        case .beatCut: "Step zoom"
        }
    }

    /// Motion at normalized time `t` (0...1) through the clip.
    func frame(at t: Double) -> MotionFrame {
        let t = min(max(t, 0), 1)
        let e = Easing.inOut(t)
        let twoPi = Double.pi * 2

        switch self {
        case .slowZoom:
            return MotionFrame(scale: 1.0 + 0.28 * e)

        case .pullBack:
            return MotionFrame(scale: 1.38 - 0.36 * e)

        case .drift:
            return MotionFrame(scale: 1.26, offset: CGPoint(x: -0.09 + 0.18 * e, y: 0))

        case .rise:
            return MotionFrame(scale: 1.26, offset: CGPoint(x: 0, y: 0.09 - 0.18 * e))

        case .orbit:
            let a = twoPi * t
            return MotionFrame(
                scale: 1.22 + 0.04 * sin(a),
                offset: CGPoint(x: 0.035 * cos(a), y: 0.035 * sin(a)),
                rotation: 3.5 * sin(a)
            )

        case .heartbeat:
            // Four "beats" per clip; each one kicks the zoom then decays.
            let kick = Easing.kick(t, beats: 4)
            return MotionFrame(scale: 1.06 + 0.12 * kick, flash: 0.08 * kick)

        case .handheld:
            // Layered sines read as organic hand shake without true randomness,
            // so the preview and the export match frame for frame.
            let x = 0.010 * (sin(t * 23) + 0.5 * sin(t * 61 + 1.3))
            let y = 0.010 * (sin(t * 19 + 0.7) + 0.5 * sin(t * 53))
            return MotionFrame(
                scale: 1.14 + 0.04 * e,
                offset: CGPoint(x: x, y: y),
                rotation: 0.9 * sin(t * 29)
            )

        case .flashback:
            let kick = Easing.kick(t, beats: 3)
            return MotionFrame(scale: 1.05 + 0.2 * e + 0.05 * kick, flash: 0.55 * kick)

        case .spinDrop:
            let o = Easing.outCubic(min(t / 0.55, 1))
            return MotionFrame(scale: 1.08 + 0.75 * (1 - o), rotation: -24 * (1 - o))

        case .vertigo:
            let p = e * e
            return MotionFrame(scale: 1.0 + 0.55 * p, rotation: 2.5 * p)

        case .dreamFloat:
            let a = twoPi * t
            return MotionFrame(
                scale: 1.16 + 0.03 * sin(a),
                offset: CGPoint(x: 0.018 * cos(a), y: 0.024 * sin(a)),
                rotation: 1.2 * sin(a)
            )

        case .beatCut:
            // Snaps to a tighter crop on each beat, with a small overshoot.
            let steps = 5.0
            let step = floor(t * steps)
            let kick = Easing.kick(t, beats: Int(steps))
            return MotionFrame(scale: 1.0 + 0.07 * step + 0.03 * kick)
        }
    }
}

/// Small easing toolkit shared by preview + renderer.
enum Easing {
    static func inOut(_ t: Double) -> Double {
        t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
    }

    static func outCubic(_ t: Double) -> Double {
        1 - pow(1 - t, 3)
    }

    /// A sharp attack + exponential decay, repeated `beats` times across 0...1.
    static func kick(_ t: Double, beats: Int) -> Double {
        let local = (t * Double(beats)).truncatingRemainder(dividingBy: 1)
        return exp(-local * 9)
    }
}
