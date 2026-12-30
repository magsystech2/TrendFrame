import SwiftUI

/// What Pro adds, as the Pro page and the first-month offer show it.
struct ProFeature: Identifiable {
    let symbol: String
    let title: String
    let detail: String
    var id: String { title }

    static let all = [
        ProFeature(symbol: "infinity", title: "Unlimited videos", detail: "No more 3-a-day limit"),
        ProFeature(symbol: "4k.tv", title: "4K export", detail: "Crisp on every screen"),
        ProFeature(symbol: "drop.halffull", title: "No watermark", detail: "Your content, clean"),
        ProFeature(symbol: "lock.open.fill", title: "Every template", detail: "Unlock all, plus early access"),
        ProFeature(symbol: "checkmark.seal", title: "Cancel anytime", detail: "No commitment"),
    ]
}

struct ProFeatureGrid: View {
    var features = ProFeature.all
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .leading), count: typeSize.isAccessibilitySize ? 1 : 2),
            alignment: .leading,
            spacing: 12
        ) {
            ForEach(features) { feature in
                HStack(spacing: 10) {
                    Image(systemName: feature.symbol)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.brass)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                        .frame(width: 32, height: 32)
                        .background(Color.lift, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    Text(feature.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.ink)
                        // On an iPhone SE "Unlimited videos" misses one line by a hair.
                        .lineLimit(typeSize <= .large ? 1 : nil)
                        .minimumScaleFactor(0.9)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(feature.title). \(feature.detail)")
            }
        }
    }
}

/// The small links under a purchase button: one action, then the terms and the privacy policy.
struct ProLinks: View {
    let title: String
    var isDisabled = false
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let row = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
        row {
            Button(action: action) { label(title) }.buttonStyle(.plain).disabled(isDisabled)
            Link(destination: AppLinks.terms) { label("Terms") }
            Link(destination: AppLinks.privacy) { label("Privacy") }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(Color.muted)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .padding(.horizontal, 8)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
    }
}

/// The X in the corner of a page about Pro.
struct ProCloseButton: View {
    var isDisabled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Color.muted)
                .frame(width: 32, height: 32)
                .background(Color.lift, in: Circle())
                // With the largest text, words scroll by underneath.
                .background(Color.paper, in: Circle())
                .opacity(isDisabled ? 0.4 : 1)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .disabled(isDisabled)
        .padding(.trailing, 12)
        .padding(.top, 8)
        .accessibilityLabel("Close")
    }
}
