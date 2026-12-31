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
        ProFeature(symbol: "lock.open.fill", title: "Every template", detail: "Nothing is locked"),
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

/// The small links under a purchase button: the other plans, what was bought before, the terms and the privacy policy.
struct ProLinks: View {
    let flow: PurchaseFlow
    /// Set on a page that shows a single plan.
    var allPlans: (() -> Void)?
    /// Pro is back on.
    let onRestored: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) { actions; documents }
            // Larger text, or an iPhone SE: two short rows instead of names cut in half.
            VStack(spacing: 0) {
                HStack(spacing: 4) { actions }
                HStack(spacing: 4) { documents }
            }
            VStack(spacing: 4) { actions; documents }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(Color.muted)
    }

    @ViewBuilder private var actions: some View {
        Group {
            if let allPlans { Button(action: allPlans) { label("All plans") } }
            Button { Task { if await flow.restore() { onRestored() } } } label: {
                // The shorter word keeps the place of the longer one, so the rows below stay put.
                label("Restore Purchases").opacity(flow.isRestoring ? 0 : 1).overlay { if flow.isRestoring { Text("Restoring…") } }
            }
            .accessibilityLabel(flow.isRestoring ? "Restoring" : "Restore Purchases")
        }
        .buttonStyle(.plain)
        .disabled(flow.isBusy || flow.didBuy)
    }

    @ViewBuilder private var documents: some View {
        Link(destination: AppLinks.terms) { label("Terms") }
        Link(destination: AppLinks.privacy) { label("Privacy") }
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
