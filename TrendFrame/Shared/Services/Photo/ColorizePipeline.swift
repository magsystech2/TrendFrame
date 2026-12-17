import Accelerate
import CoreGraphics
import CoreImage
import Foundation
#if canImport(CoreML)
import CoreML
#endif

// MARK: - The model boundary (addendum §C.2)

/// A colorizer that predicts CIE a*, b* from L*. Everything around it is model-independent:
/// the app plugs in `CoreMLColorizer`, the tests a stub.
protocol ABColorizer: Sendable {
    /// The side of the square input. The photo is squashed (not cropped) to it, the way these
    /// models are trained.
    var inputSide: Int { get }
    /// The widest aspect ratio (long side / short side) squashed as it is. A wider photo is
    /// reflect-padded on its short side to this aspect first, so the model never sees a
    /// panorama squashed into a square. nil squashes every photo.
    var maxInputAspect: Double? { get }
    /// `l`: `side`² values of L* in 0…100 (CIE, D65 white), row-major, top row first.
    /// Returns a* and b* planes in CIE units (D65), `side`² values each at the model's output
    /// side, top row first.
    func predictAB(l: [Float], side: Int) async throws -> (a: [Float], b: [Float], side: Int)
}

extension ABColorizer {
    var maxInputAspect: Double? { nil }
}

/// How a Core ML colorizer is called. The bundled model's values are `ddcolorTiny`, the one
/// place its tensor names are written.
struct ColorizerSpec: Codable, Hashable, Sendable {
    /// How L* is handed to the model.
    enum LEncoding: String, Codable, Hashable, Sendable {
        /// L* in 0…100.
        case l0to100
        /// L* − 50.
        case lCentered
        /// L* / 100.
        case l0to1
        /// "Gray RGB": the sRGB-encoded gray with that L* and a* = b* = 0, in 0…1 (OpenCV's
        /// Lab → RGB of (L*, 0, 0)), written to each of the model's 1 or 3 input channels.
        case grayRGB
    }

    /// What the model returns.
    enum OutputKind: Codable, Hashable, Sendable {
        /// Channel 0 is a*, channel 1 is b*; times `scale` they are CIE units.
        case abRegression(scale: Float)
    }

    /// A soft limit on the chroma C = √(a² + b²) of the prediction: up to `knee` it is
    /// unchanged, above it C' = knee + (limit − knee)·tanh((C − knee)/(limit − knee)), so it
    /// never exceeds `limit`; a and b are scaled by C'/C. It tames the rare garish outlier
    /// without touching ordinary colors.
    struct ChromaCap: Codable, Hashable, Sendable {
        var knee: Float
        var limit: Float
    }

    /// The model's resource name in the app bundle: `<name>.mlmodelc`, or else
    /// `<name>.mlpackage` (or `.mlmodel`), compiled on first use.
    var name: String
    /// Part of the compiled copy's key, with a fingerprint of the model's files.
    var version: String
    /// The side of the square input. The model's own input shape wins when they differ.
    var inputSide: Int
    var inputName: String
    var outputName: String
    var inputEncoding: LEncoding
    var output: OutputKind
    var chromaCap: ChromaCap?
    /// `ABColorizer.maxInputAspect`.
    var maxInputAspect: Double?
    /// "all", "cpuAndGPU", "cpuAndNeuralEngine" or "cpuOnly" (anything else means "all").
    var computeUnits: String

    /// DDColor-tiny (Kang et al., ICCV 2023; Apache-2.0), converted to Core ML with 8-bit
    /// palettized weights and Float32 compute. It sees the photo's L* as an sRGB-encoded gray
    /// image in 0…1 and returns a*, b* in OpenCV's float Lab (D65), unclamped.
    ///
    /// **To confirm when the model lands:** the tensor names, "gray" (1×1×512×512) and "ab"
    /// (1×2×512×512) in the converted package, are written here and nowhere else. If a name is
    /// missing but the model has a single input (or output), the adapter uses that one.
    ///
    /// The converter's notes ask for the soft chroma cap (knee 80, limit 100) and for
    /// reflect-padding photos wider than 1.5:1, which beat squashing on wide photos in its
    /// quality study.
    ///
    /// Compute units: "cpuAndGPU" (all 695 ops run on the GPU; Float32 never uses the Neural
    /// Engine), chosen at load time by `ColorizeModelStore.computeUnits(preferred:availableMemory:)`:
    /// below 1.5 GB of available memory the store loads it "cpuOnly" instead. Measured on an
    /// M3 Max: peak about 1.17 GB on the GPU (36 ms a prediction) and about 0.5 GB on the CPU
    /// (195 ms). Device numbers are unmeasured.
    static let ddcolorTiny = ColorizerSpec(
        name: "DDColorTiny", version: "1", inputSide: 512, inputName: "gray", outputName: "ab",
        inputEncoding: .grayRGB, output: .abRegression(scale: 1), chromaCap: ChromaCap(knee: 80, limit: 100),
        maxInputAspect: 1.5, computeUnits: "cpuAndGPU")
}

