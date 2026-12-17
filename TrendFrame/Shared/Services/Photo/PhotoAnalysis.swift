import CoreGraphics
import CoreImage
import Foundation

// MARK: - The analysis

/// What a picked photo is like, measured once per photo, off the main thread, before anything
/// is changed. It is the one analysis for three readers:
/// - the Photo card, which offers Colorize for black-and-white and toned photos (`offersColorize`);
/// - Restore, for its gate (`looksAged`), the mono conversion (`restoreAsMono`), the levels and
///   the defect pass;
/// - Colorize, which is enabled by the same `offersColorize`.
///
/// Everything is measured on sRGB-encoded values (the app's working space) at small sizes, so the
/// numbers are the same for any input size:
/// - the card fields on a 256 px copy, with the UX prototype's detection rule (it offered
///   Colorize on 14 of 14 real old photos and on 1 of 16 modern ones);
/// - the tone fields at ≤ 768 px, with dust, scratches and cracks masked out by the defect
///   detector at ≤ 1024 px, so specks and cracks don't move the black and white points.
///
/// The full photo is read once, into a ≤ 1024 px copy that every other size comes from.
/// About 25–60 ms on an M3 Max for a 12 MP photo.
struct PhotoAnalysis: Sendable, Equatable, CustomStringConvertible {
    /// The analyzed photo's size in pixels, upright as `ImageLoader.renderable` makes it.
    var width: Int
    var height: Int
    /// False when nothing was measured: the photo is too small (`isTooSmall`), or rendering failed
    /// (for example, the GPU refusing work in the background). An unmeasured analysis offers
    /// nothing and Restore leaves the photo alone; analyze again once the app is active.
    var isMeasured: Bool

    // MARK: Card fields (256 px copy)

    /// The 95th percentile of the chroma max(R,G,B) − min(R,G,B), on encoded values 0…1.
    /// Gray is 0; a sepia print is about 0.2–0.34; a modern color photo is 0.17–0.81.
    var p95Chroma: Double
    /// The chroma-weighted circular standard deviation of the HSV hue, in degrees, over the
    /// pixels with chroma > 0.02 (0 when there are none). A toned print has one hue: < 8°.
    var hueSpread: Double

    // MARK: Tone fields (≤ 768 px, defects masked)

    /// RMS of R−Y and B−Y around their per-luma-bin mean (32 bins): how much the color varies
    /// beyond a single tint per brightness. Neutral and toned prints are < 0.022, color > 0.04.
    var chromaSpread: Double
    /// Mean chroma magnitude in the mid tones (luma 0.2–0.9): 0 for gray, about 0.05–0.13 for sepia.
    var toneStrength: Double
    /// The hue of that tint in degrees, atan2(B−Y, R−Y): sepia and yellow are about −30…−75.
    var toneHue: Double
    /// Luma at 0.5% and 99.5%.
    var blackPoint: Double
    var whitePoint: Double
    /// 0 for a full tonal range, 1 for a very faded one: clamp((0.88 − (white − black)) / 0.40, 0, 1).
    var fadeScore: Double
    /// The color cast: the per-channel spread of the 0.3% and 99.7% points (the larger of the
    /// two ends). Yellowed prints have a low blue white end, magenta-shifted ones a low green.
    /// Restore removes it only on color photos (`!restoreAsMono`) past its gate, with
    /// castStrength > 0.08 and blackPoint > 0.04.
    var castStrength: Double
    /// The levels Restore maps: per-channel and luma 0.3% and 99.7% points.
    var lo: SIMD3<Double>
    var hi: SIMD3<Double>
    var loY: Double
    var hiY: Double
    /// Mean luma, for the midtone correction.
    var meanY: Double
    /// The fraction of the photo flagged as dust, scratches or cracks at ≤ 1024 px, and a 0…1
    /// score that reaches 1 at 1% of the photo.
    var defectArea: Double
    var damageScore: Double
    /// The grain: the noise σ of the encoded luma at the photo's own resolution, measured in the
    /// flattest quarter of 16 px blocks of a center crop (≤ 1024 px square) read at full size.
    /// Clean digital photos measure about 0.001–0.004, grainy prints 0.008 and up. Restore's
    /// denoise scales with it, so a photo without grain keeps its fine texture (skin, hair).
    var grain: Double

    // MARK: Derived (one meaning each)

    /// Photos with a short side under this are not analyzed: no suggestion, and Restore leaves
    /// them alone. (A 1×1 photo used to measure as a faded toned print.)
    static let minimumSide = 256

