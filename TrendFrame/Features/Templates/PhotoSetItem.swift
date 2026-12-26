import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension PhotoSet {
    /// The library calls these shorts by this id, next to the catalog's own templates.
    var templateID: String { "set-\(rawValue)" }

    var isAboutWords: Bool { [.photoWords, .storyText, .threeWords, .list, .quote, .bigWords].contains(self) }
    /// The most photos it can use. Big words can grow with its sentence.
    var most: Int { self == .bigWords ? 10 : room(lines.map(\.text)) }
    var count: String { self == .bigWords ? "One photo per word" : most == 1 ? "1 photo" : "\(most) photos" }
    var seconds: Int { Int(slots(lines.map(\.text)).reduce(0) { $0 + $1.length }.rounded()) }

    var cover: UIImage? { UIImage(named: "\(templateID).jpg") }
    var sampleURL: URL? { Bundle.main.url(forResource: templateID, withExtension: "mp4") }

    /// Stands in for a catalog template on the progress page and in the library: its name, and a
    /// slow drift for the card that shows the first photo while the video is made.
    var template: MotionTemplate? {
        guard let calm = TemplateCatalog.template(id: "drift") ?? TemplateCatalog.all.first else { return nil }
        return MotionTemplate(id: templateID, name: title, tagline: detail, bestFor: count, palette: calm.palette, artwork: calm.artwork,
                              isTrending: false, isNew: false, isEarlyAccess: false, isFree: true, providerHints: [], creditCost: 1,
                              modelConfig: calm.modelConfig)
    }
}

/// A video from the library, copied so it stays while it is needed.
private struct PickedClip: Transferable {
    let file: SetClipFile

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let end = received.file.pathExtension
            let place = ClipStorage.temporaryURL(for: "clip-\(UUID().uuidString).\(end.isEmpty ? "mov" : end)")
            try FileManager.default.copyItem(at: received.file, to: place)
            return PickedClip(file: SetClipFile(place))
        }
    }
}

/// One chosen photo or clip: small enough to keep ten of, and already looked at.
struct PhotoSetItem: Identifiable, Sendable {
    let id = UUID()
    /// The photo, or a still of the clip.
    let jpeg: Data
    let picture: UIImage
    /// The middle of the faces, when there are any.
    let faces: CGPoint?
    let taken: Date?
    var clip: SetClip?

    /// Sharp enough for 4K, where a photo fills the frame.
    private static let maxPixels = 2560

    static func load(_ pick: PhotosPickerItem) async -> PhotoSetItem? {
        // A Live Photo offers both, and counts as a photo.
        let isPhoto = pick.supportedContentTypes.contains { $0.conforms(to: .image) || $0.conforms(to: .livePhoto) }
        if isPhoto { return if let data = try? await pick.loadTransferable(type: Data.self) { await read(data) } else { nil } }
        guard let file = try? await pick.loadTransferable(type: PickedClip.self)?.file else { return nil }
        return await read(file)
    }

    static func read(_ file: SetClipFile) async -> PhotoSetItem? {
        await Task.detached(priority: .userInitiated) {
            guard let clip = try? await SetClip.read(file), let still = await clip.still(maxPixels: 1280),
                  let jpeg = UIImage(cgImage: still).jpegData(compressionQuality: 0.9),
                  let small = SetPhoto.read(jpeg, maxPixels: 640) else { return nil }
            return PhotoSetItem(jpeg: jpeg, picture: UIImage(cgImage: small), faces: SetPhoto.faces(small), taken: clip.taken, clip: clip)
        }.value
    }

    /// Call it for one photo at a time: Vision's face finder can lock up when many run at once.
    static func read(_ data: Data) async -> PhotoSetItem? {
        await Task.detached(priority: .userInitiated) {
            guard let whole = SetPhoto.read(data, maxPixels: maxPixels),
                  let jpeg = UIImage(cgImage: whole).jpegData(compressionQuality: 0.92),
                  let small = SetPhoto.read(jpeg, maxPixels: 640) else { return nil }
            return PhotoSetItem(jpeg: jpeg, picture: UIImage(cgImage: small), faces: SetPhoto.faces(small), taken: SetPhoto.taken(data))
        }.value
    }

    func photo(maxPixels: Int = Self.maxPixels) -> SetPhoto? {
        SetPhoto.read(jpeg, maxPixels: maxPixels).map { SetPhoto(image: $0, focus: faces ?? CGPoint(x: 0.5, y: 0.5), clip: clip) }
    }

    /// The bundled photos, to try a design without choosing any.
    static func samples(_ count: Int) async -> [PhotoSetItem] {
        var items: [PhotoSetItem] = []
        for name in ["friends", "meadow", "coffee", "city", "dog", "skyline", "lake", "crowd", "snow"].prefix(count) {
            guard let url = Bundle.main.url(forResource: "sample-\(name)", withExtension: "jpg"),
                  let data = try? Data(contentsOf: url), let item = await read(data) else { continue }
            items.append(item)
        }
        return items
    }
}

/// A design in the gallery: its cover, name, and how many photos it takes.
struct PhotoSetCard: View {
    let set: PhotoSet

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.black.aspectRatio(9 / 16, contentMode: .fit)
                .overlay { if let cover = set.cover { Image(uiImage: cover).resizable().scaledToFill() } }
                .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(set.title).font(.display(.headline)).foregroundStyle(.primary)
                Text(set.count).font(.caption).foregroundStyle(Color.muted)
                Text("\(set.seconds)s").font(.caption).monospacedDigit().foregroundStyle(Color.muted)
            }
            .lineLimit(2)
            .padding(.horizontal, 2)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(set.title). \(set.detail) \(set.count). \(set.seconds) seconds")
    }
}
