import SwiftUI

/// Pro's first month for less, now and then after a video was saved or shared (`OfferPrompt`).
/// What is charged today and what every month after that costs are the same size, right above the button.
struct OfferView: View {
    let month: FirstMonth
    /// The video that was just saved or shared.
    var picture: UIImage?

    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var flow = PurchaseFlow()
    @State private var height: CGFloat = 640
    @State private var showPlans = false

    private let renewal = Calendar.current.date(byAdding: .month, value: 1, to: .now) ?? .now
    /// An iPhone SE has less room for the pictures.
    private let isShort = UIApplication.shared.connectedScenes.contains { ($0 as? UIWindowScene).map { $0.screen.bounds.height < 700 } == true }

    var body: some View {
        ScrollView {
            VStack(spacing: isShort ? 12 : 18) {
                if showsPictures { pictures }
                headline
                ProFeatureGrid(features: Array(ProFeature.all.prefix(4)))
                prices
                actions
            }
            .padding(.horizontal, 22)
            // Without the pictures the first line is as wide as the page, so it starts below the X.
            .padding(.top, !showsPictures ? 46 : isShort ? 22 : 30)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicatorsFlash(onAppear: typeSize.isAccessibilitySize)
        .background(Color.paper.ignoresSafeArea())
        .overlay(alignment: .topTrailing) { ProCloseButton(isDisabled: flow.isBuying) { dismiss() } }
        .presentationDetents([.height(height)])
        // A purchase in flight can't be abandoned by swiping the page away.
        .interactiveDismissDisabled(flow.isBuying)
        .reports(flow, haptics: app.hapticsEnabled)
        .sheet(isPresented: $showPlans, onDismiss: {
            // The offer went to another plan meanwhile.
            if PurchaseStore.shared.firstMonth(of: .monthly) == nil { dismiss() }
        }) { PaywallView(selecting: .monthly) { dismiss() }.environment(app) }
        // Pro can also arrive from an approval or another device while this is open. When the page with all
        // plans is on top, it says when.
        .onChange(of: app.isPro) { _, isPro in
            if isPro && !flow.isBusy && !showPlans { dismiss() }
        }
    }

    /// Larger text needs their room.
    private var showsPictures: Bool { !typeSize.isAccessibilitySize && (!isShort || typeSize <= .large) }

    /// The person's own video between two templates that Pro adds.
    private var pictures: some View {
        let tall: CGFloat = isShort ? 92 : 136, own = picture.map { Image(uiImage: $0) }
        let posters = TemplateCatalog.all.filter(\.requiresPro).prefix(own == nil ? 3 : 2).map { ArtworkCache.poster(for: $0) }
        return HStack(spacing: -tall * 0.1) {
            if let first = posters.first { print(first, tall * 0.8).rotationEffect(.degrees(-7)) }
            if let middle = own ?? posters.dropFirst(2).first { print(middle, tall, shape: picture?.size).zIndex(1) }
            if posters.count > 1 { print(posters[1], tall * 0.8).rotationEffect(.degrees(7)) }
        }
        .frame(height: tall)
        .accessibilityHidden(true)
    }

    private func print(_ image: Image, _ tall: CGFloat, shape: CGSize? = nil) -> some View {
        // A wide video stays whole. It gets the width of a tall one and a half.
        let ratio = shape.map { $0.width / max(1, $0.height) } ?? 9 / 16, wide = min(tall * ratio, tall * 1.2)
        return image
            .resizable()
            .scaledToFill()
            .frame(width: wide, height: wide / ratio)
            .clipShape(.rect(cornerRadius: Radius.control))
            .overlay { RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Color.paper, lineWidth: 3) }
            .shadow(color: .black.opacity(0.18), radius: 8, y: 4)
    }

    private var headline: some View {
        VStack(spacing: 4) {
            Text("\(month.percent)% off your first month")
                .font(.display(.title2, .semibold))
                .accessibilityAddTraits(.isHeader)
            Text(picture == nil ? "Make every video without limits." : "Your video is saved. Make more without limits.")
                .font(.subheadline)
                .foregroundStyle(Color.muted)
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(Color.ink)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var prices: some View {
        VStack(spacing: 0) {
            price("Today", "First month of TrendFrame Pro", month.price)
            Rectangle().fill(Color.hairline).frame(height: 0.75)
            price("From \(renewal.formatted(.dateTime.month(.abbreviated).day()))", "Every month until you cancel", month.then)
        }
        .padding(.horizontal, 16)
        .background(Color.surface, in: .rect(cornerRadius: Radius.card))
        .overlay { RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Color.hairline, lineWidth: 0.75) }
    }

    private func price(_ when: String, _ what: String, _ amount: String) -> some View {
        let large = typeSize.isAccessibilitySize
        let line = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
        return line {
            VStack(alignment: .leading, spacing: 1) {
                Text(when).font(.headline)
                Text(what).font(.subheadline).foregroundStyle(Color.muted)
            }
            if !large { Spacer(minLength: 0) }
            Text(amount).font(.display(.title, .semibold))
        }
        .foregroundStyle(Color.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, isShort ? 9 : 11)
        .accessibilityElement(children: .combine)
    }

    private var actions: some View {
        VStack(spacing: 0) {
            PrimaryButton(
                title: flow.didBuy ? "You're Pro!" : PurchaseStore.shared.ctaTitle(for: .monthly, month),
                systemImage: flow.didBuy ? "checkmark" : nil,
                isLoading: flow.isBuying && !flow.didBuy
            ) {
                Task { if await flow.buy(.monthly) { dismiss() } }
            }
            .disabled(flow.didBuy || flow.isRestoring)
            Text(note)
                .font(.caption2)
                .foregroundStyle(Color.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            Button("Not now") { dismiss() }
                .buttonStyle(.plain)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.ink)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
                .disabled(flow.isBuying || flow.didBuy)
            ProLinks(flow: flow, allPlans: { showPlans = true }) { dismiss() }
        }
    }

    private var note: String {
        let text = "Auto-renews until you cancel. Manage or cancel in your Apple Account settings."
        #if DEBUG
        if PurchaseStore.shared.products.isEmpty { return text + " Demo build: no charge." }
        #endif
        return text
    }
}

#Preview {
    Color.paper.sheet(isPresented: .constant(true)) {
        OfferView(month: SubscriptionPlan.monthly.firstMonth!).environment(AppModel())
    }
}
