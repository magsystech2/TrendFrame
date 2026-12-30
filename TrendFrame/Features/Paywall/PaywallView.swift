import StoreKit
import SwiftUI

/// TrendFrame Pro paywall. Prices, the free trial and purchases come from StoreKit 2 through
/// `PurchaseStore`. Debug builds without StoreKit products fall back to a demo purchase.
///
/// Layout: hero, a compact two-column benefit grid, the plans, then the purchase button. The roomy
/// version is used when it fits, a tighter one when it doesn't, and a scrolling one for the largest
/// text. Nothing is pinned over the plans, so the chosen one is never covered.
struct PaywallView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Weekly with its free trial starts selected: the plan most people choose in this category.
    /// Yearly keeps the BEST VALUE tag at the top of the list.
    @State private var selected: SubscriptionPlan
    @State private var flow = PurchaseFlow()
    @State private var isRestoring = false
    @State private var restoreMessage: String?
    private let store = PurchaseStore.shared
    @Namespace private var selection

    /// Closes this page once Pro is on. The offer's page passes its own, so that both go at once.
    private let onPro: (() -> Void)?

    init(selecting plan: SubscriptionPlan = .weekly, onPro: (() -> Void)? = nil) {
        _selected = State(initialValue: plan)
        self.onPro = onPro
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            background

            ViewThatFits(in: .vertical) {
                page(compact: false)
                page(compact: true)
                ScrollView { page(compact: true) }
                    .scrollIndicatorsFlash(onAppear: true)
            }

            ProCloseButton(isDisabled: flow.isBuying) { dismiss() }
        }
        // A purchase in flight can't be abandoned by swiping the sheet away.
        .interactiveDismissDisabled(flow.isBuying)
        .reports(flow, haptics: app.hapticsEnabled)
        .popup { $0.alert("Nothing to Restore", isPresented: Binding(
            get: { restoreMessage != nil },
            set: { if !$0 { restoreMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: {
            Text(restoreMessage ?? "")
        } }
        // Pro can also arrive from an approval or another device while this is open.
        .onChange(of: app.isPro) { _, isPro in
            if isPro && !flow.isBuying && !isRestoring { finish() }
        }
        // Reload the plans if the first try failed (no connection at launch, for example).
        .task { if store.loadState != .loaded { await store.loadProducts() } }
    }

    // MARK: Sections

    private func page(compact: Bool) -> some View {
        VStack(spacing: compact ? 12 : 15) {
            hero(compact: compact)
            ProFeatureGrid()
            planPicker
            Text("Free plan: \(AppModel.freeDailyLimit) videos per day with watermark.")
                .font(.footnote)
                .foregroundStyle(Color.muted)
                .multilineTextAlignment(.center)
            Spacer(minLength: 0)
            purchaseBar
        }
        .padding(.horizontal, 22)
        .padding(.top, typeSize.isAccessibilitySize ? 52 : compact ? 14 : 28)
    }

    private var background: some View { Color.paper.ignoresSafeArea() }

    private func hero(compact: Bool) -> some View {
        VStack(spacing: compact ? 8 : 12) {
            if !compact {
                Image(systemName: "crown.fill")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(Color.onBrand)
                    .frame(width: 66, height: 66)
                    .background(Color.brandFill, in: .rect(cornerRadius: 16))
                    .accessibilityHidden(true)
            }
            Text("TrendFrame Pro")
                .font(.display(compact ? .title : .largeTitle))
                .minimumScaleFactor(0.8)
                .lineLimit(1)
            Text("Make as many videos as you like.")
                .font(.headline)
                .foregroundStyle(Color.muted)
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(Color.ink)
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
                .disabled(flow.isBuying || flow.didBuy)
                .accessibilityAddTraits(selected == plan ? .isSelected : [])
            }
        }
        .padding(.top, 6) // room for the BEST VALUE tag above the first row
        .sensoryFeedback(.selection, trigger: selected) { _, _ in app.hapticsEnabled }
    }

    private func planRow(_ plan: SubscriptionPlan) -> some View {
        let isSelected = plan == selected
        let large = typeSize.isAccessibilitySize
        let line = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 14))
        return HStack(spacing: 14) {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title2)
                .foregroundStyle(isSelected ? Color.brass : Color.muted)
            line {
            VStack(alignment: .leading, spacing: 2) {
                Text(plan.title).font(.headline)
                Text(store.rowSubtitle(for: plan)).font(.subheadline).foregroundStyle(Color.muted)
            }
            if !large { Spacer() }
            VStack(alignment: large ? .leading : .trailing, spacing: 1) {
                Text(store.price(for: plan)).font(.display(.title3, .semibold))
                Text("per \(plan.period)").font(.caption).foregroundStyle(Color.muted)
            }
            }
            if large { Spacer(minLength: 0) }
        }
        .foregroundStyle(Color.ink)
        .padding(.horizontal, 18)
        .padding(.bottom, 10)
        // Larger text needs more room, or the tag above the row touches the price.
        .padding(.top, typeSize >= .xxLarge ? 18 : 10)
        .frame(minHeight: 66)
        .background {
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .fill(isSelected ? Color.brassSoft : Color.surface)
                .overlay {
                    RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Color.hairline, lineWidth: 0.75)
                }
        }
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .strokeBorder(Color.brass, lineWidth: 2)
                    .matchedGeometryEffect(id: "selection", in: selection)
            }
        }
        .overlay(alignment: .topTrailing) {
            if let badge = store.badge(for: plan) {
                Text(badge)
                    .font(.caption2.weight(.heavy))
                    .tracking(0.4)
                    .foregroundStyle(Color.onBrand)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.brandFill, in: .rect(cornerRadius: 7))
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .offset(x: -14, y: -10)
            }
        }
    }

    private var purchaseBar: some View {
        VStack(spacing: 8) {
            PrimaryButton(
                title: flow.didBuy ? "You're Pro!" : store.ctaTitle(for: selected),
                systemImage: flow.didBuy ? "checkmark" : nil,
                isLoading: flow.isBuying && !flow.didBuy
            ) {
                Task { if await flow.buy(selected) { finish() } }
            }
            .disabled(flow.didBuy || isRestoring || !store.canPurchase)

            if store.isLoadingPlans && !store.canPurchase {
                ProgressView("Loading plans").font(.caption).frame(minHeight: 44)
            } else if !store.canPurchase {
                // A release build can only buy what the App Store returned: say so, and offer a retry.
                Button {
                    Task { await store.loadProducts() }
                } label: {
                    Text("Plans can't load right now. Tap to try again.")
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.brass)
            }

            Text(billingNote)
                .font(.caption2)
                .foregroundStyle(Color.muted)
                .multilineTextAlignment(.center)

            ProLinks(title: isRestoring ? "Restoring…" : "Restore Purchases", isDisabled: flow.isBuying || isRestoring || flow.didBuy) { Task { await restore() } }
        }
    }

    /// The small print under the button: the price after any offer, how it renews and how to stop it.
    private var billingNote: String {
        var text = "\(store.billingLine(for: selected)) Manage or cancel in your Apple Account settings."
        #if DEBUG
        if store.products.isEmpty { text += " Demo build: no charge." }
        #endif
        return text
    }

    // MARK: StoreKit

    private func finish() {
        if let onPro { onPro() } else { dismiss() }
    }

    @MainActor
    private func restore() async {
        guard !isRestoring else { return }
        isRestoring = true
        defer { isRestoring = false }
        do {
            guard let isPro = try await store.restore() else { return }
            if isPro {
                finish()
            } else {
                restoreMessage = "No previous TrendFrame Pro purchase was found for this Apple Account."
            }
        } catch StoreKitError.userCancelled {
            // They closed Apple's sign-in: nothing went wrong, so say nothing.
        } catch {
            flow.problem = PurchaseStore.message(for: error)
        }
    }
}

#Preview {
    PaywallView()
        .environment(AppModel())
}
