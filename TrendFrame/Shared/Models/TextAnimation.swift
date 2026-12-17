import Foundation

/// One frame of a text animation: how the finish draws the resting text layer on that frame.
struct TextAnimationState: Equatable, Sendable {
    /// Opacity, 0...1.
    var alpha: Double
    /// Scale about the layer's center; 1 at rest.
    var scale: Double
    /// Vertical offset as a fraction of the frame height, + down; 0 at rest.
    var dy: Double
    /// Typewriter only: how many graphemes show, drawn from the full layout so nothing
    /// reflows (0 draws no layer). nil shows all of them.
    var revealed: Int?
}

/// The text animations, as pure functions of the frame index.
///
/// Time comes from the frame index i in 0..<N, with N and the frame rate taken from the
/// master's video track: t = i / fps and T = N / fps, in seconds. So nothing assumes a frame
/// rate or a clip length, and the editor preview, the export and the thumbnails evaluate the
/// same formulas and agree frame for frame. The intro plays at the start of every loop.
enum TextAnimation {
    /// The opacity and motion of `id` on frame `i` of `n`, for a text of `g` graphemes.
    static func state(_ id: TextAnimationID, frame i: Int, fps: Double, frameCount n: Int, graphemes g: Int) -> TextAnimationState {
        let id = id.resolved
        guard fps > 0, n > 0 else {
            // Nothing to time against: show the text at rest.
            return TextAnimationState(alpha: 1, scale: 1, dy: 0, revealed: id == .typewriter ? max(g, 0) : nil)
        }
        let t = Double(i) / fps, clip = Double(n) / fps
        // The out-fade every animated mode shares. Frame 0 is at α 0 and the last frame close
        // to it (0.034 at 30 fps, 0.053 at 24), so nothing jumps at the loop point.
        let out = 1 - Easing.smoothstep(clip - 0.30, clip, t)

        switch id {
        case .none:
            return TextAnimationState(alpha: 1, scale: 1, dy: 0, revealed: nil)

        case .rise:
            // Comes up from 0.020 H below its place as it fades in; settled at 0.55 s.
            let p = Easing.outCubic(min(max((t - 0.10) / 0.45, 0), 1))
            return TextAnimationState(alpha: Easing.smoothstep(0.10, 0.40, t) * out, scale: 1,
                                      dy: (1 - p) * 0.020, revealed: nil)

        case .pop:
            // A damped spring from 0.60: it peaks at 1.0538 0.18 s in, and is within 0.3% of
            // 1 by 0.5 s.
            let tau = t - 0.10
            let scale = tau < 0 ? 0.60 : 1 - 0.40 * exp(-10 * tau) * cos(14 * tau)
            return TextAnimationState(alpha: Easing.smoothstep(0.10, 0.22, t) * out, scale: scale,
                                      dy: 0, revealed: nil)

        case .typewriter:
            // Opacity is the out-fade alone; 0 until the first grapheme shows, when there's
            // no layer to draw anyway.
            let shown = revealedGraphemes(at: t, graphemes: g)
            return TextAnimationState(alpha: shown > 0 ? out : 0, scale: 1, dy: 0, revealed: shown)

        default:
            // Fade, and any animation this build doesn't know.
            return TextAnimationState(alpha: Easing.smoothstep(0.10, 0.60, t) * out, scale: 1,
                                      dy: 0, revealed: nil)
        }
    }

    /// Typewriter's speed in graphemes per second: 14, or faster for long text, so even 80
    /// graphemes are all in by 1.70 s.
    static func revealRate(graphemes g: Int) -> Double {
        max(14, Double(g) / 1.6)
    }

    /// When the intro is over and the text rests, in seconds from the start of the loop.
    static func settleSeconds(_ id: TextAnimationID, graphemes g: Int) -> Double {
        switch id.resolved {
        case .none: 0
        case .rise: 0.55
        case .pop: 0.60
        case .typewriter: 0.10 + Double(max(g, 0)) / revealRate(graphemes: g)
        default: 0.60  // Fade
        }
    }

    /// The rest time, in seconds: the frame thumbnails, look cards, the paused editor and the
    /// Reduce Motion poster show. It is the template's own thumbnail moment (`thumbnailTime`,
    /// normalized: `MotionEngine.thumbnailTime(for:)`, or 0.5 for an unknown template), but
    /// never before the text has settled, nor inside the out-fade. For every bundled template
    /// that's 2.5–3.5 s in, with all the text showing.
    static func restSeconds(clipSeconds: Double, thumbnailTime: Double, settle: Double) -> Double {
        max(0, min(clipSeconds - 0.5, max(thumbnailTime * clipSeconds, settle + 0.10)))
    }

    /// Graphemes the typewriter shows `t` seconds in: none before 0.10 s, then the first at
    /// once and one more every 1 / rate seconds. A hard cut per grapheme; spaces count.
    private static func revealedGraphemes(at t: Double, graphemes g: Int) -> Int {
        guard g > 0, t >= 0.10 else { return 0 }
        // The 1e-9 keeps a frame that lands exactly on a step from flooring one short.
        let steps = ((t - 0.10) * revealRate(graphemes: g) + 1e-9).rounded(.down)
        return min(g, Int(min(steps, Double(g))) + 1)
    }
}
