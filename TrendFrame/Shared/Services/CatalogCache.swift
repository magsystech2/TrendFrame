import Foundation

/// The last good catalog downloaded, kept on the phone so the next launch (and a launch with no
/// connection) shows the latest templates instead of the ones bundled with the app.
///
/// It lives in Application Support, which iOS never clears to free space, and is left out of
/// backups: it can always be downloaded again.
enum CatalogCache {
    /// Tests point this at a throwaway folder.
    nonisolated(unsafe) static var directoryOverride: URL?

    static var fileURL: URL {
        let base = directoryOverride
            ?? (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory)
                .appendingPathComponent("TrendFrame", isDirectory: true)
        return base.appendingPathComponent("catalog-v2-cache.json")
    }

    static var exists: Bool { FileManager.default.fileExists(atPath: fileURL.path) }

    /// The saved catalog, if there is one this build still accepts. An unreadable file, or one a
    /// newer rule would reject, is deleted so the next download starts clean.
    static func load() -> CatalogPayload? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        if let payload = try? CatalogPayload.parse(data, strict: true) { return payload }
        clear()
        return nil
    }

    static func save(_ data: Data) throws {
        let url = fileURL
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var excluded = url
        try? excluded.setResourceValues(values)
    }

    static func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
