import SwiftUI

/// Grid card: animated 9:16 thumbnail, badge, name and weekly uses.
struct TemplateCardView: View {
    let template: MotionTemplate
    @Environment(AppModel.self) private var app

    /// Seen but not usable until the user subscribes.
    private var isLocked: Bool { template.requiresPro && !app.isPro }

    /// Clip length for quick scanning, e.g. "6s".
    private var seconds: Int { Int(template.modelConfig.durationSeconds.rounded()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MotionPreview(image: ArtworkCache.image(for: template), config: template.modelConfig)
                .aspectRatio(9 / 16, contentMode: .fit)
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 70)
                }
                .overlay(alignment: .topLeading) {
                    if let badge = template.primaryBadge {
                        TagBadge(kind: badge).padding(10)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    // Early access has its own lock in the badge; every other Pro template gets this one.
                    if isLocked, template.primaryBadge != .earlyAccess { ProLockChip().padding(10) }
                }
                .overlay(alignment: .bottomLeading) {
                    Label(template.usesLabel, systemImage: "play.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(10)
                }
                .overlay(alignment: .bottomTrailing) {
                    Text("\(seconds)s")
                        .font(.caption2.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(10)
                }
                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                // A soft lift off the page; after the clip, so the shadow follows the rounded edge.
                .shadow(color: .black.opacity(0.16), radius: 12, y: 6)

            VStack(alignment: .leading, spacing: 2) {
                Text(template.name)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(template.tagline)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    /// Spoken label. It leads with the badge, so VoiceOver users hear what's trending,
    /// new, or Pro-only before opening a card.
    private var accessibilityText: String {
        let badge: String? = switch template.primaryBadge {
        case .earlyAccess: "Early access, Pro only"
        case .trending: "Trending"
        case .new: "New"
        case .pro, nil: nil
        }
        let lock = isLocked && template.primaryBadge != .earlyAccess ? "Locked, Pro only" : nil
        return [lock, badge, template.name, template.tagline, "\(seconds) seconds", "\(template.usesLabel) uses this week"]
            .compactMap { $0 }
            .joined(separator: ". ")
    }
}
