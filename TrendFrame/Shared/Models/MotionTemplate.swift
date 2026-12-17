import Foundation

/// A trending motion template the user can apply to one photo.
///
/// Mirrors a row of a Supabase `templates` table (snake_case keys), so the bundled
/// `templates.json` can be swapped for a fetch later with no changes here. Kept free of
/// UIKit/SwiftUI types so the renderer can use it from any thread.
struct MotionTemplate: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let name: String
    /// Short, emotional subtitle under the name.
    let tagline: String
    /// The kind of photo it works best on, e.g. "Faces & groups".
    let bestFor: String
    /// Optional social-proof line, e.g. "Everyone's posting this". Keep it to one or two templates.
    let socialProof: String?
    /// Three sRGB colors: sky top, sky bottom, highlight. Drives the sample art and accents.
    let palette: [HexColor]
    /// Which built-in sample photo to draw for it.
    let artwork: ArtworkStyle
    let isTrending: Bool
    let isNew: Bool
    /// Early-access templates are Pro-only.
    let isEarlyAccess: Bool
    /// Free templates anyone can generate with (within the daily limit). Every other template is
    /// Pro-only: free users see it and its preview, and can't use it until they subscribe.
    let isFree: Bool
    /// Uses this week, for social proof on the cards.
    let weeklyUses: Int
    /// Cloud models that suit it, best first: a routing hint for the backend.
    let providerHints: [Provider]
    /// Credits one generation costs. Stored for the backend; the free tier still counts videos.
    let creditCost: Int
    /// How to animate it: the `model_config` JSONB column.
    let modelConfig: ModelConfig

    enum CodingKeys: String, CodingKey {
        case id, name, tagline, palette, artwork
        case bestFor = "best_for"
        case socialProof = "social_proof"
        case isTrending = "is_trending"
        case isNew = "is_new"
        case isEarlyAccess = "is_early_access"
        case isFree = "is_free"
        case weeklyUses = "weekly_uses"
        case providerHints = "provider_hints"
        case creditCost = "credit_cost"
        case modelConfig = "model_config"
    }

    /// Only TrendFrame Pro can generate with it: early access, and everything not marked free.
    var requiresPro: Bool { isEarlyAccess || !isFree }

    /// Clip length in seconds: what the preview loops over and the export runs for.
    var duration: Double { modelConfig.clipDuration }

    var usesLabel: String {
        weeklyUses >= 1000
            ? String(format: "%.1fK", Double(weeklyUses) / 1000).replacingOccurrences(of: ".0K", with: "K")
            : "\(weeklyUses)"
    }
}

extension MotionTemplate {
    /// `id`, `name` and `model_config` are required. Every other column falls back to a plain
    /// default (a new template with no uses yet, say), so the row still shows up.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        tagline = try c.decodeIfPresent(String.self, forKey: .tagline) ?? ""
        bestFor = try c.decodeIfPresent(String.self, forKey: .bestFor) ?? "Any photo"
        socialProof = try c.decodeIfPresent(String.self, forKey: .socialProof)
        // A missing or malformed palette only changes the sample art's colors.
        let colors = (try? c.decodeIfPresent([HexColor].self, forKey: .palette)) ?? []
        palette = colors.isEmpty ? HexColor.fallbackPalette : colors
        artwork = try c.decodeIfPresent(ArtworkStyle.self, forKey: .artwork) ?? .landscape
        isTrending = try c.decodeIfPresent(Bool.self, forKey: .isTrending) ?? false
        isNew = try c.decodeIfPresent(Bool.self, forKey: .isNew) ?? false
        isEarlyAccess = try c.decodeIfPresent(Bool.self, forKey: .isEarlyAccess) ?? false
        // A row that doesn't say it is free is a Pro template.
        isFree = try c.decodeIfPresent(Bool.self, forKey: .isFree) ?? false
        weeklyUses = try max(0, c.decodeIfPresent(Int.self, forKey: .weeklyUses) ?? 0)
        providerHints = try c.decodeIfPresent([Provider].self, forKey: .providerHints) ?? []
        creditCost = try max(1, c.decodeIfPresent(Int.self, forKey: .creditCost) ?? 1)
        modelConfig = try c.decode(ModelConfig.self, forKey: .modelConfig)
    }
}

/// The built-in sample photo drawn for a template.
enum ArtworkStyle: String, Codable, Hashable, Sendable {
    /// Sky, sun and layered hills.
    case landscape
    /// A backlit head-and-shoulders silhouette, for templates made for faces.
    case portrait
    /// A starry sky over layered hills with no sun, for templates that bring their own moon.
    case night

    /// A style this build can't draw yet (say "pet", from a newer server) uses the landscape,
    /// so the template still loads.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ArtworkStyle(rawValue: raw) ?? .landscape
    }
}

/// An sRGB color, stored as "#RRGGBB".
struct HexColor: Codable, Hashable, Sendable {
    let rgb: UInt32

    /// Night sky, brand pink, warm light: for a row that comes without a palette.
    static let fallbackPalette = [HexColor(0x1B1033), HexColor(0xFF3B5C), HexColor(0xFFD27A)]

    init(_ rgb: UInt32) { self.rgb = rgb }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        let digits = text.hasPrefix("#") ? String(text.dropFirst()) : text
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected #RRGGBB, got \(text)")
        }
        rgb = value
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(String(format: "#%06X", rgb))
    }
}
