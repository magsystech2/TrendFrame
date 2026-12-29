import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Vision

/// A version of the photo a scene can draw. All are the photo's own size, so one transform
/// lines any of them up with the others.
enum PhotoLayer: Hashable, Sendable {
    /// The photo itself.
    case photo
    /// Only the people, pet or object in front, on clear.
    case subject
    /// The subject as a direct flash lights it: brighter and crisper.
    case litSubject
    /// The subject's soft black silhouette, for the shadow a flash throws behind it.
    case subjectShadow
    /// The background with the subject painted out, so it can move apart from the subject.
    case plate
    /// The same background out of focus.
    case softPlate
    /// The same background as a lens sees it that looks at the subject: a little soft.
    case farPlate
    /// The whole photo out of focus.
    case softPhoto
    /// The photo in rich black and white.
    case mono
    /// The photo as faded, warm movie film, with the red-orange glow film gives bright areas.
    case film
}

/// Where things are in a photo, for scenes that place type or crops around them. Rects are
/// fractions of the photo, y down.
struct SceneInfo: Equatable, Sendable {
    var photoSize: CGSize
    /// The subject's bounds; nil when the photo has no clear subject (a landscape, say).
    var subject: CGRect?
    /// The largest face; nil when none is found.
    var face: CGRect?
    /// How much of each row of the photo the subject covers, top to bottom; empty without one.
    var cover: [Double] = []
    /// The upper part of the background is bright, so type over it should be dark.
    var isBrightAbove = false
    /// How near its parts are, for the 3D scenes.
    var relief: Relief?

    static let empty = SceneInfo(photoSize: CGSize(width: 9, height: 16))

    /// The part of the photo a layer covers.
    func part(_ layer: PhotoLayer) -> CGRect {
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
        return layer == .subject ? subject ?? whole : whole
    }
}

/// The layers of one photo, made once per clip.
struct SceneLayers: @unchecked Sendable {
    var info: SceneInfo
    var images: [PhotoLayer: CGImage]
    let pixels = LayerPixels()
}

