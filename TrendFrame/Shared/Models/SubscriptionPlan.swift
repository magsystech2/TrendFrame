import Foundation

/// Paywall plans. Display-only for V1; swap for StoreKit `Product`s later
/// (keep the ids in sync with App Store Connect).
enum SubscriptionPlan: String, CaseIterable, Identifiable {
    case weekly
    case monthly
    case yearly

    var id: String { rawValue }
    /// Must match the product ids in App Store Connect (and in `TrendFrame.storekit` for local testing).
    var productID: String { "com.magsystech2.trendframe.pro.\(rawValue)" }

    var title: String {
        switch self {
        case .weekly: "Weekly"
        case .monthly: "Monthly"
        case .yearly: "Yearly"
        }
    }

    var price: String {
        switch self {
        case .weekly: "$2.49"
        case .monthly: "$4.99"
        case .yearly: "$24.99"
        }
    }

    var period: String {
        switch self {
        case .weekly: "week"
        case .monthly: "month"
        case .yearly: "year"
        }
    }

    /// Normalized price for comparison under the main price.
    var perWeekLabel: String {
        switch self {
        case .weekly: "$2.49 / week"
        case .monthly: "$1.15 / week"
        case .yearly: "$0.48 / week"
        }
    }

    /// The planned free trial, in days. Only the weekly plan has one: the plan most people start with,
    /// and the one a trial helps most. It must match the introductory offer in App Store Connect.
    /// The paywall shows the App Store product's real offer (`PurchaseStore.trialDays`) and uses
    /// this only before the products load.
    var trialDays: Int? {
        self == .weekly ? 3 : nil
    }

    /// The planned first month of the monthly plan: 85% off. It must match the introductory offer in
    /// App Store Connect, and like `trialDays` it only shows in debug builds without App Store products.
    static let plannedFirstMonth = "$0.69"
}
