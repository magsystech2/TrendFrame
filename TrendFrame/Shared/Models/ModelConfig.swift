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
    /// Beat-based motion with a `bpm` runs a whole number of beats instead (see `clipDuration`).
    var durationSeconds: Double
    var camera: Camera
    /// Scales how strong the effects (and shake-style motion) are.
    var intensity: Intensity
    /// Looks layered over the motion. Names this build doesn't know are skipped.
    var effects: [Effect]
    /// Pulses land on a beat grid at `bpm`, ready to line up with a trending sound.
    var beatSync: Bool
    /// Tempo for beat-based motion. Optional; 96 when missing. The clip holds
    /// round(duration_seconds × bpm / 60) beats, each exactly 60 / bpm seconds long.
    var bpm: Double?
    /// Queue hint for the backend. The mock pipeline doesn't use it.
    var priority: Bool
    /// The layered scene that draws this template (`SceneComposer`), instead of the camera move
    /// and effects. A name this build doesn't know plays the plain move, as older builds do.
    var scene: SceneType?
    /// The user's words, for the scenes that set type: the cover's word, the print's caption.
    var headline: String?

    enum CodingKeys: String, CodingKey {
        case motionType = "motion_type"
        case durationSeconds = "duration_seconds"
        case camera, intensity, effects
        case beatSync = "beat_sync"
        case bpm, priority, scene, headline
    }

    /// How long the clip really runs. Beat-based motion with a `bpm` plays a whole number of
    /// beats exactly on tempo, so a trending sound stays in sync to the last beat: that can make
    /// it slightly longer or shorter than `durationSeconds` (128 bpm over 5 s gives 11 beats,
    /// 5.16 s). Everything else runs for `durationSeconds`.
    var clipDuration: Double {
        guard motionType.isBeatBased, let bpm, bpm > 0 else { return durationSeconds }
        return Double(MotionEngine.beatCount(self)) * 60 / bpm
    }

    /// The camera move over the clip, on top of the automatic 9:16 crop.
    struct Camera: Codable, Hashable, Sendable {
        /// Zoom at the first and last frame (1 = the plain 9:16 crop). Pulse motions use them
        /// as the resting and peak zoom; `in_out_scale` peaks mid-clip. A pan, or a zoom below
        /// 1, needs no extra zoom here: `MotionEngine` adds the least that keeps the photo's
        /// edge out of frame, the same on every frame.
        var zoomStart: Double = 1
        var zoomEnd: Double = 1
        /// How far the picture travels across the frame over the clip, as a fraction of the
        /// frame: +x moves it right, +y moves it up (the camera moves the opposite way, so a
        /// camera that pans left to right is a negative `pan_x`). `float` uses them as the
        /// size of its sway instead.
        var panX: Double = 0
        var panY: Double = 0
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

// MARK: - Lenient decoding
//
// A catalog row from the server may leave a key out or send null (a new template with no
// uses yet, a pan stored without `pan_y`). Only the keys a template can't be drawn without are
// required; the rest fall back to neutral defaults, so the row still shows up. The decoders
// live in extensions to keep the memberwise initializers.

extension ModelConfig {
    /// `motion_type` and a positive `duration_seconds` are required; everything else has a default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        motionType = try c.decode(MotionType.self, forKey: .motionType)
        durationSeconds = try c.decode(Double.self, forKey: .durationSeconds)
        guard durationSeconds.isFinite, durationSeconds > 0 else {
            throw DecodingError.dataCorruptedError(forKey: .durationSeconds, in: c,
                                                   debugDescription: "duration_seconds must be positive")
        }
        camera = try c.decodeIfPresent(Camera.self, forKey: .camera) ?? Camera()
        intensity = try c.decodeIfPresent(Intensity.self, forKey: .intensity) ?? .medium
        effects = try c.decodeIfPresent([Effect].self, forKey: .effects) ?? []
        beatSync = try c.decodeIfPresent(Bool.self, forKey: .beatSync) ?? false
        bpm = try c.decodeIfPresent(Double.self, forKey: .bpm).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        priority = try c.decodeIfPresent(Bool.self, forKey: .priority) ?? false
        scene = try c.decodeIfPresent(SceneType.self, forKey: .scene)
        headline = try c.decodeIfPresent(String.self, forKey: .headline)
    }

    /// The scene, when this build can draw it.
    var knownScene: SceneType? { scene.flatMap { SceneType.known.contains($0) ? $0 : nil } }
}

