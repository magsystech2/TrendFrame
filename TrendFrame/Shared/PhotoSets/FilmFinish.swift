import CoreImage
import CoreGraphics
import Foundation

/// Grain and a warm light at the edge, over the whole picture and under the words. LineCut's own
/// (KeelCore/FilmFinish.swift), so change it in both apps.
enum FilmFinish {
    static func draw(_ image: CIImage, grain: Bool, light: Bool, at now: Double, size: CGSize) -> CIImage {
        guard grain || light, size.width > 0, size.height > 0 else { return image }
        let whole = CGRect(origin: .zero, size: size)
        var out = image
        if light {
            // It breathes slowly, like film near the end of a roll.
            let breath = sin(now * 1.3), reach = size.width * (0.30 + 0.05 * breath)
            func band(_ wide: Double, _ color: CIColor) -> CIImage? {
                CIFilter(name: "CISmoothLinearGradient", parameters: ["inputPoint0": CIVector(x: size.width, y: 0), "inputPoint1": CIVector(x: size.width - reach * wide, y: size.width * 0.012),
                                                                "inputColor0": color, "inputColor1": CIColor(red: 0, green: 0, blue: 0, alpha: 1)])?.outputImage?.cropped(to: whole)
            }
            let strength = 0.85 + 0.12 * breath
            for (wide, color) in [(1.0, CIColor(red: 0.95 * strength, green: 0.42 * strength, blue: 0.14 * strength)), (0.55, CIColor(red: strength, green: 0.82 * strength, blue: 0.40 * strength))] {
                if let glow = band(wide, color) { out = glow.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: out]).cropped(to: whole) }
            }
        }
        return grain ? self.grain(out, at: now, size: size) : out
    }

    /// Grain that is new twelve times a second, and the same size on a small preview as in the saved video.
    static func grain(_ image: CIImage, strength: Double = 0.5, at now: Double, size: CGSize) -> CIImage {
        guard let noise = CIFilter(name: "CIRandomGenerator")?.outputImage else { return image }
        let whole = CGRect(origin: .zero, size: size), step = floor(now * 12), scale = max(0.5, max(size.width, size.height) / 1100), middle = (1 - strength) / 2
        // Its transparency is the one even channel. The colors come divided by it, which leaves white specks.
        // Around one half, so the picture gets neither lighter nor darker.
        let tint = CIVector(x: 0, y: 0, z: 0, w: strength)
        let speck = noise.transformed(by: CGAffineTransform(translationX: -(step * 37).truncatingRemainder(dividingBy: 400), y: -(step * 53).truncatingRemainder(dividingBy: 400))
                .concatenating(CGAffineTransform(scaleX: scale, y: scale))).cropped(to: whole)
            .applyingFilter("CIColorMatrix", parameters: ["inputRVector": tint, "inputGVector": tint, "inputBVector": tint, "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                                                          "inputBiasVector": CIVector(x: middle, y: middle, z: middle, w: 1)])
        return speck.applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: image]).cropped(to: whole)
    }

    /// A small picture with the same finish, to show before a video is made.
    static func still(_ picture: CGImage, grain: Bool, light: Bool) -> CGImage? {
        let image = CIImage(cgImage: picture)
        return CIContext().createCGImage(draw(image, grain: grain, light: light, at: 1, size: image.extent.size), from: image.extent)
    }
}
