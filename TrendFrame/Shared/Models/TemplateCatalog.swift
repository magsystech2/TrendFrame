import Foundation
import OSLog

/// The template catalog. V1 reads the bundled `templates.json`, whose rows have the same
/// shape as a Supabase `templates` table (with `model_config` as JSONB). To go live, replace
/// `load()` with a fetch of those rows; the rest of the app only depends on `[MotionTemplate]`.
enum TemplateCatalog {
    /// Every template, in gallery order. The first trending one is the featured hero.
    static let all: [MotionTemplate] = load()

    static var trending: [MotionTemplate] { all.filter(\.isTrending) }

    static func template(id: String) -> MotionTemplate? {
        all.first { $0.id == id }
    }

    /// Trends refresh every Monday at 00:00 local time.
    static func nextRefresh(after date: Date = .now, calendar: Calendar = .current) -> Date {
        calendar.nextDate(
            after: date,
            matching: DateComponents(hour: 0, minute: 0, second: 0, weekday: 2),
            matchingPolicy: .nextTime
        ) ?? date.addingTimeInterval(7 * 24 * 3600)
    }

    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TrendFrame", category: "catalog")

    /// Decodes the catalog. A row that doesn't decode is logged and skipped, so one bad row
    /// (from a newer server, say) can't empty the gallery. Debug builds stop on it instead.
    static func load(from url: URL? = Bundle.main.url(forResource: "templates", withExtension: "json")) -> [MotionTemplate] {
        guard let url, let data = try? Data(contentsOf: url) else {
            log.fault("templates.json is missing from the app bundle")
            assertionFailure("templates.json is missing from the app bundle")
            return []
        }
        let rows: [Row]
        do {
            rows = try JSONDecoder().decode([Row].self, from: data)
        } catch {
            log.fault("templates.json isn't a list of templates: \(String(describing: error), privacy: .public)")
            assertionFailure("templates.json didn't decode: \(error)")
            return []
        }
        var templates: [MotionTemplate] = []
        for (index, row) in rows.enumerated() {
            switch row.result {
            case .success(let template):
                templates.append(template)
            case .failure(let error):
                log.error("Skipped template row \(index): \(String(describing: error), privacy: .public)")
                assertionFailure("Template row \(index) didn't decode: \(error)")
            }
        }
        log.info("Loaded \(templates.count) templates")
        return templates
    }

    /// Decodes one row without failing the whole list.
    private struct Row: Decodable {
        let result: Result<MotionTemplate, Error>

        init(from decoder: Decoder) throws {
            result = Result(catching: { try MotionTemplate(from: decoder) })
        }
    }
}
