import Foundation

/// When to show the first-month offer: right after a video turned out well, seldom, and only a few
/// times ever. It only remembers what it needs for that, on the device.
struct OfferAsk: Codable, Equatable {
    static let rest: TimeInterval = 14 * 86_400
    /// Someone who skipped it this often doesn't want it. The Pro page still has the offer.
    static let most = 3

    private(set) var timesShown = 0
    private var shown: Date?

    mutating func didShow(at now: Date = .now) {
        timesShown += 1
        shown = now
    }

    func isDue(at now: Date = .now) -> Bool {
        // A clock set back must not lock this for years, so only the distance counts.
        timesShown < Self.most && (shown.map { abs(now.timeIntervalSince($0)) >= Self.rest } ?? true)
    }
}
