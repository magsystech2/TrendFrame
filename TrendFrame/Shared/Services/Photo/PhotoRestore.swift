import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Metal

// MARK: - Result

/// What Restore made of a photo.
enum RestoreResult: Sendable {
    /// The restored photo: the input's size, RGBA8 sRGB, opaque.
    case restored(CGImage)
    /// The photo doesn't look aged, or is too small to analyze. It is unchanged, and the card
    /// says "This photo already looks clean." instead of a silent no-op labeled "Restored".
    case alreadyClean

    /// The restored photo, or nil when the photo was already clean.
    var image: CGImage? {
        if case let .restored(image) = self { return image }
        return nil
    }
}

// MARK: - Restore

/// On-device Restore: makes an old, faded, dusty, scratched or cracked photo look new, with Core
/// Image and the CPU only (no ML, no network, no custom kernels). It runs once, on the user's own
/// photo on the template screen, when the user turns it on, and its output is the photo every
/// later step uses.
///
/// The steps, every size relative to the photo's long edge L:
/// 1. **Gate:** a photo that doesn't look aged (`PhotoAnalysis.looksAged`) comes back
///    `.alreadyClean`, untouched. Clean modern photos used to change by up to 34/255 on average.
/// 2. **Mono:** a black-and-white or toned print becomes neutral gray (Rec. 709 luma).
/// 3. **Defects:** dust, scratches and cracks are found by morphological top-hats against the
///    local texture level (`DefectDetector`, at ≤ 2048 px) and filled from their surroundings by
///    normalized convolution. Eyes are protected, since catchlights look like white dust.
/// 4. **Denoise:** grain and scan noise are averaged at 0.35× and upsampled again edge-aware.
/// 5. **Levels:** the 0.3% and 99.7% points stretch to 0.006 and 0.990, per channel (removing the
///    cast) only on color photos with a clear cast and lifted blacks.
/// 6. **Midtones:** a faded print's lifted midtones come down, then a gentle S.
/// 7. **Local contrast:** an edge-aware detail boost, so no halos.
/// 8. **Sharpen**, 9. **vibrance** for faded color prints, 10. mono again, and clamp.
///
/// **Memory.** Untiled, this graph peaks at about 250 bytes per pixel (+3 GB at 12 MP), enough to
/// get the app killed. Rendering it in strips is not enough on its own, because of how Core Image
/// holds memory (measured on an M3 Max):
/// - It keeps every intermediate texture in its context's pool, keyed by exact size, for about a
///   second after its last use, and `clearCaches()` doesn't free them any sooner. Strips of one
///   size reuse one set, but every stage with other sizes adds its own: the first strip port
///   peaked at +1.5–1.7 GB.
/// - A context that is released gives its pool back within about 20 ms.
/// - Large blurs make every strip's region of interest tall (σ 41 px adds about 250 rows), so
///   one complex graph holds dozens of large intermediates at once (+600 MB for the 2048 px mask).
///
/// So the work is split into **stages**, each rendered into a compact bitmap by a Core Image
/// context of its own (`stage`) that is released when the stage ends, and every full-size stage
/// renders in equal strips of ≤ 128 rows. The stages are the detection copy (≤ 2048 px), the
/// defect mask (`DefectDetector`, five small graphs at the detection size or a quarter of it,
/// 8-bit result), the filled photo (full size, 8-bit RGBA or half-float gray), the denoise copy
/// (≤ 1400 px), the local-contrast base (≤ 256 px) and the output (full size, RGBA8).
/// Cancellation is checked before every strip of every stage.
enum PhotoRestore {
    struct Options: Sendable {
        /// Long edge of the defect-detection pass. The mask is found at ≤ this size and upsampled;
        /// the fill itself runs at full size.
        var detectionSide: CGFloat = 2048
        /// Keep eye catchlights out of the defect mask (CIDetector face features; see
        /// `protectCatchlights`).
        var protectEyes = true
        var removeDefects = true
        var denoise = true
        var localContrast = true
        var sharpen = true
        /// Rows per strip of the fill and the smaller stages. 128 rows of a 3840 px photo is 1.9 MB
        /// of output and a few milliseconds of GPU work: the cancellation latency.
        var stripRows = 128
        /// Rows per strip of the output stage, whose graph holds the most intermediates per row:
        /// 64 rows instead of 128 lower the peak by about 35 MB at 3840 × 2560.
        var outputStripRows = 64
    }

    // MARK: Entry points

