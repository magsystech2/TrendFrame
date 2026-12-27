import Foundation
import OSLog
import os

/// The template catalog. The app ships with `templates.json` bundled inside it. When the phone is
/// online, `CatalogStore` downloads the hosted `catalog/templates.json` (same rows, the shape of a
/// Supabase `templates` table with `model_config` as JSONB) and `install(_:)` swaps it in, so
/// "trending this week" can change without an App Store update. The rest of the app only depends on
/// `[MotionTemplate]`.
///
/// Starting point, in order: the last good download saved on the phone, then the bundled copy.
enum TemplateCatalog {
    /// Every template, in gallery order. The first trending one is the featured hero.
    static var all: [MotionTemplate] { state.withLock { $0.templates } }

    static var trending: [MotionTemplate] { all.filter(\.isTrending) }

    /// Looks a template up by id. One that has since left the live catalog is still found in the
    /// bundled copy, so clips made with it keep their motion.
    static func template(id: String) -> MotionTemplate? {
        all.first { $0.id == id } ?? bundled.first { $0.id == id }
    }

    /// When the next weekly drop lands: the date the catalog announces while it is still ahead,
    /// otherwise every Monday at 00:00 local time.
    static func nextRefresh(after date: Date = .now, calendar: Calendar = .current) -> Date {
        if let announced = state.withLock({ $0.nextRefresh }), announced > date { return announced }
        return calendar.nextDate(
            after: date,
            matching: DateComponents(hour: 0, minute: 0, second: 0, weekday: 2),
            matchingPolicy: .nextTime
        ) ?? date.addingTimeInterval(7 * 24 * 3600)
    }

    /// Makes `payload` the live catalog. Returns false, and changes nothing, if it is the same as
    /// the one already live. Safe to call from any thread.
    @discardableResult
    static func install(_ payload: CatalogPayload) -> Bool {
        let next = State(templates: payload.templates, nextRefresh: payload.nextRefresh)
        return state.withLock { current in
            guard current != next else { return false }
            current = next
            return true
        }
    }

    /// The catalog shipped inside the app: the fallback when nothing has been downloaded, and the
    /// archive older clips look their template up in.
    static let bundled: [MotionTemplate] = loadBundled()

    private struct State: Equatable, Sendable {
        var templates: [MotionTemplate]
        var nextRefresh: Date?
    }

    private static let state = OSAllocatedUnfairLock(initialState: startingState())

    private static func startingState() -> State {
        if let cached = CatalogCache.load() {
            log.info("Using the saved catalog: \(cached.templates.count) templates")
            return State(templates: cached.templates, nextRefresh: cached.nextRefresh)
        }
        return State(templates: bundled, nextRefresh: nil)
    }

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TrendFrame", category: "catalog")

    /// Decodes the bundled catalog. A row that doesn't decode is logged and skipped, so one bad
    /// row can't empty the gallery. Debug builds stop on it instead.
    static func loadBundled(from url: URL? = Bundle.main.url(forResource: "templates", withExtension: "json")) -> [MotionTemplate] {
        guard let url, let data = try? Data(contentsOf: url) else {
            log.fault("templates.json is missing from the app bundle")
            assertionFailure("templates.json is missing from the app bundle")
            return []
        }
        do {
            let payload = try CatalogPayload.parse(data, strict: false)
            if payload.skippedRows > 0 {
                log.error("Skipped \(payload.skippedRows) bundled template rows")
                assertionFailure("\(payload.skippedRows) bundled template rows didn't decode")
            }
            log.info("Loaded \(payload.templates.count) bundled templates")
            return payload.templates
        } catch {
            log.fault("templates.json isn't a catalog: \(String(describing: error), privacy: .public)")
            assertionFailure("templates.json didn't decode: \(error)")
            return []
        }
    }
}
