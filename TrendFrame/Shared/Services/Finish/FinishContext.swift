import CoreGraphics
import CoreImage
import Foundation
import Metal

// MARK: - The shared context

/// The one Core Image context that renders every finish: the editor preview and pending cards
/// (`request.finish(with:context:)`), the export, the thumbnails and stills, and the template
/// screen's look preview (`createCGImage`).
///
/// Its working space is **non-linear sRGB**, so every look parameter and every composite (text,
/// scrim, watermark) works on sRGB-encoded values, exactly like CoreGraphics and the legacy
/// watermark: 50% white over black gives 128, where a linear working space gives 188. Inputs
/// need no special handling: text and badge bitmaps are 8-bit sRGB `CGImage`s and every
/// `CIColor` is made in `FinishContext.sRGB`, so nothing is converted on the way in.
///
/// One context for every consumer means one set of kernels and one rounding, which is what
/// makes the preview and the export of a frame match (measured 44.5–46.1 dB at the matching
/// frame, against 33–41 dB for its neighbors).
enum FinishContext {
    /// sRGB: the working space, and the color space of every color and bitmap a finish draws.
    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    static let shared: CIContext = {
        let options: [CIContextOption: Any] = [
            .workingColorSpace: sRGB,
            // Half floats between steps, so a chain of color steps doesn't band.
            .workingFormat: CIFormat.RGBAh,
            // Every frame is different (grain, dust, the frame index), so caching only costs memory.
            .cacheIntermediates: false,
            .name: "TrendFrame.finish",
        ]
        // Every device and simulator the app runs on has Metal. Without it there is no GPU to
        // match, so the same options on the default renderer beat crashing.
        guard let device = MTLCreateSystemDefaultDevice() else { return CIContext(options: options) }
        return CIContext(mtlDevice: device, options: options)
    }()
}

// MARK: - Conforming a source frame to the render size

/// Fits any source frame to the finish's 9:16 render size: a provider's 720×1280, a 4K master
/// previewed at 1080×1920, or a master already at the render size.
enum Conform {
    /// `source` aspect-filled into a `size` frame at the origin: scaled until it covers the frame,
    /// centered, and cropped, with the edge pixels clamped outward so the border never blends
    /// with transparency. A source that already fills the frame exactly (the export, which
    /// renders at the master's own size) passes through unresampled.
    ///
    /// Sampling is Core Image's default, which is linear: measured within 0.31/255 of exact
    /// bilinear and exact on whole-pixel moves. An explicit `samplingLinear()` goes through the
    /// GPU's filter instead and comes out up to 1.1/255 off, even on whole-pixel moves.
    static func fill(_ source: CIImage, into size: CGSize) -> CIImage {
        let frame = CGRect(origin: .zero, size: size)
        let extent = source.extent
        guard extent.width > 0, extent.height > 0, !extent.isInfinite, size.width > 0, size.height > 0 else {
            return source.cropped(to: frame)
        }
        let scale = max(size.width / extent.width, size.height / extent.height)
        // Center the scaled source on the frame; the overflow on the long side is cropped evenly.
        let tx = (size.width - extent.width * scale) / 2 - extent.minX * scale
        let ty = (size.height - extent.height * scale) / 2 - extent.minY * scale
        if scale == 1, tx == 0, ty == 0 {
            return source.cropped(to: frame)
        }
        return source.clampedToExtent()
            .transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: tx, ty: ty))
            .cropped(to: frame)
    }
}