    /// Restores `image` (upright, sRGB, long edge ≤ 3840, as `ImageLoader.renderable` makes it)
    /// on a detached task at user-initiated priority, and forwards cancellation to it: a cancel
    /// lands before the next strip and throws `CancellationError`, with no output.
    ///
    /// Must run while the app is in the foreground: iOS refuses GPU work in the background. See
    /// `isBackgroundRefusal(_:)`.
    static func restore(_ image: CGImage, analysis: PhotoAnalysis, options: Options = Options()) async throws -> RestoreResult {
        let work = Task.detached(priority: .userInitiated) {
            try restoreBlocking(image, analysis: analysis, options: options)
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    /// The same, synchronously, on the calling thread. It checks the current task's cancellation
    /// before every strip. `analysis` should be `PhotoAnalysis.analyze(image)`; one that wasn't
    /// measured, or was measured on a photo of another size, is measured again here.
    ///
    /// - Parameters:
    ///   - context: nil (the default) gives every stage a context of its own, released when the
    ///     stage ends, which is what bounds the memory. Tests pass one to compare.
    ///   - onStrip: called before strip k of the n strips of the output stage (tests use it).
    static func restoreBlocking(_ image: CGImage, analysis given: PhotoAnalysis, options o: Options = Options(),
                                context: CIContext? = nil, onStrip: ((Int, Int) -> Void)? = nil) throws -> RestoreResult {
        // 1. The gate. Too-small photos are never analyzed, and clean ones are left alone.
        guard min(image.width, image.height) >= PhotoAnalysis.minimumSide else { return .alreadyClean }
        try Task.checkCancellation()
        let a = given.isMeasured && given.width == image.width && given.height == image.height
            ? given : try PhotoAnalysis.measure(image, context: context)
        guard a.looksAged else { return .alreadyClean }
        return .restored(try restoredImage(image, analysis: a, options: o, context: context, onStrip: onStrip))
    }

    /// Steps 2–10 without the gate, on a photo of at least 256 px whose `analysis` was measured
    /// on it: always a new image. Tests use it to see what Restore would do to a clean photo.
    static func restoredImage(_ image: CGImage, analysis a: PhotoAnalysis, options o: Options = Options(),
                              context: CIContext? = nil, onStrip: ((Int, Int) -> Void)? = nil) throws -> CGImage {
        let input = opaque(CIImage(cgImage: image))
        let extent = input.extent
        let L = max(extent.width, extent.height)
        let mono = a.restoreAsMono
        let fade = a.fadeScore
        let rows = max(16, o.stripRows)

        // 2. Mono prints become neutral gray first, so neither the detector nor the fill sees a tint.
        let photo = mono ? monoImage(input) : input

        // 5. Levels: per channel only on a color photo with a clear cast and lifted blacks, which
        //    removes the cast. Otherwise one common luma stretch, so a green-dominated photo keeps
        //    its greens and a mono print stays neutral.
        let perChannel = !mono && a.castStrength > 0.08 && a.blackPoint > 0.04
        let lv = levels(a, perChannel: perChannel)

        // 3. Defects: dust, scratches, cracks, scuffs. The detector works on a ≤ 2048 px copy read
        //    from the photo once, and its mask is rendered into an 8-bit image (≤ 4 MB) that the
        //    fill reads. The fill's wide field (σ 0.005·L, used only where a defect is too wide for
        //    the narrow one) is smooth, so it is computed on that copy too and stretched back.
        // 4. The denoise copy: the photo at 0.35× (≤ 1400 px). With defects, it is the detection
        //    copy filled the same way, scaled down, so it doesn't read the full-size photo again.
        // 7. The local-contrast base: the luma at 256 px, blurred, rendered from the denoise copy
        //    with the same levels and midtones. Both are per-pixel and the base is a heavy blur,
        //    so the copy gives the base the full-size photo would.
        // Stages: the detection copy and the eyes; the detector (five stages of its own); the wide
        // field, the denoise copy and the base. One context for all of them held +110 MB more.
        let removeDefects = o.removeDefects && a.damageScore >= 0.03
        let copySize = scaledSize(extent.size, scale: min(0.35, 1400 / L))
        let smallFormat: CIFormat = mono ? .Lh : .RGBAh
        var defects: (mask: CIImage, wide: CIImage, denoise: CIImage)?
        var small: CIImage?
        if removeDefects {
            let detSize = scaledSize(extent.size, longEdge: min(L, o.detectionSide))
            let Ld = max(detSize.width, detSize.height)
            let (detCopy, eyes) = try stage(context) { ctx -> (CIImage, [EyeDisc]) in
                let detCopy = try materialize(scaled(photo, to: detSize), format: mono ? .Lh : .RGBAh, rows: rows, context: ctx)
                return (detCopy, o.protectEyes ? eyeDiscs(in: detCopy, context: ctx) : [])
            }
            let mask = try DefectDetector.mask(of: detCopy, range: max(0.3, a.hiY - a.loY), mono: mono,
                                               protecting: eyes, rows: rows, context: context)
            try stage(context) { ctx in
                let wide = try materialize(farField(detCopy, mask: mask, longEdge: Ld), format: mono ? .Lh : .RGBAh,
                                           rows: rows, context: ctx)
                small = try materialize(scaled(fill(detCopy, mask: mask, longEdge: Ld, far: wide), to: copySize),
                                        format: smallFormat, rows: rows, context: ctx)
                // The denoise over the filled defects: the mask grown by 0.002·L and feathered,
                // at full strength (see step 4).
                let grown = mask.clampedToExtent()
                    .applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: max(1.0, 0.002 * Ld)])
                    .applyingGaussianBlur(sigma: max(1.0, 0.001 * Ld)).cropped(to: mask.extent)
                let denoiseMask = try materialize(gain(clamp(gain(grown, 2)), Self.denoiseAmount), format: .L8,
                                                  rows: rows, context: ctx)
                defects = (mask, wide, denoiseMask)
            }
        }
        let (copy, base) = try stage(context) { ctx -> (CIImage, CIImage?) in
            let copy = try small ?? materialize(scaled(photo, to: copySize), format: smallFormat, rows: rows, context: ctx)
            guard o.localContrast else { return (copy, nil) }
            var b = colorMatrix(copy, scale: lv.scale, bias: lv.bias)
            if fade > 0.05 { b = midtones(b, analysis: a) }
            let y256 = scaled(luma(b), to: scaledSize(extent.size, longEdge: min(L, 256)))
            let blurred = y256.clampedToExtent().applyingGaussianBlur(sigma: 2.5).cropped(to: y256.extent)
            return (copy, try materialize(blurred, format: .Lh, rows: 1024, context: ctx))
        }

        // Stage 2: the fill, rendered once at full size into `filled`; the output reads that
        // bitmap, so the fill's blurs are never part of its graph. Gray photos keep their
        // half-float precision in half the memory of 8-bit RGBA; color photos are 8-bit, which
        // leaves every unmasked pixel exactly as it was.
        var filled = photo
        if let defects {
            filled = try stage(context) { ctx in
                try materialize(fill(photo, mask: upsampled(defects.mask, to: extent), longEdge: L,
                                     far: upsampled(defects.wide, to: extent)),
                                format: mono ? .Lh : .RGBA8, rows: rows, context: ctx)
            }
        }

        // Stage 3: the output graph, on the filled photo.
        // 4. Denoise first (grain, scan noise), before any stretch or sharpening can amplify it.
        //    Its strength follows the measured grain (`denoiseStrength`): at the spec's fixed 75%,
        //    a photo without grain lost most of its skin texture. Over the filled defects (and
        //    their fringe) it is always at full strength: it smooths what is left of their edges.
        var img = filled
        if o.denoise {
            var amount = CIImage(color: gray(Self.denoiseAmount * denoiseStrength(grain: a.grain))).cropped(to: extent)
            if let defects {
                amount = upsampled(defects.denoise, to: extent)
                    .applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: amount])
            }
            img = denoise(img, small: copy, longEdge: L, amount: amount)
        }
        // 5. Levels.
        img = colorMatrix(img, scale: lv.scale, bias: lv.bias)
        // 6. Midtones, proportional to the fade.
        if fade > 0.05 { img = midtones(img, analysis: a) }
        // 7. Edge-aware local contrast, gain 0.15…0.45 with the fade.
        if let base { img = addDetail(img, base: base, gain: 0.15 + 0.30 * fade) }
        // 8. Sharpen: unsharp mask, radius 0.0006·L, mild.
        if o.sharpen {
            img = img.applyingFilter("CIUnsharpMask", parameters: [
                kCIInputRadiusKey: max(0.8, 0.0006 * L), kCIInputIntensityKey: 0.25,
            ])
        }
        // 9. Faded color prints lose saturation: vibrance, which spares already saturated colors
        //    and skin, up to 0.4.
        if !mono && fade > 0.05 {
            img = img.applyingFilter("CIVibrance", parameters: ["inputAmount": 0.4 * fade])
        }
        // 10. Mono out, then clamp, and render the full size in strips.
        if mono { img = monoImage(img) }
        let graph = clamp(img).cropped(to: extent)
        return try stage(context) { ctx in
            try renderImage(graph, rows: max(16, o.outputStripRows), context: ctx, onStrip: onStrip)
        }
    }

    /// Whether `error` is the GPU refusing work because the app is in the background: Metal's
    /// `MTLCommandBufferError.notPermitted` (code 7), here or in an underlying error. That means
    /// "run again when active", never a failure. (Unverified on a device: a refused render may
    /// also come back without an error, so a restore that overlapped a move to the background
    /// should be run again anyway.)
    static func isBackgroundRefusal(_ error: Error) -> Bool {
        var next: NSError? = error as NSError
        while let e = next {
            if e.domain == "MTLCommandBufferErrorDomain" && e.code == 7 { return true }
            next = e.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    // MARK: - Steps

    /// The levels as a per-channel scale and bias: the 0.3% point maps to 0.006 and the 99.7%
    /// point to 0.990, never stretched more than 3× (noise) and never compressed.
    static func levels(_ a: PhotoAnalysis, perChannel: Bool) -> (scale: SIMD3<Double>, bias: SIMD3<Double>) {
        let b0 = 0.006, w0 = 0.990
        let lo = perChannel ? a.lo : SIMD3(repeating: a.loY)
        let hi = perChannel ? a.hi : SIMD3(repeating: a.hiY)
        var scale = SIMD3<Double>(repeating: 1), bias = SIMD3<Double>(repeating: 0)
        for c in 0..<3 {
            let k = min(3.0, max(1.0, (w0 - b0) / max(hi[c] - lo[c], 1e-3)))
            scale[c] = k
            // lo → b0. When the range already fills [b0, w0] (k = 1), only shift down, if at all.
            bias[c] = k == 1 ? max(-lo[c], min(0, b0 - lo[c])) : b0 - lo[c] * k
        }
        return (scale, bias)
    }

    /// A faded print also has lifted midtones. A gamma pulls the mean toward 0.46, at most ±25%
    /// and scaled by min(1, 1.5·fade); then a gentle S (slope ≥ 0.8 at the ends, so no crushed
    /// shadows), as an exact polynomial on encoded values.
    static func midtones(_ image: CIImage, analysis a: PhotoAnalysis) -> CIImage {
        let fade = a.fadeScore
        let meanAfter = min(max((a.meanY - a.loY) / max(a.hiY - a.loY, 1e-3), 0.05), 0.95)
        var gamma = log(0.46) / log(meanAfter)
        gamma = 1 + (min(max(gamma, 0.8), 1.25) - 1) * min(1, fade * 1.5)
        let s = 0.20 * fade
        let p = CIVector(x: 0, y: 1 - s, z: 3 * s, w: -2 * s)
        return image
            .applyingFilter("CIGammaAdjust", parameters: ["inputPower": gamma])
            .applyingFilter("CIColorPolynomial", parameters: [
                "inputRedCoefficients": p, "inputGreenCoefficients": p, "inputBlueCoefficients": p,
                "inputAlphaCoefficients": CIVector(x: 0, y: 1, z: 0, w: 0),
            ])
    }

    /// Fills `mask` (1 = defect) from the surroundings by normalized convolution: blur(I·W) /
    /// blur(W) with W = 1 − mask. Core Image is premultiplied, so "I with alpha W", blurred and
    /// unpremultiplied, is exactly that quotient. The narrow radius (0.0012·L) keeps the fill
    /// local; where it has too little support (wide defects), the wide field (0.005·L,
    /// `farField`) takes over. `far` is that field if it was rendered already (at a smaller size
    /// and stretched back); otherwise it is computed here.
    static func fill(_ image: CIImage, mask: CIImage, longEdge L: CGFloat, far: CIImage? = nil) -> CIImage {
        let extent = image.extent
        let blurred = weighted(image, mask: mask).clampedToExtent()
            .applyingGaussianBlur(sigma: max(1.0, 0.0012 * L)).cropped(to: extent)
        let near = blurred.unpremultiplyingAlpha().settingAlphaOne(in: extent)
        // The narrow field's support (blurred alpha × 3) as a gray mask: full once a third of the
        // neighborhood is intact.
        let support = clamp(blurred.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 3),
            "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 3),
            "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 3),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ]))
        let filled = near.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: far ?? farField(image, mask: mask, longEdge: L), kCIInputMaskImageKey: support,
        ])
        return filled.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: mask,
        ]).cropped(to: extent)
    }

    /// The fill's wide field: the intact surroundings (alpha 1 − mask) blurred by 0.005·L and
    /// unpremultiplied, opaque. `L` is the long edge of `image` itself.
    static func farField(_ image: CIImage, mask: CIImage, longEdge L: CGFloat) -> CIImage {
        let extent = image.extent
        return weighted(image, mask: mask).clampedToExtent()
            .applyingGaussianBlur(sigma: max(2.0, 0.005 * L)).cropped(to: extent)
            .unpremultiplyingAlpha().settingAlphaOne(in: extent)
    }

    /// `image` with alpha 1 − mask: the intact pixels, the weights of the normalized convolution.
    static func weighted(_ image: CIImage, mask: CIImage) -> CIImage {
        image.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(), kCIInputMaskImageKey: invert(mask),
        ])
    }

    /// The denoise blend at full strength (the spec's 75%).
    static let denoiseAmount = 0.75

    /// How much of `denoiseAmount` a photo with this grain gets (`PhotoAnalysis.grain`): none up
    /// to 0.0025 (clean digital photos and portraits measured 0.0014–0.0035, mostly about 0.002),
    /// all from 0.0055 (the grainy bench prints measured 0.0039–0.0085 at 3072 px), linear between.
    static func denoiseStrength(grain: Double) -> Double {
        min(1, max(0, (grain - 0.0025) / 0.0030))
    }

    /// Edge-aware denoise: `small` (the photo at ≤ 0.35×, already rendered) upsampled with
    /// `CIEdgePreserveUpsampleFilter`, guided by the photo blurred by 0.0003·L, then blended in by
    /// `amount` (a gray mask, 0…1). Edges stay, grain averages out.
    static func denoise(_ image: CIImage, small: CIImage, longEdge L: CGFloat, amount: CIImage) -> CIImage {
        let extent = image.extent
        let guide = image.clampedToExtent().applyingGaussianBlur(sigma: max(0.6, 0.0003 * L)).cropped(to: extent)
        let smooth = guide.applyingFilter("CIEdgePreserveUpsampleFilter", parameters: [
            "inputSmallImage": small, "inputSpatialSigma": 1.5, "inputLumaSigma": 0.08,
        ]).cropped(to: extent)
        return smooth.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: amount,
        ])
    }

    /// The CLAHE stand-in: img + k·(Y − base), with Y the luma and `base` its local mean. `base`
    /// (the blurred luma at 256 px, already rendered) is upsampled with
    /// `CIEdgePreserveUpsampleFilter` guided by the full-size luma, so it follows strong edges and
    /// the boost makes no halos. The detail is added equally to R, G and B, so hues are kept.
    static func addDetail(_ image: CIImage, base small: CIImage, gain k: Double) -> CIImage {
        let extent = image.extent
        let y = luma(image)
        let base = y.applyingFilter("CIEdgePreserveUpsampleFilter", parameters: [
            "inputSmallImage": small, "inputSpatialSigma": 3.0, "inputLumaSigma": 0.10,
        ]).cropped(to: extent)
        return addSigned(image, plus: y, minus: base, gain: k)
    }

    /// image + k·(a − b), signed, with built-in blend modes only: pos = max(a − b, 0) and
    /// neg = max(b − a, 0) (`CISubtractBlendMode` clamps at 0), then (image + k·pos) − k·neg.
    static func addSigned(_ image: CIImage, plus a: CIImage, minus b: CIImage, gain k: Double) -> CIImage {
        let extent = image.extent
        let pos = gain(b.applyingFilter("CISubtractBlendMode", parameters: [kCIInputBackgroundImageKey: a]), k)
        let neg = gain(a.applyingFilter("CISubtractBlendMode", parameters: [kCIInputBackgroundImageKey: b]), k)
        let added = pos.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: image])
            .settingAlphaOne(in: extent)
        return neg.applyingFilter("CISubtractBlendMode", parameters: [kCIInputBackgroundImageKey: added]).cropped(to: extent)
    }

    // MARK: - Eyes

    /// An eye to keep out of the defect mask: catchlights are small white specks, exactly what the
    /// dust detector looks for.
    struct EyeDisc: Sendable, Equatable {
        /// In the coordinates of the image the eyes were found in (Core Image's, origin bottom-left).
        var center: CGPoint
        var radius: CGFloat
    }

    /// The eyes CIDetector (high accuracy) finds on a ≤ 1024 px copy of `image`, as discs of
    /// radius 0.14 × the face width, in `image`'s coordinates (origin bottom-left).
    static func eyeDiscs(in image: CIImage, context: CIContext) -> [EyeDisc] {
        let extent = image.extent
        let size = scaledSize(extent.size, longEdge: min(1024, max(extent.width, extent.height)))
        let k = extent.width / size.width
        guard let detector = CIDetector(ofType: CIDetectorTypeFace, context: context,
                                        options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else { return [] }
        var discs: [EyeDisc] = []
        for case let face as CIFaceFeature in detector.features(in: scaled(image, to: size)) {
            let r = 0.14 * face.bounds.width * k
            if face.hasLeftEyePosition {
                discs.append(EyeDisc(center: CGPoint(x: face.leftEyePosition.x * k, y: face.leftEyePosition.y * k), radius: r))
            }
            if face.hasRightEyePosition {
                discs.append(EyeDisc(center: CGPoint(x: face.rightEyePosition.x * k, y: face.rightEyePosition.y * k), radius: r))
            }
        }
        return discs
    }

    /// The luma around one eye, for `protectCatchlights`: the disc's bounding box, in whole
    /// pixels of the mask, top row first.
    struct EyePatch {
        var eye: EyeDisc
        /// The box's top-left pixel in the mask, counted from the top-left.
        var x0: Int, y0: Int, width: Int, height: Int
        var luma: [UInt8]
    }

    /// The patches of `luma` (extent at the origin) around `eyes`.
    static func eyePatches(_ luma: CIImage, _ eyes: [EyeDisc], context: CIContext) -> [EyePatch] {
        let extent = luma.extent
        return eyes.compactMap { eye in
            let box = CGRect(x: eye.center.x - eye.radius, y: eye.center.y - eye.radius,
                             width: 2 * eye.radius, height: 2 * eye.radius).integral.intersection(extent)
            guard !box.isNull, box.width >= 1, box.height >= 1 else { return nil }
            let patch = luma.cropped(to: box).transformed(by: CGAffineTransform(translationX: -box.minX, y: -box.minY))
            return EyePatch(eye: eye, x0: Int(box.minX), y0: Int(extent.height - box.maxY),
                            width: Int(box.width), height: Int(box.height), luma: readL8(patch, context: context))
        }
    }

    /// Clears the catchlights from a rendered 8-bit mask (top row first). In each eye disc, the
    /// mask's parts (8-connected, ≥ 1/8) that lie inside it are catchlights, reflections or the
    /// eye's own highlights, and are cleared with their faint fringe. A part that reaches the
    /// disc's rim and is brighter than the eye (a crack or a scratch showing the paper) is kept,
    /// so it is filled through the eye too, except in the iris (0.4 × the radius around the eye's
    /// center): a crack that runs over a catchlight joins it, and filling both would take the
    /// catchlight away. Clearing the whole disc (the prototype) left 60–90 px of a crack
    /// untouched next to each eye of a 640 × 960 portrait; now at most the iris's 35 px are.
    static func protectCatchlights(_ memory: UnsafeMutableRawPointer, height H: Int, bytesPerRow: Int,
                                   patches: [EyePatch]) {
        let m = memory.assumingMemoryBound(to: UInt8.self)
        for p in patches {
            let n = p.width * p.height
            let cx = Double(p.eye.center.x), cy = Double(H) - Double(p.eye.center.y), R = Double(p.eye.radius)
            func distance(_ q: Int) -> Double {
                let dx = Double(p.x0 + q % p.width) + 0.5 - cx, dy = Double(p.y0 + q / p.width) + 0.5 - cy
                return (dx * dx + dy * dy).squareRoot()
            }
            func value(_ q: Int) -> UInt8 { m[(p.y0 + q / p.width) * bytesPerRow + p.x0 + q % p.width] }
            var inDisc = [Bool](repeating: false, count: n)
            var discLuma: [UInt8] = []
            for q in 0..<n where distance(q) <= R { inDisc[q] = true; discLuma.append(p.luma[q]) }
            guard !discLuma.isEmpty else { continue }
            discLuma.sort()
            let median = Int(discLuma[discLuma.count / 2])

            // The parts: flood fill over the disc's mask pixels ≥ 32. `clear[id]`: all of it, or
            // (a crack) only in the iris.
            var label = [Int32](repeating: 0, count: n)
            var clear: [Bool] = [false]
            var stack: [Int] = []
            for seed in 0..<n where label[seed] == 0 && inDisc[seed] && value(seed) >= 32 {
                let id = Int32(clear.count)
                var rim = false, lumaSum = 0, count = 0
                label[seed] = id
                stack.append(seed)
                while let q = stack.popLast() {
                    if distance(q) > R - 1.5 { rim = true }
                    lumaSum += Int(p.luma[q]); count += 1
                    let i = q % p.width, j = q / p.width
                    for dj in -1...1 {
                        for di in -1...1 {
                            let ni = i + di, nj = j + dj
                            guard ni >= 0, nj >= 0, ni < p.width, nj < p.height else { continue }
                            let nq = nj * p.width + ni
                            guard label[nq] == 0, inDisc[nq], value(nq) >= 32 else { continue }
                            label[nq] = id
                            stack.append(nq)
                        }
                    }
                }
                clear.append(!(rim && lumaSum > count * median))
            }
            guard clear.count > 1 else { continue }

            // Clear them, with the pixels below 1/8 within 2 px (their feathered edge).
            let iris = 0.4 * R
            var cleared = [Bool](repeating: false, count: n)
            for q in 0..<n where label[q] > 0 && (clear[Int(label[q])] || distance(q) < iris) { cleared[q] = true }
            for q in 0..<n where inDisc[q] {
                let v = value(q)
                guard v > 0 else { continue }
                var hit = cleared[q]
                if !hit && v < 32 {
                    let i = q % p.width, j = q / p.width
                    search: for nj in max(0, j - 2)...min(p.height - 1, j + 2) {
                        for ni in max(0, i - 2)...min(p.width - 1, i + 2) where cleared[nj * p.width + ni] {
                            hit = true
                            break search
                        }
                    }
                }
                if hit { m[(p.y0 + q / p.width) * bytesPerRow + p.x0 + q % p.width] = 0 }
            }
        }
    }

    // MARK: - Helpers (PhotoAnalysis and DefectDetector use them too)

    static let lumaVector = CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0)

    /// Every channel becomes the Rec. 709 luma of the pixel.
    static func monoImage(_ image: CIImage) -> CIImage {
        image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": lumaVector, "inputGVector": lumaVector, "inputBVector": lumaVector,
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 0),
        ])
    }

    static func luma(_ image: CIImage) -> CIImage { monoImage(image) }

    /// The photo over black, like the renderer draws it: a photo with transparency is analyzed
    /// and restored as it shows in the video, and the result is opaque.
    static func opaque(_ image: CIImage) -> CIImage {
        image.composited(over: CIImage(color: gray(0)).cropped(to: image.extent))
    }

    static func invert(_ image: CIImage) -> CIImage {
        clamp(image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: -1, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: -1, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: -1, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: 0),
        ]))
    }

    static func gain(_ image: CIImage, _ k: Double, bias: Double = 0) -> CIImage {
        colorMatrix(image, scale: SIMD3(repeating: k), bias: SIMD3(repeating: bias))
    }

    static func colorMatrix(_ image: CIImage, scale: SIMD3<Double>, bias: SIMD3<Double>) -> CIImage {
        image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: scale.x, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: scale.y, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: scale.z, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: bias.x, y: bias.y, z: bias.z, w: 0),
        ])
    }

    static func clamp(_ image: CIImage) -> CIImage {
        image.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1),
        ])
    }

    /// An opaque gray in the working space (sRGB), so the value is used as is.
    static func gray(_ v: Double) -> CIColor {
        CIColor(red: v, green: v, blue: v, alpha: 1, colorSpace: FinishContext.sRGB) ?? CIColor(red: v, green: v, blue: v)
    }

    /// Resamples to exactly `size`, at the origin: Lanczos for downscales, linear for upscales.
    static func scaled(_ image: CIImage, to size: CGSize) -> CIImage {
        let e = image.extent
        let sx = size.width / e.width, sy = size.height / e.height
        let target = CGRect(origin: .zero, size: size)
        if abs(sx - 1) < 1e-9, abs(sy - 1) < 1e-9 { return image.cropped(to: target) }
        if sx < 1, sy < 1 {
            return image.clampedToExtent()
                .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: sy, kCIInputAspectRatioKey: sx / sy])
                .cropped(to: target)
        }
        return image.clampedToExtent().transformed(by: CGAffineTransform(scaleX: sx, y: sy)).cropped(to: target)
    }

    /// A small image stretched over `extent` (linear sampling).
    static func upsampled(_ image: CIImage, to extent: CGRect) -> CIImage {
        let e = image.extent
        if e.size == extent.size { return image }
        return image.clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: extent.width / e.width, y: extent.height / e.height))
            .cropped(to: extent)
    }

    /// `size` scaled so its long edge is `longEdge`, in whole pixels (at least 1).
    static func scaledSize(_ size: CGSize, longEdge: CGFloat) -> CGSize {
        scaledSize(size, scale: longEdge / max(size.width, size.height))
    }

    static func scaledSize(_ size: CGSize, scale s: CGFloat) -> CGSize {
        CGSize(width: max(1, (size.width * s).rounded()), height: max(1, (size.height * s).rounded()))
    }

    // MARK: - Stages and strips

    /// Runs one stage of the work with `context` or, when it is nil, with a Core Image context of
    /// its own that is released as soon as the stage ends. Releasing the context is what frees its
    /// texture pool (within about 20 ms); a context that lives on keeps every size it ever
    /// rendered for about a second.
    static func stage<T>(_ context: CIContext?, _ body: (CIContext) throws -> T) rethrows -> T {
        if let context { return try body(context) }
        return try autoreleasepool { try body(makeStageContext()) }
    }

    /// A context with `FinishContext.shared`'s options (non-linear sRGB working space, half-float
    /// intermediates, no cached intermediates) on the same GPU, so it renders the same values.
    /// Making one costs about 5 ms on an M3 Max.
    static func makeStageContext() -> CIContext {
        let options: [CIContextOption: Any] = [
            .workingColorSpace: FinishContext.sRGB,
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false,
            .name: "TrendFrame.restore",
        ]
        guard let device = MTLCreateSystemDefaultDevice() else { return CIContext(options: options) }
        return CIContext(mtlDevice: device, options: options)
    }

    /// Renders `image` (extent at the origin, whole pixels) into `memory`, top row first, in
    /// horizontal strips of equal height (≤ `rows`) from the top, waiting for each. Core Image then
    /// computes only one strip's region of interest at a time, blur margins included, and equal
    /// strips reuse one set of intermediate textures; the last strip ends at the bottom row and may
    /// overlap the one before it (those rows are rendered twice, identically). With `cancellable`,
    /// the current task's cancellation is checked before every strip and after the last one.
    static func renderStrips(_ image: CIImage, into memory: UnsafeMutableRawPointer, bytesPerRow: Int,
                             format: CIFormat, colorSpace: CGColorSpace?, rows: Int, context: CIContext,
                             cancellable: Bool = true, onStrip: ((Int, Int) -> Void)? = nil) throws {
        let w = Int(image.extent.width), h = Int(image.extent.height)
        guard w > 0, h > 0 else { return }
        let count = (h + max(1, rows) - 1) / max(1, rows)
        let stripRows = (h + count - 1) / count
        for k in 0..<count {
            if cancellable { try Task.checkCancellation() }
            onStrip?(k, count)
            let y0 = min(k * stripRows, h - stripRows), y1 = y0 + stripRows
            try autoreleasepool {
                let destination = CIRenderDestination(bitmapData: memory + y0 * bytesPerRow, width: w, height: stripRows,
                                                      bytesPerRow: bytesPerRow, format: format)
                destination.colorSpace = colorSpace
                // Core Image is bottom-up: rows y0..<y1 from the top are y h − y1..<h − y0.
                let strip = CGRect(x: 0, y: h - y1, width: w, height: stripRows)
                let task = try context.startTask(toRender: image, from: strip, to: destination, at: .zero)
                _ = try task.waitUntilCompleted()
            }
        }
        // A cancel that landed during the last strip still means no output.
        if cancellable { try Task.checkCancellation() }
    }

    static func bytesPerPixel(_ format: CIFormat) -> Int {
        switch format {
        case .L8, .R8: return 1
        case .Lh, .Rh: return 2
        case .RGBAh: return 8
        case .RGBAf: return 16
        default: return 4
        }
    }

    /// `image` rendered once, in strips, into a new buffer, returned as a bitmap-backed image at
    /// the origin. Values are kept as the working space has them (no color management), so a
    /// half-float copy is exact, and `.L8` or `.Lh` read back as gray. `edit` may change the
    /// pixels (top row first) before the buffer is wrapped.
    static func materialize(_ image: CIImage, format: CIFormat, rows: Int, context: CIContext,
                            cancellable: Bool = true,
                            edit: ((_ memory: UnsafeMutableRawPointer, _ bytesPerRow: Int) -> Void)? = nil) throws -> CIImage {
        let w = Int(image.extent.width), h = Int(image.extent.height)
        let bytesPerRow = (w * bytesPerPixel(format) + 63) / 64 * 64
        let memory = UnsafeMutableRawPointer.allocate(byteCount: bytesPerRow * h, alignment: 4096)
        do {
            try renderStrips(image, into: memory, bytesPerRow: bytesPerRow, format: format, colorSpace: nil,
                             rows: rows, context: context, cancellable: cancellable)
        } catch {
            memory.deallocate()
            throw error
        }
        edit?(memory, bytesPerRow)
        let data = Data(bytesNoCopy: memory, count: bytesPerRow * h, deallocator: .custom { p, _ in p.deallocate() })
        return CIImage(bitmapData: data, bytesPerRow: bytesPerRow, size: CGSize(width: w, height: h),
                       format: format, colorSpace: nil)
    }

    /// `image` rendered in strips into one RGBA8 sRGB buffer, wrapped as a `CGImage` without a copy.
    static func renderImage(_ image: CIImage, rows: Int, context: CIContext,
                            onStrip: ((Int, Int) -> Void)? = nil) throws -> CGImage {
        let w = Int(image.extent.width), h = Int(image.extent.height)
        let bytesPerRow = w * 4
        let memory = UnsafeMutableRawPointer.allocate(byteCount: bytesPerRow * h, alignment: 4096)
        do {
            try renderStrips(image, into: memory, bytesPerRow: bytesPerRow, format: .RGBA8, colorSpace: FinishContext.sRGB,
                             rows: rows, context: context, onStrip: onStrip)
        } catch {
            memory.deallocate()
            throw error
        }
        guard let provider = CGDataProvider(dataInfo: nil, data: memory, size: bytesPerRow * h, releaseData: { _, data, _ in
            UnsafeMutableRawPointer(mutating: data).deallocate()
        }) else {
            memory.deallocate()
            throw CocoaError(.featureUnsupported)
        }
        // From here on the provider owns the buffer and frees it with the image (or right away).
        guard let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                               space: FinishContext.sRGB,
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw CocoaError(.featureUnsupported) }
        return cg
    }

    // MARK: - Small readbacks (analysis)

    /// A small image's pixels as sRGB8 RGBA, top row first.
    static func readRGBA8(_ image: CIImage, context: CIContext) -> [UInt8] {
        let w = Int(image.extent.width), h = Int(image.extent.height)
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        context.render(image, toBitmap: &buf, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                       format: .RGBA8, colorSpace: FinishContext.sRGB)
        return buf
    }

    /// A small gray image as one byte per pixel, top row first.
    static func readL8(_ image: CIImage, context: CIContext) -> [UInt8] {
        let w = Int(image.extent.width), h = Int(image.extent.height)
        var buf = [UInt8](repeating: 0, count: w * h)
        context.render(image, toBitmap: &buf, rowBytes: w, bounds: CGRect(x: 0, y: 0, width: w, height: h),
                       format: .L8, colorSpace: nil)
        return buf
    }

    /// The mean of 8-bit values, 0…1.
    static func mean(_ values: [UInt8]) -> Double {
        guard !values.isEmpty else { return 0 }
        var sum = 0
        for v in values { sum += Int(v) }
        return Double(sum) / Double(values.count) / 255
    }
}

