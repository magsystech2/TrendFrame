import PhotosUI
import SwiftUI
import UIKit

enum ImageLoader {
    enum LoadError: Error { case unreadable }

    /// Loads a picked photo. Works for HEIC/JPEG/PNG, including Simulator sample photos. The depth
    /// some photos carry comes along: only the original has it, so the pickers ask for `.current`.
    static func load(_ item: PhotosPickerItem) async throws -> UIImage {
        let data = try await item.handed(Data.self)
        return try await Task.detached(priority: .userInitiated) {
            guard let image = UIImage(data: data) else { throw LoadError.unreadable }
            image.photoDepth = PhotoDepth.read(data)
            return image
        }.value
    }

    /// Bakes EXIF orientation into pixels and caps the long edge, producing a `CGImage`
    /// the renderer can draw directly. 3840 keeps 4K exports sharp. Transparency is kept,
    /// as the preview draws it: the renderer puts black under the photo either way.
    static func renderable(_ image: UIImage, maxDimension: CGFloat = 3840) -> CGImage? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1, maxDimension / max(size.width, size.height))
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }.cgImage
    }
}

extension UIImage {
    nonisolated(unsafe) private static var depthKey: UInt8 = 0

    /// How near each part of the photo is, when it came with that: for the 3D templates.
    var photoDepth: PhotoDepth? {
        get { objc_getAssociatedObject(self, &Self.depthKey) as? PhotoDepth }
        set { objc_setAssociatedObject(self, &Self.depthKey, newValue, .OBJC_ASSOCIATION_RETAIN) }
    }
}

/// Photos didn't hand over what someone picked, most often because it is still in iCloud.
struct PickTrouble: Error {
    /// What went wrong and what to do about it, for this many picks.
    static func why(_ count: Int, _ error: (any Error)?) -> String {
        let it = count == 1 ? "it" : "them"
        if let error, FinishExporter.isDiskFull(error) { return "Your iPhone is full. Free up some space, then try again." }
        guard error is PickTrouble else { return "TrendFrame can't read \(it). Check that \(count == 1 ? "it opens" : "they open") in Photos, then try again." }
        // Photos stops downloading before an iPhone is really full.
        if FinishExporter.capacityProvider() < 3_000_000_000 {
            return "Your iPhone is almost full, so Photos may not have room to download \(it) from iCloud. Free up some space, then try again."
        }
        return "TrendFrame couldn't get \(it) from Photos. If \(count == 1 ? "it's" : "they're") in iCloud, check your internet connection, then try again."
    }
}

/// What to tell someone whose photos couldn't be opened.
struct PickReport: Identifiable {
    let id = UUID()
    let title: String, why: String
}

/// Says it on the page, where it stays. An alert gets lost when photos fail while the picker is still closing.
struct PickNotice: View {
    let report: PickReport
    /// The page it is on, to bring it into view.
    var page: ScrollViewProxy?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // The largest text needs the whole width, so the sign goes above it.
        let large = typeSize.isAccessibilitySize
        let row = large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
        row {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.brass)
            VStack(alignment: .leading, spacing: 3) {
                Text(report.title).font(.callout.weight(.semibold))
                Text(report.why).font(.subheadline)
            }
            .foregroundStyle(Color.ink).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
        .accessibilityElement(children: .combine)
        .onAppear {
            AccessibilityNotification.Announcement("\(report.title). \(report.why)").post()
            // Large text can make it taller than the screen: start with its first line.
            withAnimation(reduceMotion ? nil : .snappy) { page?.scrollTo(report.id, anchor: large ? .top : nil) }
        }
        .id(report.id)
    }
}

extension PhotosPickerItem {
    /// What was picked. When Photos can't hand it over, the error says so.
    func handed<T: Transferable>(_ type: T.Type) async throws -> T {
        do { if let it = try await loadTransferable(type: type) { return it } }
        catch where Task.isCancelled || FinishExporter.isDiskFull(error) { throw error }
        catch {}
        throw PickTrouble()
    }
}
