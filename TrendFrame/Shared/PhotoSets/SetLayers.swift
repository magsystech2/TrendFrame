import CoreImage
import Foundation
import Metal
import simd

/// One photo of a set pulled apart, so a camera can move through it: what stands in front on its own, and the background with the place behind it painted in.
/// The camera's way is LineCut's own (KeelCore/PhotoLayers.swift), so change it in both apps.
struct SetLayers: @unchecked Sendable {
    private let size: CGSize
    private let back: Part, front: Part?
    private let relief: Relief
    /// What the camera closes in on, in shares of the picture from the top left.
    let toward: CGPoint

    /// Finding what stands in front takes a few tenths of a second, so this is made once for each photo.
    init?(_ photo: SetPhoto, size: CGSize) {
        // A chosen photo is never larger than this, so more would only take memory.
        let share = min(1, 2560 / max(size.width, size.height)), small = CGSize(width: (size.width * share).rounded(), height: (size.height * share).rounded())
        let placed = SetPlacing(size: small, focus: photo.focus)
        guard small.width > 1, small.height > 1,
              let picture = SubjectLayers.context.createCGImage(placed.place(CIImage(cgImage: photo.image)), from: CGRect(origin: .zero, size: small), format: .BGRA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        else { return nil }
        let depth = photo.depth?.cropped(to: placed.part(of: CGSize(width: photo.image.width, height: photo.image.height)))
        let made = SubjectLayers.make([.farPlate, .subject], fitted: picture, depth: depth)
        guard let relief = made.info.relief else { return nil }
        (self.size, self.relief) = (size, relief)
        if let far = made.images[.farPlate], let subject = made.images[.subject] { (back, front) = (Part(far), Part(subject)) } else { (back, front) = (Part(picture), nil) }
        toward = SetPhoto.faces(picture) ?? made.info.subject.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: 0.5, y: 0.5)
    }

    /// The camera never stops: it comes in fast, slows down to look, and leaves fast. `turn` is 1 or -1, the side it goes to.
    /// The two parts come apart, so whoever stands in front can go by on their own. Past the end it goes on, for as long as the photo is still seen.
    func pass(_ share: Double, turn: Double) -> (back: CIImage, front: CIImage?)? {
        let half = 2 * max(0, share) - 1, way = 0.55 * half + 0.45 * half * half * half
        let reach = 0.03375 * (size.height / size.width).squareRoot(), push = 0.05, whole = CGRect(origin: .zero, size: size)
        let camera = Relief.Camera(x: reach * turn * way, push: push * way, toward: toward)
        // Close enough that no edge shows, then slowly closer to the subject.
        func scaled(_ scale: Double, _ x: Double, _ y: Double) -> CGAffineTransform {
            CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: x * size.width * (1 - scale), ty: y * size.height * (1 - scale))
        }
        let place = scaled(relief.cover(x: reach, push: push), 0.5, 0.5).concatenating(scaled(1.04 + 0.04 * way, toward.x, 1 - toward.y))
        guard let back = bent(back, relief.bend(front: false, camera)) else { return nil }
        guard let front else { return (back.transformed(by: place).cropped(to: whole), nil) }
        guard let moved = bent(front, relief.bend(front: true, camera)) else { return nil }
        return (back.transformed(by: place).cropped(to: whole), moved.transformed(by: place).cropped(to: whole))
    }

    // MARK: Keeping them

    private final class Kept { let layers: SetLayers; init(_ layers: SetLayers) { self.layers = layers } }
    private static let recent: NSCache<NSString, Kept> = { let cache = NSCache<NSString, Kept>(); cache.countLimit = 8; return cache }()

    /// The small ones of a preview are kept, since that is made again with every new word. The ones of a video would take too much memory.
    static func made(_ photo: SetPhoto, size: CGSize) -> SetLayers? {
        guard let name = photo.name, max(size.width, size.height) <= 1000 else { return SetLayers(photo, size: size) }
        let key = "\(name) \(Int(size.width)) \(Int(size.height))" as NSString
        if let kept = recent.object(forKey: key) { return kept.layers }
        guard let layers = SetLayers(photo, size: size) else { return nil }
        recent.setObject(Kept(layers), forKey: key)
        return layers
    }

    // MARK: Moving the parts

    /// A layer for the graphics chip, and its pixels for the processor, read only where that has to draw.
    private struct Part: @unchecked Sendable {
        let image: CGImage, pixels = LayerPixels()
        init(_ image: CGImage) { self.image = image }
    }

    /// `part` with every place taken from where `shifts` says. Between the cells it is in between.
    private func bent(_ part: Part, _ shifts: Relief.Bend) -> CIImage? {
        let whole = CGRect(origin: .zero, size: size)
        guard let kernel = Self.kernel else {
            // Older iPhones: slower, and the same picture.
            let step = CGAffineTransform(scaleX: Double(part.image.width) / size.width, y: Double(part.image.height) / size.height)
            return part.pixels.of(.photo, part.image).flatMap { shifts.drawn($0, step, area: whole) }.map { CIImage(cgImage: $0) }
        }
        let image = CIImage(cgImage: part.image).transformed(by: CGAffineTransform(scaleX: size.width / Double(part.image.width), y: size.height / Double(part.image.height)))
        let columns = Relief.columns, rows = Relief.rows, map = shifts.shifts.map { SIMD4<Float>($0.x, $0.y, 0, 1) }
        let cells = CIImage(bitmapData: map.withUnsafeBytes { Data($0) }, bytesPerRow: columns * 16, size: CGSize(width: columns, height: rows), format: .RGBAf, colorSpace: nil)
        let most = shifts.shifts.reduce(SIMD2<Float>.zero) { simd_max($0, simd_abs($1)) }, x = Double(most.x) * size.width + 2, y = Double(most.y) * size.height + 2
        return kernel.apply(extent: whole, roiCallback: { index, rect in index == 1 ? cells.extent : rect.insetBy(dx: -x, dy: -y) },
                            arguments: [image.clampedToExtent(), cells, CIVector(x: size.width, y: size.height), CIVector(x: Double(columns), y: Double(rows))])
    }

    /// Made once, the first time a photo needs it. Core Image can only use it from the iPhone 11 on. The simulator can too, but says it can't.
    private static let kernel: CIKernel? = {
        #if !targetEnvironment(simulator)
        guard MTLCreateSystemDefaultDevice()?.supportsDynamicLibraries == true else { return nil }
        #endif
        return try? CIKernel.kernels(withMetalString: """
        #include <CoreImage/CoreImage.h>
        using namespace metal;
        static float2 shiftAt(coreimage::sampler shifts, float2 cell, float rows) { return shifts.sample(shifts.transform(float2(cell.x + 0.5, rows - cell.y - 0.5))).xy; }
        [[ stitchable ]] float4 bent(coreimage::sampler photo, coreimage::sampler shifts, float2 size, float2 cells, coreimage::destination dest) {
            float2 at = dest.coord();
            float2 cell = clamp(float2(at.x / size.x, 1.0 - at.y / size.y) * cells - 0.5, float2(0.0), cells - 1.0), low = min(floor(cell), cells - 2.0), part = cell - low;
            float2 upper = mix(shiftAt(shifts, low, cells.y), shiftAt(shifts, low + float2(1, 0), cells.y), part.x);
            float2 lower = mix(shiftAt(shifts, low + float2(0, 1), cells.y), shiftAt(shifts, low + float2(1, 1), cells.y), part.x);
            float2 shift = mix(upper, lower, part.y);
            return photo.sample(photo.transform(at + float2(shift.x, -shift.y) * size));
        }
        """).first
    }()
}