// MARK: - Defect detection

/// Dust, scratches, cracks and scuffs, as a 0…1 gray mask.
///
/// Bright residue TB = Y − open_r(Y) (white specks, cracks showing the paper, scuffs) and dark
/// residue TD = close_r(Y) − Y (dirt, hairs), with a disc of radius r = 0.0028·L: anything
/// narrower than about 0.0056·L. Real detail (grass, twigs, hair, sparkle) also leaves residue,
/// but with many neighbors, so the local texture level T = blur(min(residue, 0.08·range), 0.012·L)
/// raises the threshold there. A pixel is a defect when its residue beats 3.5·T + 0.045·range
/// (bright) or 5·T + 0.055·range (dark), ramping to full over 0.04·range. Saturated structures
/// on color photos and dense candidates (6–14% of a 0.02·L neighborhood) are rejected, then the
/// mask grows by 0.0012·L (a defect's soft fringe) and is feathered.
///
/// It renders in five small stages, each into a bitmap, rather than as one graph: in one graph
/// the two large blurs (σ 0.012·L and 0.02·L, 25 and 41 px at 2048) made every strip's region
/// of interest about 250 rows taller and the mask cost +600 MB. Both blurred fields are smooth,
/// so they are computed at a quarter of the detection size (Core Image's blur downsamples
/// internally at these sizes anyway) and stretched back linearly; the stages at the detection
/// size only have the morphology's few pixels of margin.
enum DefectDetector {
    /// The mask of `image` (the photo, or its gray version, at the detection size, extent at the
    /// origin), rendered into an 8-bit gray image of the same size.
    ///
    /// - Parameters:
    ///   - range: the print's tonal range. Faded prints have faint defects that the levels
    ///     stretch will amplify, so every threshold scales with it.
    ///   - mono: a gray photo, with no chroma gate. Color photos are gated: damage shows the paper
    ///     (near neutral) or dirt (near black), and saturated structures are not defects.
    ///   - eyes: eye discs (in `image`'s coordinates) whose catchlights are kept out of the mask
    ///     (`PhotoRestore.protectCatchlights`).
    ///   - context: as in `PhotoRestore.restoreBlocking`; nil gives each stage its own.
    ///   - cancellable: check the current task's cancellation before every strip.
    static func mask(of image: CIImage, range: Double, mono: Bool, protecting eyes: [PhotoRestore.EyeDisc] = [],
                     rows: Int = 128, context: CIContext? = nil, cancellable: Bool = true) throws -> CIImage {
        let rect = image.extent
        let Ld = max(rect.width, rect.height)
        let r = max(1.0, 0.0028 * Ld)
        // The blurred fields live on a grid this many times coarser (4 at 2048, 2 at 1024).
        let k = max(1, min(4, (Ld / 512).rounded(.down)))
        let lowSize = PhotoRestore.scaledSize(rect.size, scale: 1 / k)
        func materialize(_ i: CIImage, _ format: CIFormat) throws -> CIImage {
            try PhotoRestore.stage(context) {
                try PhotoRestore.materialize(i, format: format, rows: rows, context: $0, cancellable: cancellable)
            }
        }
        func minF(_ i: CIImage) -> CIImage {
            i.clampedToExtent().applyingFilter("CIMorphologyMinimum", parameters: [kCIInputRadiusKey: r]).cropped(to: rect)
        }
        func maxF(_ i: CIImage) -> CIImage {
            i.clampedToExtent().applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: r]).cropped(to: rect)
        }
        /// `i` blurred by `sigma` (in detection pixels) on the coarse grid, then stretched back.
        func smoothField(_ i: CIImage, sigma: CGFloat) throws -> CIImage {
            let low = PhotoRestore.scaled(i, to: lowSize)
            let blurred = low.clampedToExtent().applyingGaussianBlur(sigma: sigma / k).cropped(to: low.extent)
            return PhotoRestore.upsampled(try materialize(blurred, .Lh), to: rect)
        }

        // 1. The residues: white specks and cracks, and dark dirt and hairs.
        let y = PhotoRestore.luma(image)
        let tb = try materialize(y.applyingFilter("CIColorAbsoluteDifference", parameters: ["inputImage2": maxF(minF(y))]), .Lh)
        let td = try materialize(minF(maxF(y)).applyingFilter("CIColorAbsoluteDifference", parameters: ["inputImage2": y]), .Lh)

        // 2. The texture level. Capped before averaging, so one strong crack doesn't raise its own
        //    threshold; dense texture (many residues) still does.
        let cap = 0.08 * range
        let capped = tb.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: td])
            .applyingFilter("CIColorClamp", parameters: [
                "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputMaxComponents": CIVector(x: cap, y: cap, z: cap, w: 1)])
        let texture = try smoothField(capped, sigma: max(2, 0.012 * Ld))

        // 3. The candidates: residue above its threshold, ramping to full over 0.04·range.
        func ramp(_ residue: CIImage, k: Double, t0: Double, width: Double) -> CIImage {
            let threshold = PhotoRestore.gain(texture, k, bias: t0)
            let excess = threshold.applyingFilter("CISubtractBlendMode", parameters: [kCIInputBackgroundImageKey: residue])
            return PhotoRestore.clamp(PhotoRestore.gain(excess, 1 / width))
        }
        let bright = ramp(tb, k: 3.5, t0: 0.045 * range, width: 0.04 * range)
        let dark = ramp(td, k: 5, t0: 0.055 * range, width: 0.04 * range)
        var m = bright.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: dark])
        if !mono {
            // Color photos: gate by the chroma max − min, full below 0.12, none above 0.22
            // (petals, berries and colored lights are not defects).
            let chroma = image.applyingFilter("CIMaximumComponent")
                .applyingFilter("CIColorAbsoluteDifference", parameters: ["inputImage2": image.applyingFilter("CIMinimumComponent")])
            let gate = PhotoRestore.clamp(PhotoRestore.gain(chroma, -10, bias: 2.2))
            m = m.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: gate])
        }
        let candidates = try materialize(m, .Lh)

        // 4. Density rejection: real damage is sparse (a crack is a thin line, dust is scattered);
        //    candidates covering more than 6–14% of their neighborhood (σ = 0.02·L) are texture.
        let density = try smoothField(candidates, sigma: max(3, 0.02 * Ld))
        let keep = PhotoRestore.clamp(PhotoRestore.gain(density, -1 / 0.08, bias: 0.14 / 0.08))

        // 5. Grow by 0.0012·L (a defect's soft fringe), feather, and spare the catchlights (see
        //    `PhotoRestore.protectCatchlights`; the luma around the eyes is read back first).
        var out = candidates.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: keep])
        out = out.clampedToExtent().applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: max(1.0, 0.0012 * Ld)])
            .applyingGaussianBlur(sigma: 0.7).cropped(to: rect)
        out = PhotoRestore.clamp(out)
        let patches = eyes.isEmpty ? [] : PhotoRestore.stage(context) { PhotoRestore.eyePatches(y, eyes, context: $0) }
        return try PhotoRestore.stage(context) { ctx in
            try PhotoRestore.materialize(out, format: .L8, rows: rows, context: ctx, cancellable: cancellable) { memory, bytesPerRow in
                if !patches.isEmpty {
                    PhotoRestore.protectCatchlights(memory, height: Int(rect.height), bytesPerRow: bytesPerRow, patches: patches)
                }
            }
        }
    }
}