// MARK: - The pipeline (addendum §C.1)

/// The model's colors for one photo: a*, b* at the model's side for the whole input square.
/// Keep one per photo (§C.1 step 7): the preview (≤ 1536 px) and the full-size result
/// (≤ 3840 px) recombine the same ab with their own L*, so the preview's colors are the
/// generated colors and the model runs once.
struct ColorizeAB: Sendable {
    /// side² values each, CIE units (D65), top row first.
    let a: [Float]
    let b: [Float]
    let side: Int
    /// Where the photo lies in the model's square, in unit coordinates with y down: the whole
    /// square, or its middle when the photo was reflect-padded to `maxInputAspect`.
    let region: CGRect
}

/// Colorize, around any `ABColorizer`. It runs once on the photo the user picked, after Restore
/// when Restore is on (the model then sees a clean, full-range L* without dust or cracks):
///
/// 1. **L\***: the photo's luminance Y = 0.212671 R + 0.715160 G + 0.072169 B on linear sRGB.
/// 2. **Model input**: that luminance as sRGB-encoded gray, reflect-padded to the colorizer's
///    `maxInputAspect` when the photo is wider, squashed to `inputSide`² with Lanczos
///    (anti-aliased), and read back as Float with the top row first, then turned into L*.
/// 3. **Model call**: a*, b* planes at the model's side m.
/// 4. **Back to the photo's aspect**: the ab planes become a small image (a/256 + 0.5,
///    b/256 + 0.5) through `CIImage(bitmapData:)`, whose first row is the top row, so it is
///    not flipped. The photo's region of it is resized to the photo's aspect, long edge m.
/// 5. **Edge-aware upsampling**: `CIEdgePreserveUpsampleFilter`, guided by the photo (spatial
///    σ 5, luma σ 0.08), keeps colors inside luminance edges. `.bilinear` is the plain
///    alternative. With DDColor-tiny on 6 photos, the color error within 2 px of strong edges
///    was 17.2 against 17.7 for bilinear: a small gain, so edge-aware stays the default.
/// 6. **Recombination**: the full-resolution L* with a* and b* scaled by `saturation`, from
///    Lab back to sRGB with OpenCV's D65 formulas, linear RGB clipped to 0…1 as OpenCV does.
///
/// **Why not Core Image's Lab filters** (the addendum's `CIConvertRGBtoLab` and
/// `CIConvertLabToRGB`): they use the ICC's D50 white. Measured, sRGB red is Lab (54.29, 80.85,
/// 69.90) there against (53.24, 80.09, 67.20) in OpenCV's D65, and even L* differs for
/// saturated colors (pure blue 29.6 against 32.3). DDColor predicts D65 a*, b*; read as D50,
/// every color would shift. So the pipeline does OpenCV's math itself, with built-in filters
/// only (`LabD65`).
///
/// With a* = b* = 0 the output is the photo's own luminance, exactly: a gray photo comes back
/// unchanged (test K1). All math runs in `FinishContext.shared`, on sRGB-encoded values.
enum ColorizePipeline {
    enum Upsample: Sendable { case edgeAware, bilinear }

    /// Rows per strip of the full-size render (addendum §B.4, as Restore renders).
    static let stripRows = 256

    /// Steps 1–3: the model's a*, b* for `image` (upright sRGB, any size).
    ///
    /// Cancellation is checked before the model call, which then never runs (test K4), and
    /// after it: a call already running finishes and its result is dropped.
    static func predict(_ image: CGImage, model: any ABColorizer,
                        context: CIContext = FinishContext.shared) async throws -> ColorizeAB {
        try Task.checkCancellation()
        let n = model.inputSide
        guard n > 0, image.width > 0, image.height > 0 else { throw PhotoFixError.colorizeFailed }
        let input = modelInput(image, side: n, maxAspect: model.maxInputAspect, context: context)
        try Task.checkCancellation()
        let prediction: (a: [Float], b: [Float], side: Int)
        do {
            prediction = try await model.predictAB(l: input.l, side: n)
        } catch let error as PhotoFixError {
            throw error
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            if PhotoRestore.isBackgroundRefusal(error) { throw error }
            throw PhotoFixError.colorizeFailed
        }
        try Task.checkCancellation()
        let m = prediction.side, count = m * m
        guard m > 0, prediction.a.count == count, prediction.b.count == count,
              prediction.a.allSatisfy(\.isFinite), prediction.b.allSatisfy(\.isFinite)
        else { throw PhotoFixError.colorizeFailed }
        return ColorizeAB(a: prediction.a, b: prediction.b, side: m, region: input.region)
    }

