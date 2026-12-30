import Foundation

/// When to ask for an App Store review: once a few videos were saved or shared, seldom, and never soon
/// after something went wrong. It only remembers what it needs for that, on the device.
struct ReviewAsk: Codable, Equatable {
    /// Different clips, so saving one again and again counts once.
    static let enough = 3
    static let rest: TimeInterval = 120 * 86_400
    static let calm: TimeInterval = 86_400

    private var saved: Set<UUID> = []
    private var asked: Date?
    private var trouble: Date?

    mutating func savedWell(_ clipID: UUID) {
        if saved.count < Self.enough { saved.insert(clipID) }
    }

    mutating func wentWrong(at now: Date = .now) { trouble = now }

    mutating func didAsk(at now: Date = .now) {
        asked = now
        saved = []
    }

    func isDue(at now: Date = .now) -> Bool {
        // A clock set back must not lock this for years, so only the distance counts.
        func passed(_ time: TimeInterval, since then: Date?) -> Bool {
            then.map { abs(now.timeIntervalSince($0)) >= time } ?? true
        }
        return saved.count >= Self.enough && passed(Self.rest, since: asked) && passed(Self.calm, since: trouble)
    }
}