    /// The short side is < 256 px: no analysis and no suggestion.
    var isTooSmall: Bool { min(width, height) < Self.minimumSide }
    /// Black-and-white, maybe slightly tinted. The card and Colorize's rule.
    var isMonochrome: Bool { isMeasured && p95Chroma < 0.10 }
    /// One hue only: sepia, selenium, cyanotype.
    var isToned: Bool { isMeasured && p95Chroma < 0.34 && hueSpread < 8 }
    /// Shows the Photo card and enables Colorize.
    var offersColorize: Bool { isMonochrome || isToned }
    /// Restore converts the photo to neutral gray only when both tests agree, so a single-hue
    /// *color* photo the card offers Colorize on keeps its color. The two tests can only
    /// disagree in that safe direction: Restore never grays a photo the card calls color.
    var restoreAsMono: Bool { offersColorize && chromaSpread < 0.022 }
    /// Restore runs only past this gate; otherwise it says "This photo already looks clean." and
    /// leaves the photo unchanged. Black-and-white and toned prints always pass. A color photo
    /// must look like a faded print on all three counts:
    /// - **faded:** `fadeScore` ≥ 0.25 (tonal range ≤ 0.78), the spec's first fallback: with
    ///   0.15, 10 of 45 clean photos passed, and Restore changed them by up to 29/255 on average;
    /// - **lifted blacks:** `blackPoint` ≥ 0.10. Dark modern photos also have a short range, but
    ///   from dim whites: portraits measured fade 0.25–0.53 with black points ≤ 0.06;
    /// - **no channel reaches black** (`blackFloor` ≥ 0.06): faded dyes can't print a deep
    ///   shadow in any channel, while a hazy or low-key modern photo still has saturated darks.
    ///   Clean photos with lifted blacks measured floors ≤ 0.002 (a flat leaf, a cactus, a
    ///   backlit scene), aged prints 0.076–0.26 (yellowed vivid ones included).
    /// Measured on 45 clean photos (none passed) and 15 aged prints with fade ≥ 0.25 (all
    /// passed). Lightly faded prints (fade < 0.25, like bench T5) don't pass and stay as they are,
    /// even with dust or a crack: the defect area can't tell them from clean photos, whose
    /// texture measured up to 6%. Never harm.
    var looksAged: Bool {
        guard isMeasured else { return false }
        if restoreAsMono { return true }
        return fadeScore >= Self.agedFade && blackPoint >= Self.agedBlackPoint && blackFloor >= Self.agedBlackFloor
    }
    /// The darkest any channel gets: the lowest of the per-channel 0.3% points.
    var blackFloor: Double { min(lo.x, lo.y, lo.z) }
    static let agedFade = 0.25
    static let agedBlackPoint = 0.10
    static let agedBlackFloor = 0.06

    var description: String {
        if isTooSmall { return "\(width)x\(height): too small, not analyzed" }
        if !isMeasured { return "\(width)x\(height): not measured" }
        return String(format: "%dx%d p95C=%.3f hueSD=%.1f spread=%.4f toneStr=%.3f hue=%.0f bp=%.3f wp=%.3f floor=%.3f fade=%.2f castStr=%.3f defects=%.3f%% damage=%.2f grain=%.4f → %@%@%@",
                      width, height, p95Chroma, hueSpread, chromaSpread, toneStrength, toneHue, blackPoint, whitePoint,
                      blackFloor, fadeScore, castStrength, defectArea * 100, damageScore, grain,
                      offersColorize ? "offersColorize " : "", restoreAsMono ? "mono " : "",
                      looksAged ? "aged" : "clean")
    }

    // MARK: - Measuring

    /// Analyzes `image` (upright, sRGB, any size). Photos with a short side under 256 px come
    /// back unmeasured, with `isTooSmall` set, and so does a photo whose render failed
    /// (`isMeasured` false; `measure` throws instead).
    ///
    /// Not cancellable: it takes tens of milliseconds. Like every GPU render, it must run while
    /// the app is in the foreground.
    static func analyze(_ image: CGImage, context: CIContext? = nil) -> PhotoAnalysis {
        (try? measure(image, context: context)) ?? PhotoAnalysis(unmeasuredWidth: image.width, height: image.height)
    }