    /// Steps 4–6: `image` colorized with `ab`, as an RGBA8 sRGB image of the same size.
    /// `image` can be any size of the photo `ab` was predicted for: the preview or the full size.
    ///
    /// Rendered in strips of 256 rows, so Core Image only holds one strip's intermediates; the
    /// result itself is 4 bytes per pixel (39 MB at 3840×2560). Cancellation is checked between
    /// strips and leaves no output.
    static func apply(_ ab: ColorizeAB, to image: CGImage, saturation: Double = 1, upsample: Upsample = .edgeAware,
                      context: CIContext = FinishContext.shared) throws -> CGImage {
        guard image.width > 0, image.height > 0 else { throw PhotoFixError.colorizeFailed }
        let graph = colorized(CIImage(cgImage: image), ab: ab, saturation: saturation, upsample: upsample)
        return try renderInStrips(graph, width: image.width, height: image.height, context: context)
    }

    /// Predict and apply at the photo's own size, with the model running once.
    static func colorize(_ image: CGImage, model: any ABColorizer, saturation: Double = 1,
                         upsample: Upsample = .edgeAware, context: CIContext = FinishContext.shared) async throws -> CGImage {
        let ab = try await predict(image, model: model, context: context)
        try Task.checkCancellation()
        return try apply(ab, to: image, saturation: saturation, upsample: upsample, context: context)
    }

    // MARK: Step 2: the model input

    /// L* (D65) of `image`, reflect-padded to `maxAspect` if it is wider, squashed to `side`²,
    /// row-major, top row first; and where the photo lies in that square.
    static func modelInput(_ image: CGImage, side n: Int, maxAspect: Double? = nil,
                           context: CIContext = FinishContext.shared) -> (l: [Float], region: CGRect) {
        let padding = Padding(width: image.width, height: image.height, maxAspect: maxAspect)
        let framed = padding.apply(to: gray(opaque(CIImage(cgImage: image))))
        let small = resampled(framed, to: CGSize(width: n, height: n), lanczos: true)
        var rgba = [Float](repeating: 0, count: n * n * 4)
        // No color space: the working space's values as they are. render(toBitmap:) writes the
        // top row first, which is the order the model reads.
        context.render(small, toBitmap: &rgba, rowBytes: n * 16, bounds: CGRect(x: 0, y: 0, width: n, height: n),
                       format: .RGBAf, colorSpace: nil)
        var l = [Float](repeating: 0, count: n * n)
        for i in 0..<(n * n) { l[i] = Float(LabD65.lightness(ofGray: Double(rgba[i * 4]))) }
        return (l, padding.region)
    }

    /// Reflect padding of the short side, so the padded frame's aspect is at most `maxAspect`.
    /// The padding is split evenly, and mirrors the photo without repeating its edge row
    /// (numpy's "reflect"), so the model sees plausible content instead of bars it would color.
    struct Padding {
        let width: Int, height: Int
        /// Rows added above and below, or columns left and right.
        let top: Int, bottom: Int, left: Int, right: Int

        init(width: Int, height: Int, maxAspect: Double?) {
            self.width = width
            self.height = height
            var top = 0, bottom = 0, left = 0, right = 0
            if let maxAspect, maxAspect >= 1, width > 0, height > 0 {
                if Double(width) > Double(height) * maxAspect {
                    let total = max(0, Int((Double(width) / maxAspect).rounded()) - height)
                    top = total / 2
                    bottom = total - top
                } else if Double(height) > Double(width) * maxAspect {
                    let total = max(0, Int((Double(height) / maxAspect).rounded()) - width)
                    left = total / 2
                    right = total - left
                }
            }
            (self.top, self.bottom, self.left, self.right) = (top, bottom, left, right)
        }

        /// The photo's rectangle in the padded frame, in unit coordinates with y down.
        var region: CGRect {
            let w = Double(width + left + right), h = Double(height + top + bottom)
            return CGRect(x: Double(left) / w, y: Double(top) / h, width: Double(width) / w, height: Double(height) / h)
        }

