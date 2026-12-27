import SwiftUI

/// TrendFrame Pro paywall. Prices, the free trial and purchases come from StoreKit 2 through
/// `PurchaseStore`. Debug builds without StoreKit products fall back to a demo purchase.
///
/// Layout: hero, a compact two-column benefit grid, then the plans, so every plan
/// (and the BEST VALUE highlight) is visible without scrolling, even on iPhone SE.
struct PaywallView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize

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
                        // Pinned, the bar would cover the plans at the accessibility text sizes.
                        if typeSize.isAccessibilitySize { purchaseBar }
                        Text("Free plan: \(AppModel.freeDailyLimit) videos per day with watermark.")
                            .font(.footnote)
                            .foregroundStyle(Color.muted)
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, compact ? 36 : 52)
                    .padding(.bottom, 16)
                }
                .scrollIndicatorsFlash(onAppear: true)
                .safeAreaInset(edge: .bottom, spacing: 0) { if !typeSize.isAccessibilitySize { purchaseBar.padding(.horizontal, 22).background { barBackground } } }

                closeButton
            }
        }
        // A purchase in flight can't be abandoned by swiping the sheet away.
        .interactiveDismissDisabled(isPurchasing)
        .sensoryFeedback(.success, trigger: didPurchase) { _, purchased in purchased && app.hapticsEnabled }
        .popup { $0.alert("Nothing to Restore", isPresented: Binding(
            get: { restoreMessage != nil },
            set: { if !$0 { restoreMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: {
            Text(restoreMessage ?? "")
        } }
        .popup { $0.alert("Purchase Problem", isPresented: Binding(
            get: { purchaseMessage != nil },
            set: { if !$0 { purchaseMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: {
            Text(purchaseMessage ?? "")
        } }
        // Pro can also arrive from an approval or another device while this is open.
        .onChange(of: app.isPro) { _, isPro in
            if isPro && !isPurchasing && !isRestoring { dismiss() }
        }
        // Reload the plans if the first try failed (no connection at launch, for example).
        .task { if store.loadState != .loaded { await store.loadProducts() } }
    }

    // MARK: Sections

    private var background: some View { Color.paper.ignoresSafeArea() }

    private var closeButton: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Color.muted)
                .frame(width: 32, height: 32)
                .background(Color.lift, in: Circle())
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

    private var featureGrid: some View {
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
        .padding(.vertical, 10)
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
                title: didPurchase ? "You're Pro!" : store.ctaTitle(for: selected),
                systemImage: didPurchase ? "checkmark" : nil,
                isLoading: isPurchasing
            ) {
                Task { await purchase() }
            }
            .disabled(didPurchase || isRestoring || !store.canPurchase)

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

            let row = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
            row {
                footerButton(isRestoring ? "Restoring…" : "Restore Purchases") { Task { await restore() } }
                    .disabled(isPurchasing || isRestoring || didPurchase)
                footerLink("Terms", url: AppLinks.terms.absoluteString)
                footerLink("Privacy", url: AppLinks.privacy.absoluteString)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(Color.muted)
        }
        .padding(.top, typeSize.isAccessibilitySize ? 0 : 28)
    }

    /// Mostly opaque, so plan rows scrolling underneath never show through the text.
    private var barBackground: some View {
            LinearGradient(
                stops: [
                    .init(color: Color.paper.opacity(0), location: 0),
                    .init(color: Color.paper.opacity(0.95), location: 0.22),
                    .init(color: Color.paper, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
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
                didPurchase = true
                try? await Task.sleep(nanoseconds: 800_000_000)
                dismiss()
            case .pending:
                purchaseMessage = "Your purchase is waiting for approval. TrendFrame Pro turns on as soon as it goes through."
            case .cancelled:
                break
            }
        } catch {
            purchaseMessage = PurchaseStore.message(for: error)
        }
    }

    @MainActor
    private func restore() async {
        guard !isRestoring else { return }
        isRestoring = true
        defer { isRestoring = false }
        do {
            guard let isPro = try await store.restore() else { return }
            if isPro {
                dismiss()
            } else {
                restoreMessage = "No previous TrendFrame Pro purchase was found for this Apple Account."
            }
        } catch {
            purchaseMessage = PurchaseStore.message(for: error)
        }
    }
}

#Preview {
    PaywallView()
        .environment(AppModel())
}
