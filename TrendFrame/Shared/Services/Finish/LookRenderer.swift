import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// The finish's looks: **Original** (nothing), **Black & white** (clean, crisp monochrome) and
/// **Old photo** (an aged silver print: soft highlight glow, cream paper, fine grain, uneven fading
/// toward the edges, one thin crack, a dog-eared corner and a few specks; `OldPhotoLook`). A look
/// is applied to the conformed master frame, before the text and the watermark, so text colors
/// are never grained or tinted.
///
/// A look is a pure function of the look, the frame index i, the frame count N, the render size,
/// the template's `LookTuning` and, for Old photo, the picture's motion and the photo's
/// `PrintContext`:
/// - All math runs on sRGB-encoded values, the working space of `FinishContext.shared`.
/// - Every distance is relative to the frame (W, H, or the diagonal D), so a 4K master previewed
///   at 1080 is the same picture with fewer pixels.
/// - Every random value comes from `Noise.unit(i, salt)`, a fixed seed or the fixed `LookGrain`
///   texture. No state carries between frames and nothing reads the clock, so the preview, the
///   export and the thumbnails draw the same frame bit for bit, at any frame rate.
///
/// Mono replaces the template's hue rather than stacking on it: Memory Glow's sepia or Golden
/// Hour's warm grade becomes luminance, and Old photo's split toning lays one consistent print
/// tone over it.
enum LookRenderer {
    /// The marks the looks draw: B&W's dither grain; Old photo's grain, and its damage (the
    /// crack, specks and foxing), drawn when `.dust` or `.scratch` is in the set. Every render
    /// draws all of them; tests turn them off to measure the tone math alone.
    struct Marks: OptionSet, Sendable {
        let rawValue: Int
        static let grain = Marks(rawValue: 1 << 0)
        static let dust = Marks(rawValue: 1 << 1)
        static let scratch = Marks(rawValue: 1 << 2)
        static let all: Marks = [.grain, .dust, .scratch]
    }

    /// `image` (a frame filling `renderSize` at the origin, as `Conform.fill` makes it) in `look`.
    /// Original, and any look this build doesn't know, returns `image` untouched.
    ///
    /// Old photo's print moves with the picture: `picture` is the photo's transform on this frame
    /// (`PictureMotion.transform(frame:renderSize:)`; identity for a still), and `print` keeps its
    /// damage off the photo's faces and picks its layout (`.none` without a photo). B&W ignores both.
    static func apply(_ look: LookID, to image: CIImage, frame i: Int, frameCount n: Int, renderSize: CGSize,
                      tuning: LookTuning, marks: Marks = .all, picture: CGAffineTransform = .identity,
                      print: PrintContext = .none) -> CIImage {
        let frame = CGRect(origin: .zero, size: renderSize)
        guard frame.width > 0, frame.height > 0 else { return image }
        switch look.resolved {
        case .blackAndWhite:
            // Mono → Curve(P_bw) → a light grain → Clamp. The grain is a dither you can't see:
            // it stops H.264 from banding smooth gray gradients.
            var out = curve(mono(image), bwCurve)
            if marks.contains(.grain) { out = grain(out, strength: 0.08, frame: i, in: frame) }
            return clamp(out).cropped(to: frame)

        case .oldPhoto:
            // A still, aged print over the moving picture (addendum §A, amendment P).
            return OldPhotoLook.apply(image, frame: i, frameCount: n, renderSize: renderSize, tuning: tuning,
                                      marks: marks, picture: picture, print: print)

        default:
            return image
        }
    }

    // MARK: - Tone

