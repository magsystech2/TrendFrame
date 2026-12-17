import PhotosUI
import SwiftUI
import UIKit

enum ImageLoader {
    enum LoadError: LocalizedError {
        case unreadable
        var errorDescription: String? { "That photo couldn't be opened. Try another one." }
    }

    /// Loads a picked photo. Works for HEIC/JPEG/PNG, including Simulator sample photos.
    static func load(_ item: PhotosPickerItem) async throws -> UIImage {
        guard let data = try await item.loadTransferable(type: Data.self),
              let image = UIImage(data: data)
        else { throw LoadError.unreadable }
        return image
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
