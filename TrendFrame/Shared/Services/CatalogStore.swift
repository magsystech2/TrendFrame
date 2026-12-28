import Foundation
import Observation
import OSLog

/// Keeps the template catalog fresh without an App Store update: downloads the hosted catalog,
/// checks it, saves it, and swaps it in. The gallery redraws when `revision` changes.
///
/// Nothing about the person or the phone is sent: it is a plain GET for one small JSON file. Every
/// failure (offline, a 404, a broken file) leaves the catalog as it was: the last good download,
/// or the one bundled in the app.
@MainActor
@Observable
final class CatalogStore {
    static let shared = CatalogStore()

    /// The hosted catalog: `catalog/v2/templates.json` on the repo's main branch. Edit that file and
    /// push to change what every installed app shows, within about an hour. Version 1.0 reads
    /// `catalog/templates.json` and can't draw layered scenes, so that file stays as it is.
    static let remoteURL = URL(string: "https://raw.githubusercontent.com/magsystech2/TrendFrame/main/catalog/v2/templates.json")!

    /// Checks at most this often, so opening the app a few times doesn't repeat the request.
    private static let minimumInterval: TimeInterval = 60 * 60

    /// Goes up each time a different catalog is installed. Views read it so they redraw.
    private(set) var revision = 0

    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TrendFrame", category: "catalog")
    @ObservationIgnored private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        configuration.waitsForConnectivity = false
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    private init() {}

    /// Debug builds can point at a local file server: set `TF_CATALOG_URL` (an http address on this
    /// Mac is fine for testing). Release builds always use `remoteURL`.
    private var endpoint: URL {
        #if DEBUG
        if let text = ProcessInfo.processInfo.environment["TF_CATALOG_URL"], let url = URL(string: text) { return url }
        #endif
        return Self.remoteURL
    }

    /// Downloads the catalog if it has been over an hour since the last answer. Safe to call often.
    func refreshIfDue() async {
        guard !isRefreshing else { return }
        let url = endpoint
        if url == Self.remoteURL,
           let last = defaults.object(forKey: Keys.lastCheck) as? Date,
           Date.now.timeIntervalSince(last) < Self.minimumInterval {
            return
        }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            guard let download = try await download(url) else { return }
            let payload = try CatalogPayload.parse(download.data, strict: true)
            do { try CatalogCache.save(download.data) } catch {
                log.error("Couldn't save the catalog: \(String(describing: error), privacy: .public)")
            }
            if let etag = download.etag { defaults.set(etag, forKey: Keys.etag) } else { defaults.removeObject(forKey: Keys.etag) }
            if TemplateCatalog.install(payload) {
                revision += 1
                log.info("Catalog updated: \(payload.templates.count) templates, \(payload.skippedRows) skipped")
            }
        } catch {
            log.error("Catalog not updated: \(String(describing: error), privacy: .public)")
        }
    }

    /// The response body, or nil when there is nothing new (304) or the server had no catalog.
    private func download(_ url: URL) async throws -> (data: Data, etag: String?)? {
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        // Only ask "has it changed?" when the saved copy is still there to fall back on.
        if CatalogCache.exists, let etag = defaults.string(forKey: Keys.etag) {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { return nil }
        defaults.set(Date.now, forKey: Keys.lastCheck)
        guard http.statusCode == 200 else { return nil }
        if http.expectedContentLength > Int64(CatalogPayload.maxBytes) { throw CatalogPayload.ParseError.tooLarge }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > CatalogPayload.maxBytes { throw CatalogPayload.ParseError.tooLarge }
        }
        return (data, http.value(forHTTPHeaderField: "ETag"))
    }

    private enum Keys {
        static let lastCheck = "tf.catalog.v2.lastCheck"
        static let etag = "tf.catalog.v2.etag"
    }
}