/// Cuts the subject out on the device with Vision and builds the layers a scene needs. The
/// photo never leaves the phone. Slow (a few tenths of a second), so never on the main thread.
enum SubjectLayers {
    static let context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, .cacheIntermediates: false,
    ])

    static func make(_ needed: Set<PhotoLayer>, from photo: CGImage, depth: PhotoDepth?, key: CGImage, frameSize: CGSize) -> SceneLayers {
        // Small frames are the live preview's: typing a new word there reuses the layers. `key` is
        // the photo before its conversion to sRGB, which makes a new image every time.
        let isPreview = frameSize.height <= 1000
        if isPreview, let made = Recent.shared.layers(of: key, for: needed, frameSize) { return made }
        let layers = make(needed, fitted: fitted(photo, to: frameSize), depth: depth?.cropped(to: shown(photo, in: frameSize)))
        if isPreview { Recent.shared.keep(layers, of: key, for: needed, frameSize) }
        return layers
    }

    /// The 9:16 part of the photo that the frame shows, with only the pixels it needs. Every
    /// layer has this size, and a scene has up to five, so a whole 48 MP photo would not fit in
    /// memory. (Every scene covers the frame with a photo of exactly 9:16.)
    static func fitted(_ photo: CGImage, to frameSize: CGSize) -> CGImage {
        let w = Double(photo.width), h = Double(photo.height), ratio = Double(frameSize.width / frameSize.height)
        let cut = w / h > ratio ? CGSize(width: h * ratio, height: h) : CGSize(width: w, height: w / ratio)
        // A little more than the frame, for the zooms; 4K has enough as it is.
        let long = min(Double(cut.height), min(Double(frameSize.height) * 1.3, max(3200, Double(frameSize.height))))
        let k = long / Double(cut.height)
        let size = CGSize(width: max(1, (Double(cut.width) * k).rounded()), height: max(1, long.rounded()))
        guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return photo }
        ctx.interpolationQuality = .high
        ctx.draw(photo, in: FrameComposer.photoRect(photoSize: CGSize(width: w, height: h), in: size))
        return ctx.makeImage() ?? photo
    }

    /// The part of the photo that `fitted` keeps, in shares of it.
    private static func shown(_ photo: CGImage, in frameSize: CGSize) -> CGRect {
        let ratio = Double(frameSize.width / frameSize.height) / (Double(photo.width) / Double(photo.height))
        return ratio < 1 ? CGRect(x: (1 - ratio) / 2, y: 0, width: ratio, height: 1) : CGRect(x: 0, y: (1 - 1 / ratio) / 2, width: 1, height: 1 / ratio)
    }

    /// The same for a photo that is cut to the frame's shape already.
    static func make(_ needed: Set<PhotoLayer>, fitted photo: CGImage, depth: PhotoDepth?) -> SceneLayers {
        let input = CIImage(cgImage: photo)
        let extent = input.extent
        let width = extent.width
        let found = Finder.find(in: photo)
        var info = SceneInfo(photoSize: extent.size, subject: found.bounds, face: found.face, cover: found.cover)
        info.relief = Relief(parts: found.parts, depth: depth)
        var images: [PhotoLayer: CGImage] = [.photo: photo]
        let mask = found.mask.map { CIImage(cgImage: $0) }.map { mask in
            mask.transformed(by: CGAffineTransform(scaleX: extent.width / mask.extent.width, y: extent.height / mask.extent.height))
        }

        let plate = mask.map { fillBehind(input, mask: $0) } ?? input
        info.isBrightAbove = luma(of: plate, in: CGRect(x: 0, y: extent.height * 0.55, width: width, height: extent.height * 0.35)) > 0.7

        for layer in needed where layer != .photo {
            let image: CIImage?
            switch layer {
            case .photo: image = nil
            case .subject: image = mask.map { cutOut(input, $0) }
            case .litSubject: image = mask.map { cutOut(lit(input), $0) }
            case .subjectShadow:
                image = mask.map { mask in
                    cutOut(CIImage(color: .black).cropped(to: extent), mask)
                        .clampedToExtent().applyingGaussianBlur(sigma: width * 0.006).cropped(to: extent)
                }
            case .plate: image = mask == nil ? nil : plate
            case .softPlate: image = soften(plate, width * 0.016)
            case .farPlate: image = mask == nil ? nil : soften(plate, width * 0.0025)
            case .softPhoto: image = soften(input, width * 0.03)
            case .mono: image = mono(input)
            case .film: image = film(input)
            }
            if let image {
                images[layer] = context.createCGImage(image, from: extent, format: .BGRA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            }
        }
        return SceneLayers(info: info, images: images)
    }

    // MARK: Recipes

    private static func cutOut(_ image: CIImage, _ mask: CIImage) -> CIImage {
        let blend = CIFilter.blendWithMask()
        blend.inputImage = image
        blend.backgroundImage = CIImage(color: .clear).cropped(to: image.extent)
        blend.maskImage = tightened(mask)
        return (blend.outputImage ?? image).cropped(to: image.extent)
    }

    /// Pulls the mask's soft edge in a little, so no rim of the old background comes along.
    private static func tightened(_ mask: CIImage) -> CIImage {
        let f = CIFilter.colorMatrix()
        f.inputImage = mask
        let k: CGFloat = 1.5
        f.rVector = CIVector(x: k, y: 0, z: 0, w: 0)
        f.gVector = CIVector(x: 0, y: k, z: 0, w: 0)
        f.bVector = CIVector(x: 0, y: 0, z: k, w: 0)
        f.biasVector = CIVector(x: 1 - k, y: 1 - k, z: 1 - k, w: 0)
        let clamp = CIFilter.colorClamp()
        clamp.inputImage = f.outputImage
        return clamp.outputImage ?? mask
    }

    /// The background with the subject painted out: its colors flow in from all around. A
    /// blur of only the background's pixels (premultiplied, so the hole adds nothing), from
    /// wide to narrow, each laid over the last.
    private static func fillBehind(_ image: CIImage, mask: CIImage) -> CIImage {
        let extent = image.extent, width = extent.width
        let grown = CIFilter.morphologyMaximum()
        grown.inputImage = mask
        grown.radius = Float(max(2, width * 0.008))
        let hole = (grown.outputImage ?? mask).clampedToExtent().applyingGaussianBlur(sigma: width * 0.003).cropped(to: extent)
        let blend = CIFilter.blendWithMask()
        blend.inputImage = CIImage(color: .clear).cropped(to: extent)
        blend.backgroundImage = image
        blend.maskImage = hole
        guard let background = blend.outputImage?.cropped(to: extent) else { return image }

        var filled = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: extent)
        for sigma in [0.45, 0.2, 0.09, 0.04, 0.018, 0.008] {
            // Blurred alpha drops off inside the hole; raising it (the filter leaves the color
            // alone) lets each narrower blur take over sooner, so the fill stays close in color.
            let boost = CIFilter.colorMatrix()
            boost.inputImage = background.clampedToExtent().applyingGaussianBlur(sigma: width * sigma).cropped(to: extent)
            boost.aVector = CIVector(x: 0, y: 0, z: 0, w: sigma > 0.4 ? 40 : 2.4)
            let clamp = CIFilter.colorClamp()
            clamp.inputImage = boost.outputImage
            guard let layer = clamp.outputImage?.cropped(to: extent) else { continue }
            filled = layer.composited(over: filled)
        }
        return background.composited(over: filled).cropped(to: extent)
    }

    private static func soften(_ image: CIImage, _ sigma: Double) -> CIImage {
        image.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: image.extent)
    }

    private static func lit(_ image: CIImage) -> CIImage {
        let exposure = CIFilter.exposureAdjust()
        exposure.inputImage = image
        exposure.ev = 0.45
        let color = CIFilter.colorControls()
        color.inputImage = exposure.outputImage
        color.contrast = 1.1
        color.saturation = 1.06
        let sharp = CIFilter.unsharpMask()
        sharp.inputImage = (color.outputImage ?? image).clampedToExtent()
        sharp.radius = Float(image.extent.width * 0.004)
        sharp.intensity = 0.4
        return (sharp.outputImage ?? image).cropped(to: image.extent)
    }

    private static func mono(_ image: CIImage) -> CIImage {
        let noir = CIFilter.photoEffectTonal()
        noir.inputImage = image
        let color = CIFilter.colorControls()
        color.inputImage = noir.outputImage
        color.contrast = 1.12
        color.brightness = 0.01
        return (color.outputImage ?? image).cropped(to: image.extent)
    }

    private static func film(_ image: CIImage) -> CIImage {
        let extent = image.extent
        let warm = CIFilter.softLightBlendMode()
        warm.inputImage = CIImage(color: CIColor(red: 1, green: 0.667, blue: 0.376, alpha: 0.34)).cropped(to: extent)
        warm.backgroundImage = image
        let color = CIFilter.colorControls()
        color.inputImage = warm.outputImage
        color.saturation = 0.86
        // Black never goes all the way down on faded film.
        let lifted = CIFilter.screenBlendMode()
        lifted.inputImage = CIImage(color: CIColor(red: 0.107, green: 0.069, blue: 0.082)).cropped(to: extent)
        lifted.backgroundImage = color.outputImage
        let glow = CIFilter.screenBlendMode()
        glow.inputImage = halation(image)
        glow.backgroundImage = lifted.outputImage
        return (glow.outputImage ?? image).cropped(to: extent)
    }

    private static func halation(_ image: CIImage) -> CIImage {
        // Only what's above about 70% brightness, tinted red-orange and spread.
        let f = CIFilter.colorMatrix()
        f.inputImage = image
        let k: CGFloat = 2
        let row = CIVector(x: 0.3 * k, y: 0.55 * k, z: 0.15 * k, w: 0)
        f.rVector = row
        f.gVector = CIVector(x: row.x * 0.38, y: row.y * 0.38, z: row.z * 0.38, w: 0)
        f.bVector = CIVector(x: row.x * 0.16, y: row.y * 0.16, z: row.z * 0.16, w: 0)
        f.biasVector = CIVector(x: -0.7 * k, y: -0.7 * k * 0.38, z: -0.7 * k * 0.16, w: 0)
        let clamp = CIFilter.colorClamp()
        clamp.inputImage = f.outputImage
        return soften((clamp.outputImage ?? image).cropped(to: image.extent), image.extent.width * 0.022)
    }

    /// Mean brightness (0...1) of a part of the image, in Core Image coordinates.
    private static func luma(of image: CIImage, in rect: CGRect) -> Double {
        let average = CIFilter.areaAverage()
        average.inputImage = image
        average.extent = rect
        guard let output = average.outputImage else { return 0.5 }
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(output, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        return (0.299 * Double(pixel[0]) + 0.587 * Double(pixel[1]) + 0.114 * Double(pixel[2])) / 255
    }
}

