import SwiftUI

/// Grid card: animated 9:16 thumbnail with its badge, then the name and length.
struct TemplateCardView: View {
    let template: MotionTemplate
    /// Set where the words need more room than the picture.
    var pictureWidth: CGFloat?
    /// Beside cards with a line more of words. The first card sets the height of a lazy row, and the others would shrink their pictures to fit.
    var isBesideSets = false
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var textSize

    /// Seen but not usable until the user subscribes.
    private var isLocked: Bool { template.requiresPro && !app.isPro }

    /// Room for a second line, except with the largest text, where the words of every card differ.
    private var isTall: Bool { isBesideSets && !textSize.isAccessibilitySize }
    /// Clip length for quick scanning, e.g. "6s".
    private var seconds: Int { Int(template.modelConfig.durationSeconds.rounded()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TemplateSample(template: template)
                .aspectRatio(9 / 16, contentMode: .fit)
                .overlay(alignment: .top) {
                    // In one row, so a wide badge makes room for the lock on a small iPhone.
                    HStack(alignment: .top, spacing: 6) {
                        if let badge = template.primaryBadge { TagBadge(kind: badge).lineLimit(1).minimumScaleFactor(0.7) }
                        Spacer(minLength: 0)
                        // Early access has its own lock in the badge; every other Pro template gets this one.
                        if isLocked, template.primaryBadge != .earlyAccess { ProLockChip() }
                    }
                    .padding(10)
                }
                .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .frame(maxWidth: pictureWidth)

            VStack(alignment: .leading, spacing: 2) {
                Text(template.name)
                    .font(.display(.headline))
                    .foregroundStyle(.primary)
                Text(template.tagline)
                    .font(.caption)
                    .foregroundStyle(Color.muted)
                    .lineLimit(isTall ? 1 : nil)
                Text("\(seconds)s")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(Color.muted)
                    .lineLimit(isTall ? 2 : 1, reservesSpace: isTall)
            }
            .padding(.horizontal, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
        return [lock, badge, template.name, template.tagline, "\(seconds) seconds"]
            .compactMap { $0 }
            .joined(separator: ". ")
    }
}
