import StoreKit
import SwiftUI

/// TrendFrame Pro paywall. Prices, the free trial and purchases come from StoreKit 2 through
/// `PurchaseStore`. Debug builds without StoreKit products fall back to a demo purchase.
///
/// Layout: hero, a compact two-column benefit grid, then the plans, so every plan
/// (and the BEST VALUE highlight) is visible without scrolling, even on iPhone SE.
struct PaywallView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app

    /// Weekly with its free trial starts selected: the plan most people choose in this category.
    /// Yearly keeps the BEST VALUE tag at the top of the list.
    @State private var selected: SubscriptionPlan = .weekly
    @State private var isPurchasing = false
    @State private var isRestoring = false
    @State private var didPurchase = false
    @State private var restoreMessage: String?
    @State private var purchaseMessage: String?
    private let store = PurchaseStore.shared
    @Namespace private var selection

    private struct Feature: Identifiable {
        let symbol: String
        let title: String
        let detail: String
        var id: String { title }
    }

    private let features: [Feature] = [
        Feature(symbol: "infinity", title: "Unlimited videos", detail: "No more 3-a-day limit"),
        Feature(symbol: "4k.tv", title: "4K export", detail: "Crisp on every screen"),
        Feature(symbol: "drop.halffull", title: "No watermark", detail: "Your content, clean"),
        Feature(symbol: "lock.open.fill", title: "Every template", detail: "Unlock all, plus early access"),
        Feature(symbol: "checkmark.seal", title: "Cancel anytime", detail: "No commitment"),
    ]

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.height < 760

            ZStack(alignment: .topTrailing) {
                background

                ScrollView {
                    VStack(spacing: compact ? 20 : 26) {
                        hero(compact: compact)
                        featureGrid
                        planPicker
                        Text("Free plan: \(AppModel.freeDailyLimit) videos per day with watermark.")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, compact ? 36 : 52)
                    .padding(.bottom, 16)
                }
                .scrollIndicatorsFlash(onAppear: true)
                .safeAreaInset(edge: .bottom, spacing: 0) { purchaseBar }

                closeButton
            }
        }
        .preferredColorScheme(.dark)
        // A purchase in flight can't be abandoned by swiping the sheet away.
        .interactiveDismissDisabled(isPurchasing)
        .sensoryFeedback(.success, trigger: didPurchase) { _, purchased in purchased && app.hapticsEnabled }
        .alert("Nothing to Restore", isPresented: Binding(
            get: { restoreMessage != nil },
            set: { if !$0 { restoreMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(restoreMessage ?? "")
        }
        .alert("Purchase Problem", isPresented: Binding(
            get: { purchaseMessage != nil },
            set: { if !$0 { purchaseMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(purchaseMessage ?? "")
        }
        // Reload the plans if the first try failed (no connection at launch, for example).
        .task { if store.loadState != .loaded { await store.loadProducts() } }
    }

    // MARK: Sections

    private var background: some View {
        ZStack {
            Color.black
            RadialGradient(colors: [Color.brandFill.opacity(0.55), .clear], center: .top, startRadius: 0, endRadius: 420)
            RadialGradient(colors: [Color(hex: 0x7B2CBF).opacity(0.35), .clear], center: .bottomLeading, startRadius: 0, endRadius: 500)
        }
        .ignoresSafeArea()
    }

    private var closeButton: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 32, height: 32)
                .background(.white.opacity(0.14), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .disabled(isPurchasing)
        .padding(.trailing, 12)
        .padding(.top, 8)
        .accessibilityLabel("Close")
    }

    private func hero(compact: Bool) -> some View {
        VStack(spacing: compact ? 8 : 12) {
            if !compact {
                Image(systemName: "crown.fill")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 66, height: 66)
                    .background(Color.brandFill.gradient, in: RoundedRectangle(cornerRadius: 19, style: .continuous))
                    .shadow(color: Color.brandFill.opacity(0.6), radius: 24, y: 10)
                    .accessibilityHidden(true)
            }
            Text("TrendFrame Pro")
                .font(.system(compact ? .title : .largeTitle, weight: .heavy))
                .fontWidth(.expanded)
                .minimumScaleFactor(0.8)
                .lineLimit(1)
            Text("Post every trend the day it drops.")
                .font(.headline)
                .foregroundStyle(.white.opacity(0.7))
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(.white)
    }

    private var featureGrid: some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 12, alignment: .leading),
                      GridItem(.flexible(), spacing: 12, alignment: .leading)],
            alignment: .leading,
            spacing: 12
        ) {
            ForEach(features) { feature in
                HStack(spacing: 10) {
                    Image(systemName: feature.symbol)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.brandOnDark)
                        .frame(width: 32, height: 32)
                        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    Text(feature.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(feature.title). \(feature.detail)")
            }
        }
    }

    private var planPicker: some View {
        VStack(spacing: 10) {
            ForEach(SubscriptionPlan.allCases.reversed()) { plan in
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { selected = plan }
                } label: {
                    planRow(plan)
                }
                .buttonStyle(PressableButtonStyle(scale: 0.98))
                .disabled(isPurchasing || didPurchase)
                .accessibilityAddTraits(selected == plan ? .isSelected : [])
            }
        }
        .padding(.top, 6) // room for the BEST VALUE tag above the first row
        .sensoryFeedback(.selection, trigger: selected) { _, _ in app.hapticsEnabled }
    }

    private func planRow(_ plan: SubscriptionPlan) -> some View {
        let isSelected = plan == selected
        return HStack(spacing: 14) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title2)
                .foregroundStyle(isSelected ? Color.brandOnDark : .white.opacity(0.35))
            VStack(alignment: .leading, spacing: 2) {
                Text(plan.title).font(.headline)
                Text(store.rowSubtitle(for: plan)).font(.subheadline).foregroundStyle(.white.opacity(0.6))
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text(store.price(for: plan)).font(.title3.weight(.bold))
                Text("per \(plan.period)").font(.caption).foregroundStyle(.white.opacity(0.6))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .frame(minHeight: 66)
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(.white.opacity(isSelected ? 0.12 : 0.06))
        }
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.brandOnDark, lineWidth: 2)
                    .matchedGeometryEffect(id: "selection", in: selection)
            }
        }
        .overlay(alignment: .topTrailing) {
            if let badge = store.badge(for: plan) {
                Text(badge)
                    .font(.caption2.weight(.heavy))
                    .tracking(0.4)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.brandFill, in: Capsule())
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .offset(x: -14, y: -10)
            }
        }
    }

    private var purchaseBar: some View {
        VStack(spacing: 8) {
            PrimaryButton(
                title: didPurchase ? "You're Pro!" : store.ctaTitle(for: selected),
                systemImage: didPurchase ? "checkmark" : nil,
                isLoading: isPurchasing
            ) {
                Task { await purchase() }
            }
            .disabled(didPurchase || isRestoring || !store.canPurchase)

            if !store.canPurchase, store.loadState == .idle || store.loadState == .loading {
                ProgressView("Loading plans…")
                    .font(.caption.weight(.semibold))
                    .tint(.white)
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(minHeight: 44)
            } else if !store.canPurchase {
                // A release build can only buy what the App Store returned: say so, and offer a retry.
                Button("Plans can't load right now. Tap to try again.") {
                    Task { await store.loadProducts() }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.brandOnDark)
                .frame(minHeight: 44)
            }

            Text(billingNote)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.55))
                .multilineTextAlignment(.center)

            HStack(spacing: 4) {
                footerButton(isRestoring ? "Restoring…" : "Restore Purchases") { Task { await restore() } }
                    .disabled(isPurchasing || isRestoring || didPurchase)
                footerLink("Terms", url: AppLinks.terms.absoluteString)
                footerLink("Privacy", url: AppLinks.privacy.absoluteString)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.white.opacity(0.7))
        }
        .padding(.horizontal, 22)
        .padding(.top, 28)
        .background {
            // Mostly opaque, so plan rows scrolling underneath never show through the text.
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0), location: 0),
                    .init(color: .black.opacity(0.92), location: 0.22),
                    .init(color: .black, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        }
    }

    private func footerButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .padding(.horizontal, 8)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func footerLink(_ title: String, url: String) -> some View {
        Link(destination: URL(string: url)!) {
            Text(title)
                .padding(.horizontal, 8)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
    }

    /// The small print under the button: the price after any trial, how it renews and how to stop it.
    private var billingNote: String {
        var text = "\(store.billingLine(for: selected)) Manage or cancel in your Apple Account settings."
        #if DEBUG
        if store.products.isEmpty { text += " Demo build: no charge." }
        #endif
        return text
    }

    // MARK: StoreKit

    @MainActor
    private func purchase() async {
        guard !isPurchasing else { return }
        isPurchasing = true
        defer { isPurchasing = false }
        do {
            switch try await store.purchase(selected) {
            case .purchased:
                // Pro pays for 4K: make it the default export (changeable in Settings).
                app.exportQuality = .uhd4K
                didPurchase = true
                try? await Task.sleep(nanoseconds: 800_000_000)
                dismiss()
            case .pending:
                purchaseMessage = "Your purchase is waiting for approval. TrendFrame Pro turns on as soon as it goes through."
            case .cancelled:
                break
            }
        } catch {
            purchaseMessage = error.localizedDescription
        }
    }

    @MainActor
    private func restore() async {
        guard !isRestoring else { return }
        isRestoring = true
        defer { isRestoring = false }
        do {
            if try await store.restore() {
                dismiss()
            } else {
                restoreMessage = "No previous TrendFrame Pro purchase was found for this Apple Account."
            }
        } catch StoreKitError.userCancelled {
            // They closed Apple's sign-in: nothing went wrong, so say nothing.
        } catch {
            purchaseMessage = error.localizedDescription
        }
    }
}

#Preview {
    PaywallView()
        .environment(AppModel())
}
