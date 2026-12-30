import Foundation
import Observation
import StoreKit

/// Real subscriptions with StoreKit 2: loads the plans, runs the purchase, restores, and keeps
/// `AppModel.isPro` in step with what the App Store says the person owns.
///
/// One shared instance, started once from `TrendFrameApp`. The paywall reads its prices and trial
/// from the App Store products, so what it shows is what will be charged. Debug builds fall back to a
/// demo purchase when no products load (no StoreKit file, no sandbox), so the Simulator flows still
/// work; release builds never do.
/// The monthly plan's cheaper first month, as the App Store has it for this Apple Account.
struct FirstMonthOffer: Equatable {
    let price: String
    /// Rounded down to a multiple of 5, so it never promises more than it gives.
    let percentOff: Int

    static func percentOff(_ price: Decimal, from regular: Decimal) -> Int {
        guard regular > 0, price < regular else { return 0 }
        let off = NSDecimalNumber(decimal: (1 - price / regular) * 100).doubleValue
        return Int(off / 5) * 5
    }
}

@MainActor
@Observable
final class PurchaseStore {
    static let shared = PurchaseStore()

    enum LoadState: Equatable { case idle, loading, loaded, failed }
    enum Outcome { case purchased, pending, cancelled }

    enum PurchaseError: LocalizedError {
        case unavailable, unverified

        var errorDescription: String? {
            switch self {
            case .unavailable: "TrendFrame Pro can't be reached right now. Check your connection and try again."
            case .unverified: "The App Store couldn't verify this purchase. Tap Restore Purchases, or check your subscriptions in Settings."
            }
        }
    }

    private(set) var loadState: LoadState = .idle
    private(set) var products: [SubscriptionPlan: Product] = [:]
    /// Plans whose introductory offer (free trial or cheaper first month) this Apple Account can still use.
    private var trialEligible: Set<SubscriptionPlan> = []

    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var updatesTask: Task<Void, Never>?

    private init() {}

    // MARK: Lifecycle

    /// Call once at launch: loads the plans, reads what is owned, and then listens for changes.
    func start(app: AppModel) {
        self.app = app
        guard updatesTask == nil else { return }
        // Renewals, refunds, Ask to Buy approvals and purchases made on another device arrive here.
        updatesTask = Task { [weak self] in
            for await update in Transaction.updates {
                if case .verified(let transaction) = update { await transaction.finish() }
                await self?.refreshEntitlements()
            }
        }
        Task {
            await loadProducts()
            await refreshEntitlements()
        }
    }

    // MARK: Products

    func loadProducts() async {
        guard loadState != .loading else { return }
        loadState = .loading
        do {
            let found = try await Product.products(for: SubscriptionPlan.allCases.map(\.productID))
            var map: [SubscriptionPlan: Product] = [:]
            for product in found {
                if let plan = SubscriptionPlan.allCases.first(where: { $0.productID == product.id }) {
                    map[plan] = product
                }
            }
            let eligible = await Self.trialEligible(in: map)
            products = map
            trialEligible = eligible
            loadState = map.isEmpty ? .failed : .loaded
        } catch {
            loadState = .failed
        }
    }

    private static func trialEligible(in products: [SubscriptionPlan: Product]) async -> Set<SubscriptionPlan> {
        var eligible: Set<SubscriptionPlan> = []
        for (plan, product) in products {
            if await product.subscription?.isEligibleForIntroOffer ?? false { eligible.insert(plan) }
        }
        return eligible
    }

    /// Still waiting for the App Store's first answer.
    var isLoadingPlans: Bool { products.isEmpty && (loadState == .idle || loadState == .loading) }

    /// Debug builds show the planned prices when no plans load. A release build shows no price or
    /// trial that the App Store hasn't confirmed.
    private static var showsPlannedOffers: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    /// Release builds can only buy what the App Store returned. Debug builds can always try
    /// (the demo purchase covers a missing StoreKit setup).
    var canPurchase: Bool {
        #if DEBUG
        true
        #else
        !products.isEmpty
        #endif
    }

    // MARK: What the paywall shows

    func price(for plan: SubscriptionPlan) -> String {
        products[plan]?.displayPrice ?? (Self.showsPlannedOffers ? plan.price : "–")
    }

    /// The price per week, so the plans can be compared at a glance.
    func perWeekLabel(for plan: SubscriptionPlan) -> String {
        guard let product = products[plan], let period = product.subscription?.subscriptionPeriod else {
            return Self.showsPlannedOffers ? plan.perWeekLabel : "Billed every \(plan.period)"
        }
        let perWeek = product.price / Self.weeks(in: period)
        return "\(product.priceFormatStyle.format(perWeek)) / week"
    }

    /// Free days before the first charge, only while this Apple Account can still use the offer.
    func trialDays(for plan: SubscriptionPlan) -> Int? {
        guard let product = products[plan] else { return Self.showsPlannedOffers ? plan.trialDays : nil }
        guard trialEligible.contains(plan),
              let offer = product.subscription?.introductoryOffer,
              offer.paymentMode == .freeTrial
        else { return nil }
        let unitDays: Int
        switch offer.period.unit {
        case .day: unitDays = 1
        case .week: unitDays = 7
        case .month: unitDays = 30
        case .year: unitDays = 365
        @unknown default: unitDays = 1
        }
        return unitDays * offer.period.value * offer.periodCount
    }

