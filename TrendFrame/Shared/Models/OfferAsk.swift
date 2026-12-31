import Foundation

/// When to offer Pro's first month for less: once a video was saved or shared, seldom, and never soon
/// after something went wrong. It only remembers what it needs for that, on the device.
struct OfferAsk: Codable, Equatable {
    /// In all. Someone who said no this often doesn't want it.
    static let most = 3
    static let rest: TimeInterval = 30 * 86_400
    static let calm: TimeInterval = 86_400

    private var times = 0
    private var shown: Date?
    private var quiet: Date?

    mutating func didShow(at now: Date = .now) {
        times += 1
        shown = now
    }

    /// Something went wrong, or the app has just asked for a review.
    mutating func wait(from now: Date = .now) { quiet = now }

    func isDue(at now: Date = .now) -> Bool {
        // A clock set back must not lock this for years, so only the distance counts.
        func passed(_ time: TimeInterval, since then: Date?) -> Bool {
            then.map { abs(now.timeIntervalSince($0)) >= time } ?? true
        }
        return times < Self.most && passed(Self.rest, since: shown) && passed(Self.calm, since: quiet)
    }
}