        /// `image` (the photo's extent, at the origin) padded, with the padded frame at the
        /// origin. Each pad is the photo flipped about its edge row's center, so pixel centers
        /// land on pixel centers and nothing is resampled. A pad deeper than the photo (wider
        /// than 4.5:1 at 1.5) continues with the far edge's pixels.
        func apply(to image: CIImage) -> CIImage {
            guard top + bottom + left + right > 0 else { return image }
            let w = CGFloat(width), h = CGFloat(height)
            let source = image.clampedToExtent()
            var framed = image
            func pad(_ flip: CGAffineTransform, _ rect: CGRect) {
                guard rect.width > 0, rect.height > 0 else { return }
                framed = source.transformed(by: flip).cropped(to: rect).composited(over: framed)
            }
            // Core Image's y axis points up: the top pad is above y = h.
            pad(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 2 * h - 1), CGRect(x: 0, y: h, width: w, height: CGFloat(top)))
            pad(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 1), CGRect(x: 0, y: -CGFloat(bottom), width: w, height: CGFloat(bottom)))
            pad(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 1, ty: 0), CGRect(x: -CGFloat(left), y: 0, width: CGFloat(left), height: h))
            pad(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 2 * w - 1, ty: 0), CGRect(x: w, y: 0, width: CGFloat(right), height: h))
            return framed.transformed(by: CGAffineTransform(translationX: CGFloat(left), y: CGFloat(bottom)))
        }
    }

    // MARK: Steps 4–6: the colorized graph

    /// The colorized photo as a Core Image graph over `photo`'s extent (at the origin). It keeps
    /// the photo's alpha.
    static func colorized(_ photo: CIImage, ab: ColorizeAB, saturation: Double, upsample: Upsample) -> CIImage {
        let extent = photo.extent
        let rgb = opaque(photo)
        let y = luminance(rgb.applyingFilter("CISRGBToneCurveToLinear"))
        let fy = LabD65.f(y, in: extent)
        // (fx, fy, fz) = (fy + a·s/500, fy, fy − b·s/200), with a and b decoded from the
        // upsampled ab image's (a/256 + 0.5, b/256 + 0.5).
        let k = 256 * saturation
        let abTerms = colorMatrix(upsampledAB(ab, guide: rgb, upsample: upsample),
                                  r: [k / 500, 0, 0], g: [0, 0, 0], b: [0, -k / 200, 0],
                                  bias: [-0.5 * k / 500, 0, 0.5 * k / 200])
        let g = LabD65.fInverse(add(fy, abTerms, in: extent), in: extent)
        // Linear RGB = Y + M·(Xn·(gx − gy), 0, Zn·(gz − gy)), where (gx, gy, gz) = (X/Xn, Y, Z/Zn)
        // through the same f⁻¹: with a* = b* = 0 the differences are exactly 0 and the photo's own
        // Y comes back untouched.
        let m = LabD65.chromaMatrix
        let linear = add(y, colorMatrix(g, r: m[0], g: m[1], b: m[2]), in: extent)
        let encoded = clamp(linear, min: 0, max: 1).applyingFilter("CILinearToSRGBToneCurve")
        // The photo's alpha back on (a no-op for an opaque photo).
        return encoded.applyingFilter("CISourceInCompositing", parameters: [kCIInputBackgroundImageKey: photo])
            .cropped(to: extent)
    }

    /// Steps 4–5: the a*, b* planes as an image over `guide`'s extent: R = a/256 + 0.5,
    /// G = b/256 + 0.5.
    static func upsampledAB(_ ab: ColorizeAB, guide: CIImage, upsample: Upsample) -> CIImage {
        let extent = guide.extent
        let m = ab.side
        var pixels = [Float](repeating: 0, count: m * m * 4)
        for i in 0..<(m * m) {
            pixels[i * 4] = ab.a[i] / 256 + 0.5
            pixels[i * 4 + 1] = ab.b[i] / 256 + 0.5
            pixels[i * 4 + 2] = 0.5
            pixels[i * 4 + 3] = 1
        }
        // The first row of the bitmap is the image's top row (measured: an extra flip put the
        // stub's sky at the bottom), the same order render(toBitmap:) wrote the input in.
        let square = CIImage(bitmapData: Data(bytes: pixels, count: pixels.count * 4), bytesPerRow: m * 16,
                             size: CGSize(width: m, height: m), format: .RGBAf, colorSpace: nil)
        let longEdge = max(extent.width, extent.height)
        guard upsample == .edgeAware, longEdge > CGFloat(m) else {
            return photoRegion(of: square, region: ab.region, to: extent.size)
        }
        // Un-squash: the photo's region at the photo's aspect, long edge m. Then up to full
        // size, guided by the photo.
        let small = photoRegion(of: square, region: ab.region,
                                to: CGSize(width: max(1, (extent.width * CGFloat(m) / longEdge).rounded()),
                                           height: max(1, (extent.height * CGFloat(m) / longEdge).rounded())))
        return guide.applyingFilter("CIEdgePreserveUpsampleFilter", parameters: [
            "inputSmallImage": small, "inputSpatialSigma": 5.0, "inputLumaSigma": 0.08,
        ]).cropped(to: extent)
    }

    /// `region` (unit coordinates, y down) of the square `image`, stretched to exactly `size`
    /// at the origin with linear sampling, edge pixels extended.
    static func photoRegion(of image: CIImage, region: CGRect, to size: CGSize) -> CIImage {
        let e = image.extent
        // The region in the image's own coordinates (Core Image's y axis points up).
        let r = CGRect(x: e.minX + region.minX * e.width, y: e.minY + (1 - region.maxY) * e.height,
                       width: region.width * e.width, height: region.height * e.height)
        guard r.width > 0, r.height > 0 else { return image.cropped(to: CGRect(origin: .zero, size: size)) }
        let sx = size.width / r.width, sy = size.height / r.height
        return image.clampedToExtent()
            .transformed(by: CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: -r.minX * sx, ty: -r.minY * sy))
            .cropped(to: CGRect(origin: .zero, size: size))
    }

    // MARK: Building blocks

    /// Encoded sRGB, unpremultiplied and opaque, clamped to 0…1 as OpenCV clips its input.
    static func opaque(_ image: CIImage) -> CIImage {
        clamp(image.unpremultiplyingAlpha().settingAlphaOne(in: image.extent), min: 0, max: 1)
    }

    /// Linear luminance Y (OpenCV's sRGB → XYZ row for Y) in all three channels.
    static func luminance(_ linear: CIImage) -> CIImage {
        let w = LabD65.yWeights
        return colorMatrix(linear, r: w, g: w, b: w)
    }

    /// The model's "gray RGB": the sRGB-encoded luminance in all three channels (OpenCV's
    /// Lab → RGB of (L*, 0, 0)).
    static func gray(_ opaque: CIImage) -> CIImage {
        luminance(opaque.applyingFilter("CISRGBToneCurveToLinear")).applyingFilter("CILinearToSRGBToneCurve")
    }

    static func colorMatrix(_ image: CIImage, r: [Double], g: [Double], b: [Double],
                            bias: [Double] = [0, 0, 0]) -> CIImage {
        image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: r[0], y: r[1], z: r[2], w: 0),
            "inputGVector": CIVector(x: g[0], y: g[1], z: g[2], w: 0),
            "inputBVector": CIVector(x: b[0], y: b[1], z: b[2], w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: bias[0], y: bias[1], z: bias[2], w: 0),
        ])
    }

    /// `image` × `scale` + `bias` on R, G and B.
    static func affine(_ image: CIImage, scale: Double, bias: Double) -> CIImage {
        colorMatrix(image, r: [scale, 0, 0], g: [0, scale, 0], b: [0, 0, scale], bias: [bias, bias, bias])
    }

    /// R, G and B clamped to `lo`…`hi`; alpha stays 0…1.
    static func clamp(_ image: CIImage, min lo: Double, max hi: Double) -> CIImage {
        image.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: lo, y: lo, z: lo, w: 0),
            "inputMaxComponents": CIVector(x: hi, y: hi, z: hi, w: 1),
        ])
    }

    /// `a + b` on R, G and B, opaque. `CIAdditionCompositing` also adds the alphas, so the alpha
    /// is set back to 1 at once, before any filter divides by it.
    static func add(_ a: CIImage, _ b: CIImage, in extent: CGRect) -> CIImage {
        a.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: b])
            .settingAlphaOne(in: extent)
    }

    /// Resampled to exactly `size` at the origin, edge pixels extended. Lanczos (anti-aliased)
    /// for the model input; linear otherwise.
    static func resampled(_ image: CIImage, to size: CGSize, lanczos: Bool) -> CIImage {
        let e = image.extent
        let target = CGRect(origin: .zero, size: size)
        let sx = size.width / e.width, sy = size.height / e.height
        if abs(sx - 1) < 1e-9, abs(sy - 1) < 1e-9, e.origin == .zero { return image.cropped(to: target) }
        let source = image.clampedToExtent()
        if lanczos {
            return source.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
                .applyingFilter("CILanczosScaleTransform", parameters: [
                    kCIInputScaleKey: sy, kCIInputAspectRatioKey: sx / sy,
                ]).cropped(to: target)
        }
        return source.transformed(by: CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: -e.minX * sx, ty: -e.minY * sy))
            .cropped(to: target)
    }

    /// Renders `image` (at the origin) into one RGBA8 sRGB bitmap, `stripRows` rows at a time,
    /// so Core Image allocates intermediates for one strip's region of interest only.
    /// Cancellation is checked before each strip.
    static func renderInStrips(_ image: CIImage, width w: Int, height h: Int, context: CIContext,
                               stripRows: Int = stripRows) throws -> CGImage {
        let rowBytes = w * 4
        guard let data = NSMutableData(length: rowBytes * h) else { throw PhotoFixError.outOfMemory }
        let destination = CIRenderDestination(bitmapData: data.mutableBytes, width: w, height: h,
                                              bytesPerRow: rowBytes, format: .RGBA8)
        destination.colorSpace = FinishContext.sRGB
        var top = 0
        while top < h {
            try Task.checkCancellation()
            let rows = min(stripRows, h - top)
            // Core Image's y axis points up and the bitmap's rows go down: the strip of rows
            // top..<top + rows is y = h − top − rows ..< h − top.
            let strip = CGRect(x: 0, y: h - top - rows, width: w, height: rows)
            do {
                try autoreleasepool {
                    _ = try context.startTask(toRender: image, from: strip, to: destination, at: strip.origin)
                        .waitUntilCompleted()
                }
            } catch {
                if PhotoRestore.isBackgroundRefusal(error) { throw error }
                throw PhotoFixError.colorizeFailed
            }
            top += rows
        }
        guard let provider = CGDataProvider(data: data),
              let result = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
                                   space: FinishContext.sRGB,
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw PhotoFixError.outOfMemory }
        return result
    }
}