// MARK: - Finding the subject

/// The layers of the last two photos previewed.
private final class Recent: @unchecked Sendable {
    static let shared = Recent()

    private struct Entry {
        let photo: CGImage, needed: Set<PhotoLayer>, size: CGSize, layers: SceneLayers
    }

    private let lock = NSLock()
    private var entries: [Entry] = []

    func layers(of photo: CGImage, for needed: Set<PhotoLayer>, _ size: CGSize) -> SceneLayers? {
        lock.withLock { entries.first { $0.photo === photo && $0.needed == needed && $0.size == size }?.layers }
    }

    func keep(_ layers: SceneLayers, of photo: CGImage, for needed: Set<PhotoLayer>, _ size: CGSize) {
        lock.withLock {
            entries.append(Entry(photo: photo, needed: needed, size: size, layers: layers))
            if entries.count > 2 { entries.removeFirst() }
        }
    }
}

private enum Finder {
    struct Found {
        var mask: CGImage?
        var bounds: CGRect?
        var cover: [Double] = []
        var face: CGRect?
        /// Which subject each cell of a `Relief` belongs to, from 1; 0 is the background.
        var parts = [UInt8](repeating: 0, count: Relief.columns * Relief.rows)
    }

    static func find(in photo: CGImage) -> Found {
        var found = Found()
        let handler = VNImageRequestHandler(cgImage: photo)
        let faces = VNDetectFaceRectanglesRequest()
        try? handler.perform([faces])
        if let face = faces.results?.map(\.boundingBox).max(by: { $0.width * $0.height < $1.width * $1.height }) {
            found.face = CGRect(x: face.minX, y: 1 - face.maxY, width: face.width, height: face.height)
        }

        let request = VNGenerateForegroundInstanceMaskRequest()
        guard (try? handler.perform([request])) != nil, let result = request.results?.first,
              let buffer = try? result.generateScaledMaskForImage(forInstances: result.allInstances, from: handler)
        else { return found }
        let image = CIImage(cvPixelBuffer: buffer)
        guard let mask = SubjectLayers.context.createCGImage(image, from: image.extent, format: .L8, colorSpace: CGColorSpaceCreateDeviceGray()),
              let shape = Self.shape(of: mask)
        else { return found }
        // A speck, or a "subject" that is the whole picture, gives nothing to pull apart.
        guard shape.share > 0.015, shape.share < 0.88 else { return found }
        // Something that hangs from the top edge and ends above the bottom is a building or a
        // tree, part of the scenery. (A close portrait may touch the top, but it reaches the bottom.)
        guard shape.bounds.minY > 0.01 || shape.bounds.maxY > 0.97 else { return found }
        found.mask = mask
        found.bounds = shape.bounds
        found.cover = shape.rows
        found.parts = parts(of: result.instanceMask)
        return found
    }

