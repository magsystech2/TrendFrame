import Foundation

/// How the pipeline animates a template: the `model_config` JSONB column of a template row.
///
/// One spec drives everything: the cloud request later (Kling and Seedance get the camera
/// values and effect names), the MP4 the mock pipeline renders on device today, and the
/// live preview. Keys are snake_case so the JSON matches the database row as-is:
///
/// ```json
/// {
///   "motion_type": "cinematic_push_in",
///   "duration_seconds": 6,
///   "camera": { "zoom_start": 1.0, "zoom_end": 1.25, "pan_x": 0, "pan_y": 0 },
///   "intensity": "low",
///   "effects": ["warm_flare", "subtle_grain"],
///   "beat_sync": false,
///   "priority": false
/// }
/// ```
struct ModelConfig: Codable, Hashable, Sendable {
    var motionType: MotionType
    /// Clip length. Keep most templates at 5–7 s: short enough to rewatch, long enough to land.
    var durationSeconds: Double
    var camera: Camera
    /// Scales how strong the effects (and shake-style motion) are.
    var intensity: Intensity
    /// Looks layered over the motion. Names this build doesn't know are skipped.
    var effects: [Effect]
    /// Pulses land on a beat grid at `bpm`, ready to line up with a trending sound.
    var beatSync: Bool
    /// Tempo for beat-based motion. Optional; 96 when missing.
    var bpm: Double?
    /// Queue hint for the backend. The mock pipeline doesn't use it.
    var priority: Bool

    enum CodingKeys: String, CodingKey {
        case motionType = "motion_type"
        case durationSeconds = "duration_seconds"
        case camera, intensity, effects
        case beatSync = "beat_sync"
        case bpm, priority
    }

    /// The camera move over the clip, on top of the automatic 9:16 crop.
    struct Camera: Codable, Hashable, Sendable {
        /// Zoom at the first and last frame (1 = the plain 9:16 crop). Pulse motions use them
        /// as the resting and peak zoom; `in_out_scale` peaks mid-clip.
        var zoomStart: Double
        var zoomEnd: Double
        /// How far the picture travels across the frame over the clip, as a fraction of the
        /// frame: +x moves it right, +y moves it up (the camera moves the opposite way).
        /// `float` uses them as the size of its sway instead.
        var panX: Double
        var panY: Double
        /// Optional roll at the first and last frame, in degrees clockwise.
        var rotationStart: Double?
        var rotationEnd: Double?
        /// Optional, for `circular_orbit`: how far it goes round (default 360) and its
        /// radius as a fraction of the frame (default 0.035).
        var orbitDegrees: Double?
        var orbitRadius: Double?

        enum CodingKeys: String, CodingKey {
            case zoomStart = "zoom_start"
            case zoomEnd = "zoom_end"
            case panX = "pan_x"
            case panY = "pan_y"
            case rotationStart = "rotation_start"
            case rotationEnd = "rotation_end"
            case orbitDegrees = "orbit_degrees"
            case orbitRadius = "orbit_radius"
        }
    }
}

// MARK: - Open vocabularies
//
// Motion types, intensities, effects and providers are plain strings in the JSON. They are
// structs, not enums, so a value this build doesn't know yet (an effect added on the server
// next month, say) still decodes: the renderer then plays the plain camera move and skips
// any effect it can't draw, instead of the whole catalog failing to load.

/// The kind of camera move. A type this build doesn't know plays as a plain, eased move
/// between the camera's start and end values.
struct MotionType: Hashable, Sendable, Codable, ExpressibleByStringLiteral {
    let rawValue: String

    init(_ rawValue: String) { self.rawValue = rawValue }
    init(stringLiteral value: String) { rawValue = value }
    init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    static let cinematicPushIn: MotionType = "cinematic_push_in"
    static let pushInGlow: MotionType = "push_in_glow"
    static let slowZoomOut: MotionType = "slow_zoom_out"
    static let horizontalPan: MotionType = "horizontal_pan"
    static let upwardDrift: MotionType = "upward_drift"
    static let downwardDrift: MotionType = "downward_drift"
    static let lightReveal: MotionType = "light_reveal"
    static let circularOrbit: MotionType = "circular_orbit"
    static let rhythmicPulse: MotionType = "rhythmic_pulse"
    static let rhythmicZoom: MotionType = "rhythmic_zoom"
    static let beatDrop: MotionType = "beat_drop"
    static let inOutScale: MotionType = "in_out_scale"
    static let radialExpansion: MotionType = "radial_expansion"
    static let strobeZoom: MotionType = "strobe_zoom"
    static let stepZoom: MotionType = "step_zoom"
    static let handheld: MotionType = "handheld"
    static let float: MotionType = "float"
    static let spinIn: MotionType = "spin_in"
    static let dollyZoom: MotionType = "dolly_zoom"