    /// `analyze`, throwing when Core Image fails to render (for example, the GPU refusing work in
    /// the background: `PhotoRestore.isBackgroundRefusal`), so the caller can run it again.
    ///
    /// `context`: nil (the default) gives each stage a Core Image context of its own, released
    /// when the stage ends, as Restore does (see `PhotoRestore.stage`).
    static func measure(_ image: CGImage, context: CIContext? = nil) throws -> PhotoAnalysis {
        let w = image.width, h = image.height
        guard min(w, h) >= minimumSide else { return PhotoAnalysis(unmeasuredWidth: w, height: h) }
        let src = PhotoRestore.opaque(CIImage(cgImage: image))
        let longEdge = CGFloat(max(w, h))
        let rows = 128

        // All of it is small, so it runs in one Core Image context, released at the end.
        return try PhotoRestore.stage(context) { ctx in
            // The full photo is read once, into a ≤ 1024 px half-float copy: the detector's size.
            // Rendered in strips, so a 12 MP photo never becomes one full-size intermediate.
            let size1024 = PhotoRestore.scaledSize(src.extent.size, longEdge: min(longEdge, 1024))
            let copy = try PhotoRestore.materialize(PhotoRestore.scaled(src, to: size1024), format: .RGBAh, rows: rows,
                                                    context: ctx, cancellable: false)

            // 1. The card fields, on a 256 px copy.
            // 2. A first tone pass at 768 px without the mask: the tonal range the detector's
            //    thresholds scale with, and whether the photo is mono (no chroma gate then).
            let size768 = PhotoRestore.scaledSize(size1024, longEdge: min(longEdge, 768))
            let px256 = PhotoRestore.readRGBA8(PhotoRestore.scaled(copy, to: PhotoRestore.scaledSize(size1024, longEdge: 256)), context: ctx)
            let px768 = PhotoRestore.readRGBA8(PhotoRestore.scaled(copy, to: size768), context: ctx)
            let card = ChromaStats(rgba: px256)
            let quick = ToneStats(rgba: px768, mask: nil)
            let quickMono = (card.p95 < 0.10 || (card.p95 < 0.34 && card.hueSpread < 8)) && quick.chromaSpread < 0.022

            // 3. Defects at ≤ 1024 px: the detector Restore uses, coarser.
            let quickRange = max(0.3, quick.percentile(.y, 0.997) - quick.percentile(.y, 0.003))
            let mask1024 = try DefectDetector.mask(of: copy, range: quickRange, mono: quickMono, rows: rows,
                                                   context: ctx, cancellable: false)

            // 4. The tone fields at 768 px, without the defect pixels.
            let defectArea = PhotoRestore.mean(PhotoRestore.readL8(mask1024, context: ctx))
            let mask768 = PhotoRestore.readL8(PhotoRestore.scaled(mask1024, to: size768), context: ctx)
            let tone = ToneStats(rgba: px768, mask: mask768)

            // 5. The grain, on a center crop at full size (≤ 1024 px square): every smaller copy
            //    would average it away.
            let cw = min(w, 1024), ch = min(h, 1024)
            let cropRect = CGRect(x: (w - cw) / 2, y: (h - ch) / 2, width: cw, height: ch)
            let crop = src.cropped(to: cropRect).transformed(by: CGAffineTransform(translationX: -cropRect.minX, y: -cropRect.minY))
            let grain = GrainEstimate.sigma(rgba: PhotoRestore.readRGBA8(crop, context: ctx), width: cw, height: ch)

            return PhotoAnalysis(width: w, height: h, card: card, tone: tone, defectArea: defectArea, grain: grain)
        }
    }

    /// An unmeasured photo (too small, or not rendered): nothing is offered and Restore leaves it alone.
    init(unmeasuredWidth width: Int, height: Int) {
        self.width = width
        self.height = height
        isMeasured = false
        p95Chroma = 0; hueSpread = 0
        chromaSpread = 0; toneStrength = 0; toneHue = 0
        blackPoint = 0; whitePoint = 1; fadeScore = 0; castStrength = 0
        lo = SIMD3(repeating: 0); hi = SIMD3(repeating: 1); loY = 0; hiY = 1; meanY = 0.5
        defectArea = 0; damageScore = 0; grain = 0
    }