    /// The subject in the middle of each cell. `labels` numbers them, over the whole picture.
    private static func parts(of labels: CVPixelBuffer) -> [UInt8] {
        CVPixelBufferLockBaseAddress(labels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(labels, .readOnly) }
        let width = CVPixelBufferGetWidth(labels), height = CVPixelBufferGetHeight(labels), line = CVPixelBufferGetBytesPerRow(labels)
        guard let bytes = CVPixelBufferGetBaseAddress(labels)?.assumingMemoryBound(to: UInt8.self) else { return [UInt8](repeating: 0, count: Relief.columns * Relief.rows) }
        return (0..<Relief.rows).flatMap { row in
            (0..<Relief.columns).map { bytes[(2 * row + 1) * height / (2 * Relief.rows) * line + (2 * $0 + 1) * width / (2 * Relief.columns)] }
        }
    }

    /// The mask's bounds (fractions, y down) and the share of the picture it covers.
    private static func shape(of mask: CGImage) -> (bounds: CGRect, share: Double, rows: [Double])? {
        let side = 96
        var bytes = [UInt8](repeating: 0, count: side * side)
        guard let ctx = CGContext(data: &bytes, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        ctx.draw(mask, in: CGRect(x: 0, y: 0, width: side, height: side))
        var minX = side, maxX = -1, minY = side, maxY = -1, count = 0
        var rows = [Double](repeating: 0, count: side)
        for y in 0..<side {
            for x in 0..<side where bytes[y * side + x] > 127 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y); count += 1; rows[y] += 1 / Double(side)
            }
        }
        guard count > 0 else { return nil }
        let s = Double(side)
        return (CGRect(x: Double(minX) / s, y: Double(minY) / s, width: Double(maxX - minX + 1) / s, height: Double(maxY - minY + 1) / s),
                Double(count) / (s * s), rows)
    }
}
