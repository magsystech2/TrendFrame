import Foundation

/// A trending motion template the user can apply to one photo.
///
/// Kept free of UIKit/SwiftUI types so it can be decoded straight from a backend
/// (e.g. a Supabase `templates` table) later on.
struct MotionTemplate: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let name: String
    let tagline: String
    let motion: MotionStyle
    /// Three sRGB hex colors: sky top, sky bottom, highlight. Drives thumbnails and the progress screen.
    let palette: [UInt32]
    let isTrending: Bool
    let isNew: Bool
    /// Early-access templates are Pro-only.
    let isEarlyAccess: Bool
    /// Clip length in seconds.
    let duration: Double
    /// Uses this week, for social proof on the cards.
    let weeklyUses: Int

    var usesLabel: String {
        weeklyUses >= 1000
            ? String(format: "%.1fK", Double(weeklyUses) / 1000).replacingOccurrences(of: ".0K", with: "K")
            : "\(weeklyUses)"
    }
}