    private init(width: Int, height: Int, card: ChromaStats, tone t: ToneStats, defectArea: Double, grain: Double) {
        self.width = width
        self.height = height
        isMeasured = true
        p95Chroma = card.p95
        hueSpread = card.hueSpread
        chromaSpread = t.chromaSpread
        toneStrength = t.toneStrength
        toneHue = t.toneHue
        blackPoint = t.percentile(.y, 0.005)
        whitePoint = t.percentile(.y, 0.995)
        fadeScore = min(1, max(0, (0.88 - (whitePoint - blackPoint)) / 0.40))
        lo = SIMD3(t.percentile(.r, 0.003), t.percentile(.g, 0.003), t.percentile(.b, 0.003))
        hi = SIMD3(t.percentile(.r, 0.997), t.percentile(.g, 0.997), t.percentile(.b, 0.997))
        loY = t.percentile(.y, 0.003)
        hiY = t.percentile(.y, 0.997)
        meanY = t.meanY
        // The cast is how far the channels' ends sit from their common gray, at either end.
        let castWhite = hi - SIMD3(repeating: (hi.x + hi.y + hi.z) / 3)
        let castBlack = lo - SIMD3(repeating: (lo.x + lo.y + lo.z) / 3)
        castStrength = max(castWhite.max() - castWhite.min(), castBlack.max() - castBlack.min())
        self.defectArea = defectArea
        damageScore = min(1, defectArea / 0.01)
        self.grain = grain
    }
}

// MARK: - Card statistics (the UX prototype's detection rule)

/// Chroma and hue statistics of a small sRGB8 copy (`restore-ux/detect/main.swift`'s `analyze`).
private struct ChromaStats {
    /// 95th percentile of max(R,G,B) − min(R,G,B).
    var p95 = 0.0
    /// Chroma-weighted circular standard deviation of the HSV hue, degrees.
    var hueSpread = 0.0

    init(rgba: [UInt8]) {
        let count = rgba.count / 4
        guard count > 0 else { return }
        // A 4096-bin histogram of the chroma gives the percentile to ±0.0002 without a sort.
        var hist = [Int](repeating: 0, count: 4096)
        var sx = 0.0, sy = 0.0, sw = 0.0
        for p in 0..<count {
            let r = Double(rgba[p * 4]) / 255, g = Double(rgba[p * 4 + 1]) / 255, b = Double(rgba[p * 4 + 2]) / 255
            let mx = max(r, g, b), mn = min(r, g, b), c = mx - mn
            hist[min(4095, Int(c * 4095.999))] += 1
            guard c > 0.02 else { continue }
            // The HSV hue on the circle, weighted by its chroma.
            var hue: Double
            if mx == r { hue = 60 * ((g - b) / c).truncatingRemainder(dividingBy: 6) }
            else if mx == g { hue = 60 * ((b - r) / c + 2) }
            else { hue = 60 * ((r - g) / c + 4) }
            if hue < 0 { hue += 360 }
            let a = hue * .pi / 180
            sx += c * cos(a); sy += c * sin(a); sw += c
        }
        // The prototype's percentile: the value at index ⌊(n − 1)·0.95⌋ of the sorted values.
        let target = Int(Double(count - 1) * 0.95)
        var acc = 0
        for (i, n) in hist.enumerated() {
            acc += n
            if acc > target { p95 = Double(i) / 4095; break }
        }
        if sw > 0 {
            let resultant = sqrt(sx * sx + sy * sy) / sw       // mean resultant length, 0…1
            hueSpread = sqrt(max(0, -2 * log(max(resultant, 1e-9)))) * 180 / .pi
        }
    }
}

// MARK: - Grain (CPU, on a full-size crop)

/// The grain: per 16 px block, the RMS of L − blur(L) with blur = two 3 × 3 box filters
/// (≈ Gaussian σ 1.15 px): the fine detail Restore's denoise would remove, grain and texture
/// alike. Grain is everywhere and texture is not, so the grain is the 25th percentile over the
/// blocks: the flattest quarter (sky, skin, walls, paper) shows the grain alone. Near-black and
/// near-white blocks are skipped (clipped). Film grain is a few pixels wide in a scan, so a
/// 3 × 3 Laplacian (Immerkær's estimator) missed most of it at 3072 px.
enum GrainEstimate {
    static func sigma(rgba: [UInt8], width w: Int, height h: Int) -> Double {
        guard w >= 20, h >= 20, rgba.count >= w * h * 4 else { return 0 }
        var y = [Float](repeating: 0, count: w * h)
        for p in 0..<(w * h) {
            y[p] = (0.2126 * Float(rgba[p * 4]) + 0.7152 * Float(rgba[p * 4 + 1]) + 0.0722 * Float(rgba[p * 4 + 2])) / 255
        }
        // Two passes of a separable 3 × 3 box filter, edges clamped.
        func box3(_ src: [Float]) -> [Float] {
            var tmp = src, out = src
            for r in 0..<h {
                let o = r * w
                for x in 0..<w { tmp[o + x] = (src[o + max(0, x - 1)] + src[o + x] + src[o + min(w - 1, x + 1)]) / 3 }
            }
            for r in 0..<h {
                let up = max(0, r - 1) * w, o = r * w, dn = min(h - 1, r + 1) * w
                for x in 0..<w { out[o + x] = (tmp[up + x] + tmp[o + x] + tmp[dn + x]) / 3 }
            }
            return out
        }
        let smooth = box3(box3(y))
        let block = 16
        var sigmas: [Double] = []
        sigmas.reserveCapacity((w / block) * (h / block))
        var by = 2
        while by + block <= h - 2 {
            var bx = 2
            while bx + block <= w - 2 {
                var sq: Float = 0, mean: Float = 0
                for yy in by..<(by + block) {
                    for xx in bx..<(bx + block) {
                        let i = yy * w + xx
                        let d = y[i] - smooth[i]
                        sq += d * d
                        mean += y[i]
                    }
                }
                let n = Float(block * block)
                mean /= n
                if mean > 0.04 && mean < 0.96 { sigmas.append(Double(sq / n).squareRoot()) }
                bx += block
            }
            by += block
        }
        guard !sigmas.isEmpty else { return 0 }
        sigmas.sort()
        return sigmas[sigmas.count / 4]
    }
}

