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
        case weeklyUses = "weekly_uses"
        case providerHints = "provider_hints"
        case creditCost = "credit_cost"
        case modelConfig = "model_config"
    }

    /// Clip length in seconds.
    var duration: Double { modelConfig.durationSeconds }

    var usesLabel: String {
        weeklyUses >= 1000
            ? String(format: "%.1fK", Double(weeklyUses) / 1000).replacingOccurrences(of: ".0K", with: "K")
            : "\(weeklyUses)"
    }
}

/// The built-in sample photo drawn for a template.
enum ArtworkStyle: String, Codable, Hashable, Sendable {
    /// Sky, sun and layered hills.
    case landscape
    /// A backlit head-and-shoulders silhouette, for templates made for faces.
    case portrait
}

/// An sRGB color, stored as "#RRGGBB".
struct HexColor: Codable, Hashable, Sendable {
    let rgb: UInt32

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
