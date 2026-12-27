import Foundation

/// One catalog file, read and checked: the copy bundled in the app, the one saved on the phone and
/// the one downloaded. Two shapes are accepted: a bare list of templates (the bundled
/// `templates.json`), or an object that wraps the list with a few extras:
///
///     { "schema_version": 1, "updated_at": "2026-12-21T00:00:00Z",
///       "next_refresh": "2026-12-28T05:00:00Z", "templates": [ ... ] }
///
/// A row that doesn't decode is skipped, never the whole file. A file from outside the app
/// (`strict`) also has to pass a few sanity checks, so a mistake in the hosted file can't empty or
/// lock the gallery: the app keeps the catalog it already has instead.
struct CatalogPayload: Equatable, Sendable {
    var templates: [MotionTemplate]
    /// When the next weekly drop lands, if the file says so. Otherwise every Monday at 00:00.
    var nextRefresh: Date?
    var updatedAt: Date?
    /// Rows left out: broken, repeated, or with a clip length outside 1–20 seconds.
    var skippedRows: Int

    enum ParseError: Error, Equatable {
        case tooLarge
        case notACatalog
        case unsupportedSchema(Int)
        case tooFewTemplates(Int)
        case noFreeTemplate
    }

    /// A catalog is a few dozen KB. Anything past this is a mistake, not a catalog.
    static let maxBytes = 512 * 1024
    /// A downloaded catalog with fewer templates than this is treated as a mistake.
    static let minTemplates = 6
    /// The newest file layout this build understands.
    static let supportedSchema = 1

    /// Reads a catalog. `strict` is for files from outside the app: it adds the minimum template
    /// count and requires at least one free template, so the gallery can't end up empty or locked.
    static func parse(_ data: Data, strict: Bool) throws -> CatalogPayload {
        guard data.count <= maxBytes else { throw ParseError.tooLarge }

        let decoder = JSONDecoder()
        let rows: [Row]
        var nextRefresh: Date?
        var updatedAt: Date?
        if let list = try? decoder.decode([Row].self, from: data) {
            rows = list
        } else if let envelope = try? decoder.decode(Envelope.self, from: data) {
            if let version = envelope.schemaVersion, version > supportedSchema {
                throw ParseError.unsupportedSchema(version)
            }
            rows = envelope.templates
            nextRefresh = envelope.nextRefresh.flatMap(date(from:))
            updatedAt = envelope.updatedAt.flatMap(date(from:))
        } else {
            throw ParseError.notACatalog
        }

        var templates: [MotionTemplate] = []
        var seen = Set<String>()
        var skipped = 0
        for row in rows {
            // A motion type this build doesn't know still loads: it plays as a plain eased move.
            guard case .success(let template) = row.result,
                  !template.id.isEmpty,
                  (1...20).contains(template.duration),
                  seen.insert(template.id).inserted
            else {
                skipped += 1
                continue
            }
            templates.append(template)
        }

        if strict {
            guard templates.count >= minTemplates else { throw ParseError.tooFewTemplates(templates.count) }
            guard templates.contains(where: { !$0.requiresPro }) else { throw ParseError.noFreeTemplate }
        }
        return CatalogPayload(templates: templates, nextRefresh: nextRefresh, updatedAt: updatedAt, skippedRows: skipped)
    }

    /// Dates are written as ISO 8601 in UTC, with or without fractional seconds. Anything else
    /// is ignored, which only means the weekly countdown keeps its Monday rule.
    private static func date(from text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }

    /// Decodes one row without failing the whole list.
    private struct Row: Decodable {
        let result: Result<MotionTemplate, Error>

        init(from decoder: Decoder) throws {
            result = Result(catching: { try MotionTemplate(from: decoder) })
        }
    }

    private struct Envelope: Decodable {
        let schemaVersion: Int?
        let updatedAt: String?
        let nextRefresh: String?
        let templates: [Row]

        enum CodingKeys: String, CodingKey {
            case schemaVersion = "schema_version"
            case updatedAt = "updated_at"
            case nextRefresh = "next_refresh"
            case templates
        }
    }
}