    /// Rec. 709 luma weights. Moonrise's blue grade gets darker in mono, which is accepted.
    static let luma = CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0)

    /// P_bw: more mid-tone contrast with the ends pinned, f(0.25) = 0.222, f(0.5) = 0.5,
    /// f(0.75) = 0.778, slope ≥ 0.7. (a0 + a1·x + a2·x² + a3·x³)
    static let bwCurve = CIVector(x: 0, y: 0.70, z: 0.90, w: -0.60)

    /// Mono: every channel becomes the luma of the pixel.
    static func mono(_ image: CIImage) -> CIImage {
        colorMatrix(image, r: luma, g: luma, b: luma, bias: CIVector(x: 0, y: 0, z: 0, w: 0))
    }

    /// Curve(P): the cubic `p` on every color channel. `CIColorPolynomial` is exact on encoded
    /// values; `CIToneCurve` through the same points bends in its own space (up to 12/255 off).
    static func curve(_ image: CIImage, _ p: CIVector) -> CIImage {
        image.applyingFilter("CIColorPolynomial", parameters: [
            "inputRedCoefficients": p,
            "inputGreenCoefficients": p,
            "inputBlueCoefficients": p,
            "inputAlphaCoefficients": CIVector(x: 0, y: 1, z: 0, w: 0),
        ])
    }

    /// Clamp: every channel back into 0...1 before the text is drawn over it.
    static func clamp(_ image: CIImage) -> CIImage {
        image.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1),
        ])
    }

    // MARK: - Marks

    /// Grain(k), B&W's dither: the fixed texture at 1.4 px per texel for a 1920-high frame (so
    /// the same size relative to any frame), shifted by a fresh whole number of texels every
    /// frame, pulled toward 50% gray to strength `k` and laid over the image in soft light. 50%
    /// gray leaves the image unchanged, so k = 0 is no grain, and pure black stays black. The
    /// texture is sampled linearly (Core Image's default; see `Conform.fill`), so the grain is soft.
    static func grain(_ image: CIImage, strength k: Double, frame i: Int, in frame: CGRect) -> CIImage {
        let cell = 1.4 * frame.height / 1920
        let side = Double(LookGrain.pixelSize)
        let tile = CIFilter.affineTile()
        tile.inputImage = LookGrain.image
        tile.transform = CGAffineTransform(scaleX: cell, y: cell)
            .translatedBy(x: -(side * Noise.unit(i, 1)).rounded(), y: -(side * Noise.unit(i, 2)).rounded())
        guard let tiled = tile.outputImage else { return image }
        let gray = 0.5 * (1 - k)
        let grain = colorMatrix(tiled.cropped(to: frame),
                                r: CIVector(x: k, y: 0, z: 0, w: 0),
                                g: CIVector(x: 0, y: k, z: 0, w: 0),
                                b: CIVector(x: 0, y: 0, z: k, w: 0),
                                bias: CIVector(x: gray, y: gray, z: gray, w: 0))
        return grain.applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: image])
    }

    // MARK: - Helpers

    /// An sRGB color (straight alpha), so the sRGB working space takes it as is.
    static func color(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CIColor {
        CIColor(red: r, green: g, blue: b, alpha: a, colorSpace: FinishContext.sRGB)
            ?? CIColor(red: r, green: g, blue: b, alpha: a)
    }

    /// `CIColorMatrix` with alpha kept.
    private static func colorMatrix(_ image: CIImage, r: CIVector, g: CIVector, b: CIVector, bias: CIVector) -> CIImage {
        image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": r,
            "inputGVector": g,
            "inputBVector": b,
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": bias,
        ])
    }
}

/// The fixed film-grain texture both looks draw from (B&W shifts it every frame; Old photo keeps it
/// in the print): 512×512 gray noise around 50%, made once, like `GrainTile` (the same xorshift64
/// generator and seed, a sum of three uniforms) but large enough that its repeat never shows. It
/// is 8-bit **sRGB** RGBA with R = G = B, so the sRGB working space reads it unconverted (a gray
/// color space would be converted at gamma 2.2).
enum LookGrain {
    static let pixelSize = 512

    static let texture: CGImage = {
        let side = pixelSize
        var state: UInt64 = 0x2545_F491_4F6C_DD1D
        func next() -> Double {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Double(state >> 11) / Double(UInt64(1) << 53)
        }
        var bytes = [UInt8](repeating: 255, count: side * side * 4)
        for p in 0..<(side * side) {
            // Sum of three uniforms: roughly Gaussian grain, centered on mid gray.
            let value = UInt8(min(max(0.5 + (next() + next() + next() - 1.5) * 0.45, 0), 1) * 255)
            bytes[p * 4] = value
            bytes[p * 4 + 1] = value
            bytes[p * 4 + 2] = value
        }
        // Fixed, valid parameters: neither call can fail.
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(
            width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
            space: FinishContext.sRGB, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
    }()

    /// `texture` as a Core Image input, made once.
    static let image = CIImage(cgImage: texture)
}