extension ModelConfig.Camera {
    /// Every key is optional: no zoom is 1, no pan is 0. A zoom of 0 or less counts as 1.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func zoom(_ key: CodingKeys) throws -> Double {
            let value = try c.decodeIfPresent(Double.self, forKey: key) ?? 1
            return value.isFinite && value > 0 ? value : 1
        }
        zoomStart = try zoom(.zoomStart)
        zoomEnd = try zoom(.zoomEnd)
        panX = try c.decodeIfPresent(Double.self, forKey: .panX) ?? 0
        panY = try c.decodeIfPresent(Double.self, forKey: .panY) ?? 0
        rotationStart = try c.decodeIfPresent(Double.self, forKey: .rotationStart)
        rotationEnd = try c.decodeIfPresent(Double.self, forKey: .rotationEnd)
        orbitDegrees = try c.decodeIfPresent(Double.self, forKey: .orbitDegrees)
        orbitRadius = try c.decodeIfPresent(Double.self, forKey: .orbitRadius)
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

    /// The types this build animates. Any other plays as one eased move between the camera's
    /// start and end values, or a gentle push-in when those are all equal.
    static let known: Set<MotionType> = [
        .cinematicPushIn, .pushInGlow, .slowZoomOut, .horizontalPan, .upwardDrift, .downwardDrift,
        .lightReveal, .circularOrbit, .rhythmicPulse, .rhythmicZoom, .beatDrop, .inOutScale,
        .radialExpansion, .strobeZoom, .stepZoom, .handheld, .float, .spinIn, .dollyZoom,
    ]

    var isKnown: Bool { Self.known.contains(self) }

    /// Motion that lands on beats, so it runs a whole number of them at the config's `bpm`.
    var isBeatBased: Bool {
        [.rhythmicPulse, .rhythmicZoom, .beatDrop, .strobeZoom, .stepZoom].contains(self)
    }

    /// Motion that sets `MotionFrame.pulse`, which flashes and vignettes follow.
    var hasPulse: Bool { isBeatBased || self == .inOutScale || self == .radialExpansion }

    /// Short name for the detail screen's motion chip. Camera terms: `upward_drift` tilts the
    /// camera up, so the picture moves down (a negative `pan_y`).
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

/// A layered scene: what `SceneComposer` draws.
struct SceneType: Hashable, Sendable, Codable, ExpressibleByStringLiteral {
    let rawValue: String

    init(_ rawValue: String) { self.rawValue = rawValue }
    init(stringLiteral value: String) { rawValue = value }
    init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    static let depth: SceneType = "depth"
    static let orbit: SceneType = "orbit"
    static let dollyZoom: SceneType = "dolly_zoom"
    static let drop: SceneType = "drop"
    static let colorPop: SceneType = "color_pop"
    static let cover: SceneType = "cover"
    static let photobooth: SceneType = "photobooth"
    static let instantPrint: SceneType = "instant_print"
    static let superEight: SceneType = "super_eight"
    static let contactSheet: SceneType = "contact_sheet"
    static let flash: SceneType = "flash"

    static let known: Set<SceneType> = [
        .depth, .orbit, .dollyZoom, .drop, .colorPop, .cover, .photobooth, .instantPrint, .superEight, .contactSheet, .flash,
    ]

    /// Short name for the detail screen's motion chip.
    var label: String {
        switch self {
        case .depth: "3D movement"
        case .orbit: "3D orbit"
        case .dollyZoom: "Dolly zoom"
        case .drop: "Build and drop"
        case .colorPop: "Color pop"
        case .cover: "Word behind you"
        case .photobooth: "Photo strip"
        case .instantPrint: "Developing print"
        case .superEight: "Home movie film"
        case .contactSheet: "Contact sheet"
        case .flash: "Camera flash"
        default: rawValue.readableLabel
        }
    }

    /// The longest headline that still reads: a cover's word is as wide as the frame.
    var headlineLimit: Int { self == .cover ? 12 : 24 }

    /// The moment that shows the scene best, as a fraction of the clip: its thumbnail, and the
    /// still under Reduce Motion.
    var thumbnailTime: Double {
        switch self {
        case .photobooth, .contactSheet, .instantPrint: 0.86
        case .drop: 0.8
        default: 0.6
        }
    }

    /// What the user's words are for, or nil when the scene sets no type.
    var headlinePrompt: String? {
        switch self {
        case .cover: "Your word"
        case .instantPrint: "Caption (optional)"
        default: nil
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
    // Lens and scene
    static let focusPull: Effect = "focus_pull"
    static let moonRise: Effect = "moon_rise"
    static let softDistortion: Effect = "soft_distortion"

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
