import Foundation

/// Paywall plans. Display-only for V1; swap for StoreKit `Product`s later
/// (keep the ids in sync with App Store Connect).
enum SubscriptionPlan: String, CaseIterable, Identifiable {
    case weekly
    case monthly
    case yearly

    var id: String { rawValue }
    var productID: String { "com.example.trendframe.pro.\(rawValue)" }

    var title: String {
        switch self {
        case .weekly: "Weekly"
        case .monthly: "Monthly"
        case .yearly: "Yearly"
        }
    }

    var price: String {
        switch self {
        case .weekly: "$2.99"
        case .monthly: "$9.99"
        case .yearly: "$49.99"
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
        case .weekly: "$2.99 / week"
        case .monthly: "$2.31 / week"
        case .yearly: "$0.96 / week"
        }
    }

    /// Yearly vs paying monthly for 12 months ($119.88).
    var badge: String? {
        self == .yearly ? "BEST VALUE · SAVE 58%" : nil
    }
}