// MARK: - OpenCV's float Lab (D65)

/// The Lab that DDColor was trained in: OpenCV's `cvtColor` on float images, sRGB with the D65
/// white and OpenCV's own constants. The CPU functions convert the model's small input; the
/// Core Image ones run the full-resolution recombination with built-in filters only.
enum LabD65 {
    /// Linear sRGB → Y (OpenCV's sRGB → XYZ, row Y).
    static let yWeights = [0.212671, 0.715160, 0.072169]
    /// The D65 white: Xn, Zn (Yn = 1).
    static let whiteX = 0.950456, whiteZ = 1.088754
    /// OpenCV's XYZ → linear sRGB.
    static let xyzToRGB: [[Double]] = [[3.240479, -1.53715, -0.498535],
                                       [-0.969256, 1.875991, 0.041556],
                                       [0.055648, -0.204043, 1.057311]]
    /// f's knee, (6/29)³ as OpenCV writes it, and the slope and offset of its linear part.
    static let t = 0.008856, slope = 7.787, offset = 16.0 / 116.0
    /// f(t) at the knee: f⁻¹'s knee.
    static let fKnee = slope * t + offset

    /// The rows applied to (gx, gy, gz) = (X/Xn, Y, Z/Zn): M·(Xn·(gx − gy), 0, Zn·(gz − gy)).
    static let chromaMatrix: [[Double]] = xyzToRGB.map { row in
        let x = row[0] * whiteX, z = row[2] * whiteZ
        return [x, -(x + z), z]
    }

