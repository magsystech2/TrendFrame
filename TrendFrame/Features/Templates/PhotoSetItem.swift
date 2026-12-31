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

    /// How long the longest place shows one picture.
    func longest(_ texts: [String], beat: Beat? = nil) -> Double {
        let plan = PhotoSetPlan(self, texts: texts, photos: most, beat: beat)
        return plan.runs.map { run in run.reduce(0) { $0 + plan.slots[$1].length } }.max() ?? 3
    }

    var cover: UIImage? { UIImage(named: "\(templateID).jpg") }
    var wideSampleURL: URL? { Bundle.main.url(forResource: "\(templateID)-wide", withExtension: "mp4") }
    /// A moment near the middle, as a fraction of the video, when nothing is flashing or sliding in.
    static func steadyTime(templateID: String) -> Double {
        guard let set = allCases.first(where: { $0.templateID == templateID }) else { return 0.5 }
        let lengths = set.slots(set.lines.map(\.text)).map(\.length), whole = lengths.reduce(0, +)
        var start = 0.0
        for length in lengths {
            if start + length > whole / 2 { return (start + length * 0.7) / whole }
            start += length
        }
        return 0.5
    }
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
    private(set) var jpeg: Data
    private(set) var picture: UIImage
    /// The middle of the faces, when there are any.
    let faces: CGPoint?
    var taken: Date?
    var clip: SetClip?
    var canColorize = false
    /// How near everything in the photo is, for the sets that move in 3D. The copy above no longer knows.
    private var depth: PhotoDepth?
    private(set) var looks: Set<PhotoLook> = []
    /// The photo as it was, while it has looks.
    private var untouched: Data?

    /// The same photo with these looks, always made from the untouched one.
    func with(_ wanted: Set<PhotoLook>) async throws -> PhotoSetItem {
        let source = untouched ?? jpeg
        var out = self
        guard let whole = await Task.detached(operation: { SetPhoto.read(source, maxPixels: Self.maxPixels) }).value else { throw PhotoSetError.photos }
        let made: (image: CGImage, looks: Set<PhotoLook>) = wanted.isEmpty ? (image: whole, looks: []) : try await PhotoLook.apply(wanted, to: whole)
        let data: Data? = made.looks.isEmpty ? source : await Task.detached { UIImage(cgImage: made.image).jpegData(compressionQuality: 0.92) }.value
        guard let data, let small = await Task.detached(operation: { SetPhoto.read(data, maxPixels: 640) }).value else { throw PhotoSetError.photos }
        (out.jpeg, out.picture, out.looks, out.untouched) = (data, UIImage(cgImage: small), made.looks, made.looks.isEmpty ? nil : source)
        return out
    }

    /// Sharp enough for 4K, where a photo fills the frame.
    private static let maxPixels = 2560

    static func load(_ pick: PhotosPickerItem) async throws -> PhotoSetItem {
        // A Live Photo offers both, and counts as a photo.
        let isPhoto = pick.supportedContentTypes.contains { $0.conforms(to: .image) || $0.conforms(to: .livePhoto) }
        guard let item = try await isPhoto ? read(pick.handed(Data.self)) : read(pick.handed(PickedClip.self).file) else { throw PhotoSetError.photos }
        return item
    }

    static func load(_ shot: Shot) async throws -> PhotoSetItem {
        guard var item = await { switch shot.kind { case .photo(let data): await read(data); case .clip(let file): await read(file) } }() else { throw PhotoSetError.photos }
        item.taken = shot.taken
        return item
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
            var item = PhotoSetItem(jpeg: jpeg, picture: UIImage(cgImage: small), faces: SetPhoto.faces(small), taken: SetPhoto.taken(data))
            item.depth = PhotoDepth.read(data)?.reduced()
            item.canColorize = PhotoFixer.shared.colorizerIsAvailable && PhotoAnalysis.analyze(whole).offersColorize
            return item
        }.value
    }

    func photo(maxPixels: Int = Self.maxPixels) -> SetPhoto? {
        SetPhoto.read(jpeg, maxPixels: maxPixels).map { SetPhoto(image: $0, focus: faces ?? CGPoint(x: 0.5, y: 0.5), clip: clip, depth: depth, name: "\(id) \(looks.map { "\($0)" }.sorted())") }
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
    /// Set where the words need more room than the picture.
    var pictureWidth: CGFloat?
    /// A shelf takes its height from its first card, so there every card has room for the longest words.
    var isOnShelf = false
    /// The sample plays only while the card is on screen.
    @State private var isShown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.black.aspectRatio(9 / 16, contentMode: .fit)
                .overlay { if let cover = set.cover { Image(uiImage: cover).resizable().scaledToFill() } }
                .overlay { if isShown, !reduceMotion, UIAccessibility.isVideoAutoplayEnabled, let sample = set.sampleURL { LoopingPlayerView(url: sample).allowsHitTesting(false) } }
                .overlay(alignment: .topLeading) {
                    Text(set.most == 1 ? "One photo" : set.isAboutWords ? "Words" : "Photo set").font(.caption2.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 5).background(.black.opacity(0.6), in: .rect(cornerRadius: 7)).padding(8)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                }
                .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .frame(maxWidth: pictureWidth)
            VStack(alignment: .leading, spacing: 2) {
                Text(set.title).font(.display(.headline)).foregroundStyle(.primary)
                if isOnShelf, !textSize.isAccessibilitySize {
                    // The count has a line of its own, where long words can't push it out.
                    Text(verbatim: " ").font(.caption).lineSpacing(2).lineLimit(3, reservesSpace: true).frame(maxWidth: .infinity)
                        .overlay(alignment: .topLeading) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(set.detail).lineSpacing(2).lineLimit(2)
                                Text("\(set.count) · \(set.seconds)s").monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                            }
                            .font(.caption).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
                        }
                } else {
                    Text(set.detail).font(.caption).foregroundStyle(Color.muted)
                    Text("\(set.count) · \(set.seconds)s").font(.caption).monospacedDigit().foregroundStyle(Color.muted)
                }
            }
            .lineLimit(isOnShelf && !textSize.isAccessibilitySize ? 2 : nil)
            .padding(.horizontal, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { isShown = true }
        .onDisappear { isShown = false }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(set.title). \(set.detail) \(set.count). \(set.seconds) seconds")
    }
}
