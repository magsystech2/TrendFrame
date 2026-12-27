import Foundation

/// Whether the AI tab shows the real studio. Off for launch: the studio is simulated (the prompt
/// picks a template and the phone renders it), which shouldn't be sold as AI. The tab shows a
/// Coming soon screen instead. Turn this on once a real Kling / Seedance backend exists.
enum AIStudioAvailability {
    static let isLive = false
}

// MARK: - Models

/// The cloud video models AI Studio can route to. Only the choice and its price are real for now:
/// generation is still simulated on this device (see `AIPromptMatcher`). When the backend exists,
/// `provider` is what goes in the request, the same value a template's `provider_hints` uses.
enum AIVideoModel: String, CaseIterable, Identifiable, Sendable {
    case kling, seedance

    var id: String { rawValue }

    var name: String {
        switch self {
        case .kling: "Kling"
        case .seedance: "Seedance"
        }
    }

    var tagline: String {
        switch self {
        case .kling: "Cinematic camera moves"
        case .seedance: "Rhythm and energy"
        }
    }

    var symbol: String {
        switch self {
        case .kling: "camera.aperture"
        case .seedance: "waveform"
        }
    }

    var provider: Provider {
        switch self {
        case .kling: .kling
        case .seedance: .seedance
        }
    }

    /// Credits one clip would cost on the backend. Shown for planning; Pro is unlimited today.
    var credits: Int {
        switch self {
        case .kling: 2
        case .seedance: 1
        }
    }
}

// MARK: - Prompt to motion

/// Stands in for the AI while there is no backend: reads the prompt for motion words and picks the
/// closest template from the library, whose `model_config` then drives the on-device renderer.
/// Pure and deterministic, so the same prompt always gives the same clip.
enum AIPromptMatcher {
    /// The prompt is capped so it stays a motion description, not an essay.
    static let maxPromptLength = 200

    struct Result: Equatable {
        let template: MotionTemplate
        /// The words and phrases in the prompt that chose it. Empty when nothing matched and a
        /// default was used.
        let hits: [String]

        static func == (a: Result, b: Result) -> Bool { a.template.id == b.template.id && a.hits == b.hits }
    }

    /// Words that point to each template, by template id. A phrase counts double a single word.
    private static let keywords: [String: [String]] = [
        "the-reveal": ["reveal", "uncover", "zoom out", "pull back", "wider", "show"],
        "beat-drop": ["beat", "drop", "music", "energy", "hype", "bass", "dance", "party"],
        "glow-up": ["glow", "glowing", "brighter", "transform", "makeover", "shine", "upgrade"],
        "memory-glow": ["memory", "memories", "nostalgic", "old", "family", "warm", "remember", "vintage", "childhood"],
        "heartbeat": ["heartbeat", "pulse", "alive", "pet", "dog", "cat", "love", "romantic"],
        "spotlight": ["spotlight", "focus", "highlight", "stage", "dramatic light"],
        "orbit": ["orbit", "circle", "around", "rotate", "360", "circling"],
        "drift": ["drift", "pan", "sideways", "landscape", "scenic", "left to right", "travel"],
        "slow-burn": ["cinematic", "slow", "push in", "movie", "film", "epic", "zoom in"],
        "golden-hour": ["golden hour", "sunset", "sunrise", "warm light", "flare", "sun"],
        "moonrise": ["moon", "night", "skyline", "city lights", "rise", "upward"],
        "pulse": ["rhythm", "club", "group", "friends", "pulse"],
        "breathe": ["breathe", "breathing", "calm", "peaceful", "quiet", "gentle", "relax", "soft"],
        "ripple": ["ripple", "water", "wave", "product", "expand"],
        "starfall": ["star", "stars", "falling", "sky", "dreamy", "galaxy", "sparkle"],
        "flashback": ["flashback", "throwback", "retro", "strobe", "90s", "2000s"],
        "beat-cut": ["outfit", "fit", "cut", "steps", "fashion", "ootd"],
        "handheld-35": ["handheld", "street", "candid", "35mm", "documentary", "shaky"],
        "dream-float": ["dream", "float", "floating", "ethereal", "cloud"],
        "spin-drop": ["spin", "twirl", "spinning"],
        "vertigo": ["vertigo", "dolly", "dramatic", "building", "architecture"],
    ]

    /// Used when the prompt has no motion words yet: a safe, good-looking choice for each model.
    private static let defaultIDs: [AIVideoModel: String] = [.kling: "slow-burn", .seedance: "beat-drop"]

    /// The closest template for `prompt` with `model`, or nil when the catalog is empty.
    static func match(prompt: String, model: AIVideoModel, catalog: [MotionTemplate] = TemplateCatalog.all) -> Result? {
        guard !catalog.isEmpty else { return nil }
        // " zoom out " style padding makes a keyword match whole words only ("old" is not in "gold").
        let padded = " " + normalized(prompt) + " "

        var best: (template: MotionTemplate, score: Double, hits: [String])?
        for template in catalog {
            let words = keywords[template.id] ?? []
            let hits = words.filter { padded.contains(" \($0) ") }
            guard !hits.isEmpty else { continue }
            var score = hits.reduce(0.0) { $0 + ($1.contains(" ") ? 2 : 1) }
            if template.providerHints.contains(model.provider) { score += 0.5 }
            // Strictly greater: the earlier template in the catalog wins a tie.
            if score > (best?.score ?? 0) { best = (template, score, hits) }
        }
        if let best { return Result(template: best.template, hits: best.hits) }

        let fallback = defaultIDs[model].flatMap { id in catalog.first { $0.id == id } } ?? catalog[0]
        return Result(template: fallback, hits: [])
    }

    /// Lowercase letters and digits separated by single spaces.
    private static func normalized(_ text: String) -> String {
        text.lowercased()
            .map { $0.isLetter || $0.isNumber ? $0 : " " }
            .split(separator: " ", omittingEmptySubsequences: true)
            .map { String($0) }
            .joined(separator: " ")
    }
}
