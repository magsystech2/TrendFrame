import SwiftUI

/// The first-month offer: a ticket that slides out of a card, with the price now, the price after,
/// and a way out that is as easy to tap as the way in. Every number is the App Store's.
struct OfferPopup: View {
    let offer: FirstMonthOffer
    let onClose: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var isIn = false
    @State private var ticketIsOut = false
    @State private var isPurchasing = false
    @State private var didPurchase = false
    @State private var isClosing = false
    @State private var problem: String?
    @AccessibilityFocusState private var titleIsFocused: Bool
    private let store = PurchaseStore.shared

    private static let samples = ["photobooth", "cover-story", "depth", "color-pop"]

    var body: some View {
        ZStack {
            Color.black.opacity(isIn ? 0.6 : 0).ignoresSafeArea()
                .accessibilityHidden(true)
            ViewThatFits(in: .vertical) {
                popup
                ScrollView { popup }.scrollIndicatorsFlash(onAppear: true)
            }
            .frame(maxWidth: 360)
            .padding(.horizontal, 28)
            .padding(.vertical, 12)
            .scaleEffect(isIn || reduceMotion ? 1 : 0.9)
            .opacity(isIn ? 1 : 0)
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { close() }
        .sensoryFeedback(.success, trigger: didPurchase) { _, done in done && app.hapticsEnabled }
        .popup { $0.alert("Purchase Problem", isPresented: Binding(
            get: { problem != nil },
            set: { if !$0 { problem = nil } }
        )) {
            Button("OK", role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: { Text(problem ?? "") } }
        // Pro can also arrive from an approval or another device while this is open.
        .onChange(of: app.isPro) { _, isPro in if isPro, !isPurchasing { close() } }
        .onAppear {
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.4, dampingFraction: 0.82)) { isIn = true }
            withAnimation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.72).delay(0.18)) { ticketIsOut = true }
            titleIsFocused = true
        }
    }

    private var popup: some View {
        VStack(spacing: 0) {
            ticket
                .padding(.horizontal, 20)
                .offset(y: ticketIsOut || reduceMotion ? 0 : 130)
                .zIndex(0)
            pocket.zIndex(1)
        }
        .clipShape(.rect(cornerRadius: Radius.hero))
    }

    private var ticket: some View {
        VStack(spacing: 6) {
            Label("TrendFrame Pro", systemImage: "crown.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.onBrand)
            Text(offer.price)
                .font(.system(size: 64, weight: .semibold, design: .serif))
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .foregroundStyle(Color.onBrand)
            Text("for your first month")
                .font(.headline)
                .foregroundStyle(Color.onBrand)
            Text("\(offer.percentOff)% OFF")
                .font(.caption.weight(.heavy))
                .tracking(0.6)
                .foregroundStyle(Color.brandFill)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.onBrand, in: .capsule)
                .padding(.top, 4)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 16)
        .padding(.top, 22)
        .padding(.bottom, 26)
        .frame(maxWidth: .infinity)
        .background(Color.brandFill, in: UnevenRoundedRectangle(topLeadingRadius: Radius.hero, topTrailingRadius: Radius.hero))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("TrendFrame Pro. \(offer.price) for your first month, \(offer.percentOff) percent off.")
        .accessibilityAddTraits(.isHeader)
        .accessibilityFocused($titleIsFocused)
    }

    private var pocket: some View {
        VStack(spacing: 14) {
            Text("Nice video! Keep going with Pro")
                .font(.display(.title3, .semibold))
                .foregroundStyle(Color.ink)
                .fixedSize(horizontal: false, vertical: true)
            if !typeSize.isAccessibilitySize { pictures }
            Text("Every template, unlimited videos, 4K and no watermark.")
                .font(.subheadline)
                .foregroundStyle(Color.muted)
                .fixedSize(horizontal: false, vertical: true)
            PrimaryButton(title: didPurchase ? "You're Pro!" : "Claim offer",
                          systemImage: didPurchase ? "checkmark" : nil, isLoading: isPurchasing) {
                Task { await claim() }
            }
            .disabled(didPurchase)
            Text(terms)
                .font(.caption)
                .foregroundStyle(Color.muted)
                .fixedSize(horizontal: false, vertical: true)
            Button { close() } label: {
                Text("Skip this deal")
                    .font(.headline)
                    .foregroundStyle(Color.ink)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(isPurchasing || didPurchase)
            HStack(spacing: 20) {
                Link("Terms", destination: AppLinks.terms).frame(minHeight: 44).contentShape(.rect)
                Link("Privacy", destination: AppLinks.privacy).frame(minHeight: 44).contentShape(.rect)
            }
            .font(.caption.weight(.medium))
            .tint(Color.muted)
            .padding(.top, -14)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 2)
        .frame(maxWidth: .infinity)
        .background(Color.paper, in: .rect(cornerRadius: Radius.hero))
    }

    private var pictures: some View {
        HStack(spacing: 8) {
            ForEach(Self.samples, id: \.self) { id in
                if let picture = UIImage(named: "tpl-\(id).jpg") {
                    Color.lift
                        .aspectRatio(0.8, contentMode: .fit)
                        .overlay { Image(uiImage: picture).resizable().scaledToFill() }
                        .clipShape(.rect(cornerRadius: Radius.control))
                }
            }
        }
        .accessibilityHidden(true)
    }

    /// The price after the first month is as easy to read as the offer: App Store review expects it.
    private var terms: String {
        var text = "\(store.billingLine(for: .monthly)) Manage or cancel in your Apple Account settings."
        #if DEBUG
        if store.products.isEmpty { text += " Demo build: no charge." }
        #endif
        return text
    }

    private func close() {
        guard !isPurchasing, !isClosing else { return }
        isClosing = true
        withAnimation(.easeIn(duration: 0.18)) { isIn = false } completion: { onClose() }
    }

    private func claim() async {
        guard !isPurchasing, !didPurchase else { return }
        isPurchasing = true
        do {
            switch try await store.purchase(.monthly) {
            case .purchased:
                didPurchase = true
                isPurchasing = false
                try? await Task.sleep(for: .seconds(0.8))
                close()
            case .pending:
                problem = "Your purchase is waiting for approval. TrendFrame Pro turns on as soon as it goes through."
            case .cancelled:
                break
            }
        } catch {
            problem = PurchaseStore.message(for: error)
        }
        isPurchasing = false
    }
}