// MARK: - Tone statistics (CPU, on the 768 px copy)

/// Histograms and chroma sums of the 768 px copy, skipping defect pixels (restore.swift's `ToneStats`).
struct ToneStats {
    enum Channel { case r, g, b, y }

    private var histR = [Double](repeating: 0, count: 256), histG = [Double](repeating: 0, count: 256)
    private var histB = [Double](repeating: 0, count: 256), histY = [Double](repeating: 0, count: 1024)
    private(set) var total = 0.0
    private(set) var chromaSpread = 0.0, toneStrength = 0.0, toneHue = 0.0, meanY = 0.0

    /// `rgba`: sRGB8 pixels. `mask`: one 8-bit value per pixel, 255 = defect; pixels above 25%
    /// are skipped, so specks and cracks don't set the levels.
    init(rgba: [UInt8], mask: [UInt8]?) {
        let count = rgba.count / 4
        // 32 luma bins of chroma sums, for the "one tint per brightness" (monochrome) test.
        var n = [Double](repeating: 0, count: 32), scb = n, scr = n, scb2 = n, scr2 = n
        var midCb = 0.0, midCr = 0.0, midN = 0.0, sumY = 0.0
        for p in 0..<count {
            if let mask, p < mask.count, mask[p] > 64 { continue }
            let r = Double(rgba[p * 4]) / 255, g = Double(rgba[p * 4 + 1]) / 255, b = Double(rgba[p * 4 + 2]) / 255
            let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
            histR[Int(rgba[p * 4])] += 1; histG[Int(rgba[p * 4 + 1])] += 1; histB[Int(rgba[p * 4 + 2])] += 1
            histY[min(1023, Int(y * 1023.999))] += 1
            total += 1; sumY += y
            let cb = b - y, cr = r - y
            let bin = min(31, Int(y * 32))
            n[bin] += 1; scb[bin] += cb; scr[bin] += cr; scb2[bin] += cb * cb; scr2[bin] += cr * cr
            if y > 0.2 && y < 0.9 { midCb += cb; midCr += cr; midN += 1 }
        }
        // The chroma left after removing each luma bin's own mean tint.
        var resid = 0.0
        for i in 0..<32 where n[i] > 0 {
            resid += scb2[i] - scb[i] * scb[i] / n[i] + scr2[i] - scr[i] * scr[i] / n[i]
        }
        chromaSpread = sqrt(max(0, resid) / max(total, 1))
        if midN > 0 {
            midCb /= midN; midCr /= midN
            toneStrength = sqrt(midCb * midCb + midCr * midCr)
            toneHue = atan2(midCb, midCr) * 180 / .pi
        }
        meanY = sumY / max(total, 1)
    }

    /// The `q` quantile of a channel, at the center of its histogram bin.
    func percentile(_ channel: Channel, _ q: Double) -> Double {
        let hist: [Double]
        switch channel {
        case .r: hist = histR
        case .g: hist = histG
        case .b: hist = histB
        case .y: hist = histY
        }
        let target = q * total
        var acc = 0.0
        for (i, c) in hist.enumerated() {
            acc += c
            if acc >= target { return (Double(i) + 0.5) / Double(hist.count) }
        }
        return 1
    }
}