    // CPU, for the model's input.

    static func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    static func encoded(_ v: Double) -> Double { v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }

    /// L* of an sRGB-encoded gray value.
    static func lightness(ofGray v: Double) -> Double {
        let y = linear(min(max(v, 0), 1))
        return y > t ? 116 * cbrt(y) - 16 : 903.3 * y
    }

    /// The sRGB-encoded gray with lightness `l` and a* = b* = 0.
    static func gray(lightness l: Double) -> Double {
        let y = l <= t * 903.3 ? l / 903.3 : pow((l + 16) / 116, 3)
        return encoded(min(max(y, 0), 1))
    }

    // Core Image, per channel, on images over `extent`.

    /// f(Y) = ∛max(Y, t) + slope·min(Y − t, 0): the cube root above the knee and OpenCV's line
    /// below it, which meet there with the same value.
    static func f(_ y: CIImage, in extent: CGRect) -> CIImage {
        let root = ColorizePipeline.clamp(y, min: t, max: 1e4).applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1.0 / 3])
        let line = ColorizePipeline.clamp(ColorizePipeline.affine(y, scale: slope, bias: -slope * t), min: -1e4, max: 0)
        return ColorizePipeline.add(root, line, in: extent)
    }

    /// f⁻¹(v) = max(v, knee)³ + (min(v, knee) − knee)/slope: the cube above the knee and the
    /// line below it.
    static func fInverse(_ v: CIImage, in extent: CGRect) -> CIImage {
        let cube = CIVector(x: 0, y: 0, z: 0, w: 1)
        let cubed = ColorizePipeline.clamp(v, min: fKnee, max: 1e4).applyingFilter("CIColorPolynomial", parameters: [
            "inputRedCoefficients": cube, "inputGreenCoefficients": cube, "inputBlueCoefficients": cube,
            "inputAlphaCoefficients": CIVector(x: 0, y: 1, z: 0, w: 0),
        ])
        let line = ColorizePipeline.affine(ColorizePipeline.clamp(v, min: -1e4, max: fKnee),
                                           scale: 1 / slope, bias: -fKnee / slope)
        return ColorizePipeline.add(cubed, line, in: extent)
    }
}

// MARK: - The Core ML adapter (addendum §C.2)

