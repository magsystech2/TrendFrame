import Photos
import UIKit

/// An app one of the share buttons opens. None of them takes a video straight from another app without
/// its own SDK and a registered account, so the video goes to Photos first and the app opens next to it.
enum ShareTarget: String, CaseIterable, Identifiable {
    case tikTok = "TikTok"
    case instagram = "Instagram"
    case whatsApp = "WhatsApp"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .tikTok: "music.note"
        case .instagram: "camera"
        case .whatsApp: "phone.bubble.fill"
        }
    }

    /// What to do once the app is open.
    var steps: String {
        switch self {
        case .tikTok: "TrendFrame saves your video to Photos and opens TikTok. There, tap + and choose your newest video."
        case .instagram: "TrendFrame saves your video to Photos and opens Instagram with it. If it isn't there, tap + and choose your newest video."
        case .whatsApp: "TrendFrame saves your video to Photos and opens WhatsApp. Open a chat, tap + and choose your newest video."
        }
    }

    /// Every scheme here is also in `LSApplicationQueriesSchemes` (TrendFrame-Info.plist).
    private var schemes: [String] {
        switch self {
        case .tikTok: ["snssdk1233", "snssdk1180", "tiktok"]
        case .instagram: ["instagram"]
        case .whatsApp: ["whatsapp", "whatsapp-smb"]
        }
    }

    @MainActor private var home: URL? {
        schemes.compactMap { URL(string: "\($0)://") }.first { UIApplication.shared.canOpenURL($0) }
    }
    @MainActor var isInstalled: Bool { home != nil }

    /// Opens the app, on the saved video where the app allows it.
    @MainActor func open(assetID: String?) async -> Bool {
        if self == .instagram, let assetID {
            // Instagram doesn't document this link. If it stops working, Instagram still opens.
            var link = URLComponents(string: "instagram://library")
            link?.queryItems = [URLQueryItem(name: "LocalIdentifier", value: assetID)]
            if let url = link?.url, await UIApplication.shared.open(url) { return true }
        }
        guard let home else { return false }
        return await UIApplication.shared.open(home)
    }
}

/// Saves videos to Photos, and remembers which files it saved so sharing doesn't save one twice.
@MainActor
final class PhotoSaver {
    static let shared = PhotoSaver()
    enum Problem: Error { case denied, restricted, failed }

    private var saved: [URL: String] = [:]

    /// The saved video's id in Photos.
    @discardableResult
    func save(_ url: URL) async throws(Problem) -> String? {
        switch await PHPhotoLibrary.requestAuthorization(for: .addOnly) {
        case .authorized, .limited: break
        case .restricted: throw .restricted
        default: throw .denied
        }
        do {
            let id = try await Self.add(url)
            if let id { saved[url] = id }
            return id
        } catch { throw .failed }
    }

    /// The id of the copy already in Photos, or of a new one.
    func saveOnce(_ url: URL) async throws(Problem) -> String? {
        if let id = saved[url], isStillThere(id) { return id }
        return try await save(url)
    }

    static let keepsKey = "camera.keeps"

    /// What the camera took. It asks once, and a no is fine: the video doesn't need it.
    func keep(_ shots: [Shot]) async {
        guard [.authorized, .limited].contains(await PHPhotoLibrary.requestAuthorization(for: .addOnly)) else { return }
        for shot in shots {
            try? await PHPhotoLibrary.shared().performChanges {
                let new = PHAssetCreationRequest.forAsset()
                new.creationDate = shot.taken
                switch shot.kind {
                case .photo(let data): new.addResource(with: .photo, data: data, options: nil)
                case .clip(let file): new.addResource(with: .video, fileURL: file.url, options: nil)
                }
            }
        }
    }

    /// Only full access can tell that the copy was deleted.
    private func isStillThere(_ id: String) -> Bool {
        guard PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { return true }
        return PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).count > 0
    }

    private nonisolated static func add(_ url: URL) async throws -> String? {
        let made = Made()
        try await PHPhotoLibrary.shared().performChanges {
            made.id = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)?.placeholderForCreatedAsset?.localIdentifier
        }
        return made.id
    }
    /// Written in the change block, read after it has finished.
    private final class Made: @unchecked Sendable { var id: String? }
}