    /// Short name for the detail screen's motion chip.
    var label: String {
        switch self {
        case .cinematicPushIn: "Push in"
        case .pushInGlow: "Push in"
        case .slowZoomOut: "Pull out"
        case .horizontalPan: "Lateral pan"
        case .upwardDrift: "Tilt up"
        case .downwardDrift: "Tilt down"
        case .lightReveal: "Light reveal"
        case .circularOrbit: "Orbit"
        case .rhythmicPulse: "Beat pulse"
        case .rhythmicZoom: "Beat zoom"
        case .beatDrop: "Build and drop"
        case .inOutScale: "Breathe"
        case .radialExpansion: "Ripple"
        case .strobeZoom: "Strobe zoom"
        case .stepZoom: "Step zoom"
        case .handheld: "Handheld"
        case .float: "Float"
        case .spinIn: "Spin in"
        case .dollyZoom: "Dolly zoom"
        default: rawValue.readableLabel
        }
    }
}

/// How strong the effects are: `low`, `medium` or `high`.
struct Intensity: Hashable, Sendable, Codable, ExpressibleByStringLiteral {
    let rawValue: String

    init(_ rawValue: String) { self.rawValue = rawValue }
    init(stringLiteral value: String) { rawValue = value }
    init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    static let low: Intensity = "low"
    static let medium: Intensity = "medium"
    static let high: Intensity = "high"

    /// Multiplier for effect strength and camera shake.
    var strength: Double {
        switch self {
        case .low: 0.8
        case .high: 1.25
        default: 1
        }
    }

    var label: String {
        switch self {
        case .low: "Gentle"
        case .medium: "Medium"
        case .high: "Intense"
        default: rawValue.readableLabel
        }
    }
}

/// A look layered over the motion. `FrameComposer` draws the ones listed here.
struct Effect: Hashable, Sendable, Codable, ExpressibleByStringLiteral {
    let rawValue: String

    init(_ rawValue: String) { self.rawValue = rawValue }
    init(stringLiteral value: String) { rawValue = value }
    init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    // Light
    static let gradualLight: Effect = "gradual_light"
    static let warmFlare: Effect = "warm_flare"
    static let lensGlow: Effect = "lens_glow"
    static let lightBloom: Effect = "light_bloom"
    static let lightLeak: Effect = "light_leak"
    static let centerLight: Effect = "center_light"
    static let shine: Effect = "shine"
    // Color and exposure
    static let warmGrade: Effect = "warm_grade"
    static let coolGrade: Effect = "cool_grade"
    static let fadedFilm: Effect = "faded_film"
    static let colorLift: Effect = "color_lift"
    static let brightnessLift: Effect = "brightness_lift"
    static let clarity: Effect = "clarity"
    // Texture and shade
    static let subtleGrain: Effect = "subtle_grain"
    static let filmGrain: Effect = "film_grain"
    static let softVignette: Effect = "soft_vignette"
    static let edgeDarken: Effect = "edge_darken"
    // Particles
    static let floatingParticles: Effect = "floating_particles"
    static let particleDrift: Effect = "particle_drift"
    static let parallax: Effect = "parallax"
    static let depthParallax: Effect = "depth_parallax"
    static let starOverlay: Effect = "star_overlay"
    static let rippleRings: Effect = "ripple_rings"
    static let particleRings: Effect = "particle_rings"
    // Time
    static let motionBlur: Effect = "motion_blur"
    static let softFade: Effect = "soft_fade"
    static let flash: Effect = "flash"
    static let dropFlash: Effect = "drop_flash"

    /// Name for the detail screen.
    var label: String {
        switch self {
        case .gradualLight: "Light reveal"
        case .centerLight: "Spotlight"
        case .coolGrade: "Moonlight grade"
        case .starOverlay: "Falling stars"
        case .flash: "Strobe flash"
        case .dropFlash: "Flash on the drop"
        default: rawValue.readableLabel
        }
    }
}

/// A video model the backend can route a template to.
struct Provider: Hashable, Sendable, Codable, ExpressibleByStringLiteral {
    let rawValue: String

    init(_ rawValue: String) { self.rawValue = rawValue }
    init(stringLiteral value: String) { rawValue = value }
    init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    static let kling: Provider = "kling"
    static let seedance: Provider = "seedance"
    static let onDevice: Provider = "on_device"

    var label: String {
        switch self {
        case .kling: "Kling"
        case .seedance: "Seedance"
        case .onDevice: "On-device"
        default: rawValue.readableLabel
        }
    }
}

extension String {
    /// "warm_flare" → "Warm flare".
    var readableLabel: String {
        let spaced = replacingOccurrences(of: "_", with: " ")
        return spaced.prefix(1).uppercased() + spaced.dropFirst()
    }
}