#if canImport(CoreML)
/// Runs a Core ML colorizer behind `ABColorizer`: it encodes L* as `spec.inputEncoding` says,
/// calls the model, reads a*, b* back (channels 0 and 1 of the output, times the scale), and
/// applies the spec's chroma cap.
///
/// - The tensor names come from `spec`. When a name isn't in the model but the model has a
///   single input (or output), that one is used, so a renamed tensor doesn't hide Colorize.
/// - The input is a multi-array of shape [1, C, n, n] (or [C, n, n], [n, n]) with C = 1 or 3,
///   in Float32, Float16 or Double; its side n wins over `spec.inputSide`. The output is a
///   multi-array of shape [1, 2, m, m] or [2, m, m], in any type and with any strides.
///
/// `@unchecked Sendable`: everything is set once in `init`, and `MLModel`'s async prediction
/// (iOS 17) may be called from any thread.
final class CoreMLColorizer: ABColorizer, @unchecked Sendable {
    let model: MLModel
    let spec: ColorizerSpec
    let inputSide: Int
    /// The names actually used, after the single-tensor fallback.
    let inputName: String
    let outputName: String
    private let inputShape: [Int]
    private let inputType: MLMultiArrayDataType
    private let channels: Int

    var maxInputAspect: Double? { spec.maxInputAspect }

    /// Throws `PhotoFixError.modelUnavailable` when the model's interface isn't one this adapter
    /// can feed: running it on other compute units wouldn't change that.
    init(model: MLModel, spec: ColorizerSpec, cpuFallbackURL: URL? = nil) throws {
        let description = model.modelDescription
        let inputs = description.inputDescriptionsByName, outputs = description.outputDescriptionsByName
        guard let input = inputs[spec.inputName] ?? (inputs.count == 1 ? inputs.values.first : nil),
              let output = outputs[spec.outputName] ?? (outputs.count == 1 ? outputs.values.first : nil),
              input.type == .multiArray, output.type == .multiArray,
              let constraint = input.multiArrayConstraint
        else { throw PhotoFixError.modelUnavailable }
        let shape = constraint.shape.map(\.intValue)
        let dims = shape.count
        guard dims >= 2, shape[dims - 1] > 0, shape[dims - 1] == shape[dims - 2],
              shape.dropLast(3).allSatisfy({ $0 == 1 }),
              [MLMultiArrayDataType.float32, .float16, .double].contains(constraint.dataType)
        else { throw PhotoFixError.modelUnavailable }
        let channels = dims >= 3 ? shape[dims - 3] : 1
        guard channels == 1 || channels == 3 else { throw PhotoFixError.modelUnavailable }
        self.model = model
        self.spec = spec
        self.inputSide = shape[dims - 1]
        self.inputName = input.name
        self.outputName = output.name
        self.inputShape = shape
        self.inputType = constraint.dataType
        self.channels = channels
        self.cpuFallbackURL = cpuFallbackURL
    }

    /// The compiled model to load on the CPU if a prediction on the GPU fails (nil: the model
    /// already runs on the CPU, or there is nothing to fall back to).
    private let cpuFallbackURL: URL?
    private let fallbackLock = NSLock()
    private var cpuModel: MLModel?

    /// The CPU copy, loaded once on the first fallback.
    private func cpuFallbackModel() async -> MLModel? {
        guard let cpuFallbackURL else { return nil }
        if let loaded = cachedCPUModel() { return loaded }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        guard let model = try? await MLModel.load(contentsOf: cpuFallbackURL, configuration: configuration) else { return nil }
        return storeCPUModel(model)
    }

    // Plain functions, so the lock is never held across a suspension point.
    private func cachedCPUModel() -> MLModel? {
        fallbackLock.lock()
        defer { fallbackLock.unlock() }
        return cpuModel
    }

    /// Keeps the first CPU copy when two predictions fall back at once.
    private func storeCPUModel(_ model: MLModel) -> MLModel {
        fallbackLock.lock()
        defer { fallbackLock.unlock() }
        if let existing = cpuModel { return existing }
        cpuModel = model
        return model
    }

