import SwiftUI

// MARK: - Colors

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

extension Color {
    /// Green for a finished save, behind white text (5:1).
    static let savedFill = Color(hex: 0x15803D)
}

extension MotionTemplate {
    var colors: [Color] { palette.map { Color(hex: $0.rgb) } }
    var accent: Color { Color(hex: palette[safe: 1]?.rgb ?? 0xFF3B5C) }
    var gradient: LinearGradient {
        LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

// MARK: - Surfaces

/// One corner radius per size of surface, so cards look alike across screens.
enum Radius {
    /// Grid thumbnails and grouped cards.
    static let card: CGFloat = 16
    /// The large pictures: the featured template and the template preview.
    static let hero: CGFloat = 24
    /// Buttons, chips and choices.
    static let control: CGFloat = 12
}

extension View {
    /// A flat grouped card: the same fill, padding and corner everywhere, in light and dark.
    func cardSurface(padding: CGFloat = 16) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .strokeBorder(Color.hairline, lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
    }
}

// MARK: - Buttons

/// Full-width, 52pt call-to-action in solid brass.
struct PrimaryButton: View {
    let title: String
    var systemImage: String?
    var isLoading = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if isLoading {
                    ProgressView().tint(Color.onBrand)
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(.body.weight(.bold))
                }
                Text(title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(Color.onBrand)
            .background(Color.brandFill, in: .rect(cornerRadius: Radius.control))
            .contentShape(.rect(cornerRadius: Radius.control))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(isLoading)
    }
}

/// Springy press-down scale used on cards and buttons.
struct PressableButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.92 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

// MARK: - Badges

struct TagBadge: View {
    enum Kind {
        case trending, new, earlyAccess, pro

        var title: String {
            switch self {
            case .trending: "TRENDING"
            case .new: "NEW"
            case .earlyAccess: "EARLY ACCESS"
            case .pro: "PRO"
            }
        }

        var symbol: String {
            switch self {
            case .trending: "flame.fill"
            case .new: "sparkle"
            case .earlyAccess: "lock.fill"
            case .pro: "crown.fill"
            }
        }
    }

    let kind: Kind

    /// Opaque fills, so badges read the same on photos, light pages and dark pages.
    var body: some View {
        Label(kind.title, systemImage: kind.symbol)
            .font(.caption2.weight(.heavy))
            .tracking(0.4)
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .foregroundStyle(kind == .trending ? Color.onBrand : .white)
            .background(kind == .trending ? Color.brandFill : Color.black.opacity(0.72), in: .rect(cornerRadius: 7))
            // Badges sit on fixed-width cards; let them grow, but not past the card.
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

/// A small lock on a template the user can see but not use until they subscribe.
struct ProLockChip: View {
    var body: some View {
        Image(systemName: "lock.fill")
            .font(.subheadline.weight(.heavy))
            .foregroundStyle(.white)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .frame(width: 36, height: 36)
            .background(Color.black.opacity(0.72), in: Circle())
            // A thin light ring and a soft shadow keep the lock readable on bright artwork too.
            .overlay(Circle().strokeBorder(.white.opacity(0.35), lineWidth: 1))
            .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
            .accessibilityHidden(true)
    }
}

extension MotionTemplate {
    /// The single most important badge for a card.
    var primaryBadge: TagBadge.Kind? {
        if isEarlyAccess { return .earlyAccess }
        if isTrending { return .trending }
        if isNew { return .new }
        return nil
    }
}

// MARK: - Countdown

/// "Refreshes in 2d 04:12:09" countdown to the drop the catalog announces.
struct RefreshCountdown: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = max(0, TemplateCatalog.nextRefresh(after: context.date)?.timeIntervalSince(context.date) ?? 0)
            Text(Self.format(remaining))
                .monospacedDigit()
                .contentTransition(.numericText(countsDown: true))
        }
    }

    static func format(_ interval: TimeInterval) -> String {
        let total = Int(interval)
        let days = total / 86_400
        let h = (total % 86_400) / 3600, m = (total % 3600) / 60, s = total % 60
        let clock = String(format: "%02d:%02d:%02d", h, m, s)
        return days > 0 ? "\(days)d \(clock)" : clock
    }
}

// MARK: - Zoom navigation transition (iOS 18+, graceful no-op on iOS 17)

extension View {
    @ViewBuilder
    func zoomSource(id: some Hashable, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            matchedTransitionSource(id: id, in: namespace)
        } else {
            self
        }
    }

    @ViewBuilder
    func zoomDestination(id: some Hashable, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            self
        }
    }
}