    /// The monthly plan's introductory offer: one month, paid, for less. Apple allows one
    /// introductory offer per person across all three plans, so the weekly trial uses it up too.
    var firstMonthOffer: FirstMonthOffer? {
        guard let product = products[.monthly] else {
            guard Self.showsPlannedOffers, products.isEmpty else { return nil }
            return FirstMonthOffer(price: SubscriptionPlan.plannedFirstMonth, percentOff: 85)
        }
        guard trialEligible.contains(.monthly),
              let intro = product.subscription?.introductoryOffer,
              intro.paymentMode != .freeTrial,
              intro.period.unit == .month, intro.period.value == 1, intro.periodCount == 1
        else { return nil }
        let percent = FirstMonthOffer.percentOff(intro.price, from: product.price)
        return percent > 0 ? FirstMonthOffer(price: intro.displayPrice, percentOff: percent) : nil
    }

    /// The offer, while there is someone to offer it to.
    var openOffer: FirstMonthOffer? { app?.isPro == false ? firstMonthOffer : nil }

    /// Yearly vs paying monthly for 12 months.
    var yearlySavingsPercent: Int {
        guard let yearly = products[.yearly]?.price, let monthly = products[.monthly]?.price, monthly > 0 else {
            return 58
        }
        let saved = (1 - yearly / (monthly * 12)) * 100
        return max(0, Int(Double(truncating: NSDecimalNumber(decimal: saved)).rounded()))
    }

    func badge(for plan: SubscriptionPlan) -> String? {
        switch plan {
        case .weekly:
            guard let days = trialDays(for: plan) else { return nil }
            return days == 1 ? "1 DAY FREE" : "\(days) DAYS FREE"
        case .monthly:
            return firstMonthOffer.map { "FIRST MONTH \($0.percentOff)% OFF" }
        case .yearly:
            guard products[plan] != nil || Self.showsPlannedOffers else { return "BEST VALUE" }
            return "BEST VALUE · SAVE \(yearlySavingsPercent)%"
        }
    }

    /// The line under the plan's name in the picker.
    func rowSubtitle(for plan: SubscriptionPlan) -> String {
        if let days = trialDays(for: plan) { return "\(days)-day free trial" }
        if plan == .monthly, let offer = firstMonthOffer { return "\(offer.price) for the first month" }
        return perWeekLabel(for: plan)
    }

    /// The main button: starts the trial when there is one, so the offer is never a surprise.
    func ctaTitle(for plan: SubscriptionPlan) -> String {
        if let days = trialDays(for: plan) { return "Start \(days)-day free trial" }
        if plan == .monthly, let offer = firstMonthOffer { return "Get the first month for \(offer.price)" }
        return "Continue with \(plan.title)"
    }

    /// What will be charged and when, shown right under the button. App Store review expects the
    /// price after a trial to be as clear as the trial itself.
    func billingLine(for plan: SubscriptionPlan) -> String {
        guard products[plan] != nil || Self.showsPlannedOffers else { return "Auto-renews until you cancel." }
        let renewal = "\(price(for: plan))/\(plan.period). Auto-renews until you cancel."
        if let days = trialDays(for: plan) {
            return "\(days) \(days == 1 ? "day" : "days") free, then \(renewal)"
        }
        if plan == .monthly, let offer = firstMonthOffer { return "\(offer.price) for the first month, then \(renewal)" }
        return renewal
    }

    private static func weeks(in period: Product.SubscriptionPeriod) -> Decimal {
        let value = Decimal(period.value)
        switch period.unit {
        case .day: return value / 7
        case .week: return value
        case .month: return value * Decimal(string: "4.345")!
        case .year: return value * Decimal(string: "52.143")!
        @unknown default: return value
        }
    }

    // MARK: Buying

    func purchase(_ plan: SubscriptionPlan) async throws -> Outcome {
        guard let product = products[plan] else {
            #if DEBUG
            // No StoreKit file or sandbox products here: pretend, so the Simulator flows still work.
            try await Task.sleep(nanoseconds: 1_200_000_000)
            app?.simulatesPro = true
            app?.exportQuality = .uhd4K
            return .purchased
            #else
            throw PurchaseError.unavailable
            #endif
        }
        switch try await product.purchase() {
        case .success(let verification):
            guard case .verified(let transaction) = verification else { throw PurchaseError.unverified }
            await refreshEntitlements()
            await transaction.finish()
            return .purchased
        case .pending:
            // Ask to Buy or a payment that needs another step: Pro turns on when it is approved.
            return .pending
        case .userCancelled:
            return .cancelled
        @unknown default:
            return .cancelled
        }
    }

    /// Asks the App Store to re-send what this Apple Account owns (it may ask to sign in).
    /// Returns whether Pro is on afterwards, or nil if the person closed the sign-in.
    func restore() async throws -> Bool? {
        do {
            try await AppStore.sync()
        } catch StoreKitError.userCancelled {
            return nil
        }
        await refreshEntitlements()
        return app?.isPro ?? false
    }

    /// What to tell the person when buying or restoring fails. StoreKit's own words are used when
    /// it wrote them for people; anything else is a raw system error.
    static func message(for error: Error) -> String {
        switch error {
        case let error as PurchaseError: return error.localizedDescription
        case let error as Product.PurchaseError: return error.localizedDescription
        case StoreKitError.networkError, is URLError:
            return "The App Store can't be reached right now. Check your connection and try again."
        default: return "That didn't go through. Please try again in a moment."
        }
    }

    // MARK: Entitlements

    /// Reads what is owned right now and tells the app. Safe to call often.
    ///
    /// `currentEntitlements` already leaves out what has expired. It keeps a subscription in its
    /// billing grace period, whose expiration date has passed, so that date isn't checked here.
    func refreshEntitlements() async {
        var active = false
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result,
                  SubscriptionPlan.allCases.contains(where: { $0.productID == transaction.productID }),
                  transaction.revocationDate == nil
            else { continue }
            active = true
        }
        app?.setSubscription(active: active)
        // A trial can be used up while the app stays open, so the offer is checked again too.
        trialEligible = await Self.trialEligible(in: products)
    }
}