    func predictAB(l: [Float], side: Int) async throws -> (a: [Float], b: [Float], side: Int) {
        guard side == inputSide, l.count == side * side else { throw PhotoFixError.colorizeFailed }
        let features = try MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(multiArray: try makeInput(l))])
        let result: MLFeatureProvider
        do {
            result = try await model.prediction(from: features)
        } catch {
            // A GPU prediction that fails runs once more on the CPU. Cancellation and the GPU's
            // background refusal pass through: the session runs the work again when active.
            if error is CancellationError || Task.isCancelled || PhotoRestore.isBackgroundRefusal(error) { throw error }
            guard let cpu = await cpuFallbackModel() else { throw error }
            result = try await cpu.prediction(from: features)
        }
        guard let array = result.featureValue(for: outputName)?.multiArrayValue,
              let planes = Self.abPlanes(array)
        else { throw PhotoFixError.colorizeFailed }
        var a = planes.a, b = planes.b
        if case .abRegression(let scale) = spec.output, scale != 1 {
            vDSP.multiply(scale, a, result: &a)
            vDSP.multiply(scale, b, result: &b)
        }
        if let cap = spec.chromaCap { Self.softCap(&a, &b, cap) }
        return (a, b, planes.side)
    }

    /// Channels 0 and 1 of an output of shape [1, 2, m, m] or [2, m, m], as contiguous Float
    /// planes. Float32 is copied straight through its strides (`MLShapedArray`'s conversion
    /// costs about 25 ms for 2×512², measured by the converter); other types convert.
    static func abPlanes(_ array: MLMultiArray) -> (a: [Float], b: [Float], side: Int)? {
        let shape = array.shape.map(\.intValue), dims = shape.count
        guard dims >= 3, shape[dims - 3] == 2, shape[dims - 1] > 0, shape[dims - 1] == shape[dims - 2],
              shape.dropLast(3).allSatisfy({ $0 == 1 })
        else { return nil }
        let m = shape[dims - 1], plane = m * m
        if array.dataType == .float32 {
            var a = [Float](repeating: 0, count: plane), b = a
            // Through the base address: a row-padded array's storage is longer than its count.
            array.withUnsafeBytes { raw in
                let src = raw.baseAddress!.assumingMemoryBound(to: Float.self)
                let strides = array.strides.map(\.intValue)
                let cs = strides[dims - 3], ys = strides[dims - 2], xs = strides[dims - 1]
                for y in 0..<m {
                    for x in 0..<m {
                        let i = y * ys + x * xs
                        a[y * m + x] = src[i]
                        b[y * m + x] = src[cs + i]
                    }
                }
            }
            return (a, b, m)
        }
        let scalars = MLShapedArray<Float>(converting: array).scalars
        guard scalars.count >= 2 * plane else { return nil }
        return (Array(scalars[0..<plane]), Array(scalars[plane..<(2 * plane)]), m)
    }

    /// `ColorizerSpec.ChromaCap` on every pixel.
    static func softCap(_ a: inout [Float], _ b: inout [Float], _ cap: ColorizerSpec.ChromaCap) {
        let range = max(cap.limit - cap.knee, 1e-3)
        for i in a.indices {
            let c = (a[i] * a[i] + b[i] * b[i]).squareRoot()
            guard c > cap.knee else { continue }
            let k = (cap.knee + range * tanh((c - cap.knee) / range)) / c
            a[i] *= k
            b[i] *= k
        }
    }

    /// The model's input: L* encoded per the spec, written to every channel.
    private func makeInput(_ l: [Float]) throws -> MLMultiArray {
        let values: [Float]
        switch spec.inputEncoding {
        case .l0to100: values = l
        case .lCentered: values = l.map { $0 - 50 }
        case .l0to1: values = l.map { $0 / 100 }
        case .grayRGB: values = l.map { Float(LabD65.gray(lightness: Double($0))) }
        }
        let array = try MLMultiArray(shape: inputShape.map { NSNumber(value: $0) }, dataType: inputType)
        let n = inputSide, channels = channels
        array.withUnsafeMutableBytes { raw, strides in
            /// Writes `plane` (n² values, row-major) to every channel, following the array's strides.
            func fill<T>(_ plane: [T]) {
                let p = raw.baseAddress!.assumingMemoryBound(to: T.self)
                let dims = strides.count
                let channelStride = dims >= 3 ? strides[dims - 3] : 0
                let rowStride = strides[dims - 2], columnStride = strides[dims - 1]
                for c in 0..<channels {
                    for y in 0..<n {
                        let start = c * channelStride + y * rowStride
                        for x in 0..<n { p[start + x * columnStride] = plane[y * n + x] }
                    }
                }
            }
            switch inputType {
            case .double: fill(values.map(Double.init))
            case .float16: fill(Self.halfBits(values))
            default: fill(values)
            }
        }
        return array
    }

    /// IEEE 754 half-precision bits of `values` (round to nearest even), in one vImage pass and
    /// without the `Float16` type, which Intel Macs lack.
    static func halfBits(_ values: [Float]) -> [UInt16] {
        var input = values
        var output = [UInt16](repeating: 0, count: values.count)
        input.withUnsafeMutableBytes { src in
            output.withUnsafeMutableBytes { dst in
                var s = vImage_Buffer(data: src.baseAddress, height: 1, width: vImagePixelCount(values.count), rowBytes: src.count)
                var d = vImage_Buffer(data: dst.baseAddress, height: 1, width: vImagePixelCount(values.count), rowBytes: dst.count)
                _ = vImageConvert_PlanarFtoPlanar16F(&s, &d, vImage_Flags(kvImageNoFlags))
            }
        }
        return output
    }
}

extension ColorizerSpec {
    /// `computeUnits` for `MLModelConfiguration`; anything unknown means `.all`.
    var mlComputeUnits: MLComputeUnits {
        switch computeUnits {
        case "cpuOnly": .cpuOnly
        case "cpuAndGPU": .cpuAndGPU
        case "cpuAndNeuralEngine": .cpuAndNeuralEngine
        default: .all
        }
    }
}
#endif
