import CoreGraphics
import Foundation

/// Which part of the photo the 9:16 video shows: how far it is zoomed in, and where the frame sits
/// on the photo. The user sets it on the template screen by dragging and pinching, before
/// generating.
///
/// The framing is applied by cropping the photo to its window, so everything after it (the preview,
/// the export, the faces Old photo's marks keep clear of) just sees a photo that is already 9:16.
/// At `.identity` the window is the automatic crop (the largest 9:16 window, centered), and the
/// photo is used as it is.
///
/// All of it is in the photo's own pixels, so one framing stays right when Restore or Colorize
/// replaces the photo with a same-size result.
struct PhotoFraming: Equatable, Hashable, Sendable {
    /// 1 is the largest 9:16 window the photo allows; 2 shows half as much, and so on.
    var zoom: Double = 1
    /// The window's center on the photo, as a fraction of its width and height (y down).
    var centerX: Double = 0.5
    var centerY: Double = 0.5

    static let identity = PhotoFraming()

    /// The frame's width over its height.
    static let aspect: Double = 9.0 / 16.0
    /// The most it zooms in, however large the photo is.
    static let zoomLimit: Double = 4
    /// The narrowest window, in photo pixels, that still exports sharply: at 540 px the export
    /// upscales it by 2× to 1080 p. Zooming past it only shows enlarged pixels, but people expect
    /// to be able to zoom, so this only sets how far a large photo goes (see `guaranteedZoom`).
    static let minWindowWidth: Double = 540
    /// Every photo zooms at least this far, even a small one (a screenshot, a meme, a photo sent
    /// through a chat app). Before, a photo under 960 px tall could not zoom at all, and a
    /// pinch did nothing with no word why.
    static let guaranteedZoom: Double = 3

    /// Within a thousandth of the automatic crop: the photo is used as it is.
    var isIdentity: Bool {
        abs(zoom - 1) < 0.001 && abs(centerX - 0.5) < 0.001 && abs(centerY - 0.5) < 0.001
    }

    // MARK: Geometry

    /// The largest 9:16 window that fits in a photo of `photoSize`, in pixels: the automatic crop.
    static func baseWindow(photoSize: CGSize) -> CGSize {
        guard photoSize.width > 0, photoSize.height > 0 else { return .zero }
        let width = min(photoSize.width, photoSize.height * aspect)
        return CGSize(width: width, height: width / aspect)
    }

    /// The furthest this photo zooms in: up to 4× while the window stays at least `minWindowWidth`
    /// pixels wide, and never less than `guaranteedZoom`, however small the photo is.
    static func maxZoom(photoSize: CGSize) -> Double {
        let base = baseWindow(photoSize: photoSize)
        guard base.width > 0 else { return 1 }
        return min(zoomLimit, max(guaranteedZoom, Double(base.width) / minWindowWidth))
    }

    /// Whether dragging or pinching could change anything: true for any photo with a size, since
    /// every photo zooms.
    static func hasRoom(photoSize: CGSize) -> Bool {
        baseWindow(photoSize: photoSize).width > 0
    }

    /// `zoom` kept in range for this photo; 1 if it isn't a number.
    func zoom(photoSize: CGSize) -> Double {
        let z = zoom.isFinite ? zoom : 1
        return min(max(z, 1), Self.maxZoom(photoSize: photoSize))
    }

    /// The part of the photo the video shows, in pixels (y down): always 9:16 and always inside
    /// the photo, whatever the numbers are.
    func window(photoSize: CGSize) -> CGRect {
        let base = Self.baseWindow(photoSize: photoSize)
        guard base.width > 0 else { return .zero }
        let z = zoom(photoSize: photoSize)
        let size = CGSize(width: base.width / z, height: base.height / z)
        let cx = (centerX.isFinite ? centerX : 0.5) * photoSize.width
        let cy = (centerY.isFinite ? centerY : 0.5) * photoSize.height
        let x = min(max(cx - size.width / 2, 0), photoSize.width - size.width)
        let y = min(max(cy - size.height / 2, 0), photoSize.height - size.height)
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// The same framing with the zoom and the center brought inside what the photo allows.
    func clamped(photoSize: CGSize) -> PhotoFraming {
        let rect = window(photoSize: photoSize)
        guard rect.width > 0 else { return .identity }
        return PhotoFraming(zoom: zoom(photoSize: photoSize),
                            centerX: Double(rect.midX / photoSize.width),
                            centerY: Double(rect.midY / photoSize.height))
    }

    // MARK: Fingers

    /// The framing after a drag and a pinch that began from `self`.
    ///
    /// - Parameters:
    ///   - drag: how far the fingers moved, as a fraction of the frame's width and height. The
    ///     photo follows the fingers, so dragging right moves the window left.
    ///   - magnification: the pinch's scale: 2 zooms in to twice as much.
    ///   - anchor: where the pinch is, as a fraction of the frame. The point of the photo under it
    ///     stays under it while the zoom changes.
    func adjusted(photoSize: CGSize, drag: CGSize, magnification: Double, anchor: CGPoint) -> PhotoFraming {
        let base = Self.baseWindow(photoSize: photoSize)
        guard base.width > 0 else { return .identity }
        let from = window(photoSize: photoSize)
        let m = magnification.isFinite && magnification > 0 ? magnification : 1
        let z = min(max(zoom(photoSize: photoSize) * m, 1), Self.maxZoom(photoSize: photoSize))
        let size = CGSize(width: base.width / z, height: base.height / z)
        // The point of the photo under the pinch stays there, then the photo follows the fingers.
        let ax = min(max(anchor.x.isFinite ? anchor.x : 0.5, 0), 1)
        let ay = min(max(anchor.y.isFinite ? anchor.y : 0.5, 0), 1)
        let px = from.minX + ax * from.width, py = from.minY + ay * from.height
        let dx = drag.width.isFinite ? drag.width : 0, dy = drag.height.isFinite ? drag.height : 0
        let originX = px - ax * size.width - dx * size.width
        let originY = py - ay * size.height - dy * size.height
        return PhotoFraming(zoom: z,
                            centerX: Double((originX + size.width / 2) / photoSize.width),
                            centerY: Double((originY + size.height / 2) / photoSize.height))
            .clamped(photoSize: photoSize)
    }

    // MARK: Cropping

    /// `image` cropped to the window: a 9:16 photo that shares `image`'s pixels (no copy).
    func crop(_ image: CGImage) -> CGImage? {
        let size = CGSize(width: image.width, height: image.height)
        let bounds = CGRect(origin: .zero, size: size)
        let rect = window(photoSize: size).integral.intersection(bounds)
        guard rect.width >= 1, rect.height >= 1 else { return nil }
        return image.cropping(to: rect)
    }
}
