import Foundation

// MARK: - Font description
//
// Plain enums rather than UIKit font types, so the models compile for the macOS test program
// too. `SystemFont.ctFont(design:weight:width:size:)` turns them into a Core Text font.

/// The system face: SF Pro, SF Pro Rounded or New York (serif).
enum FontDesign: Sendable { case standard, rounded, serif }

/// The weights the presets use.
enum FontWeight: Sendable { case semibold, bold, heavy, black }

/// SF Pro's standard width, or Expanded.
enum FontWidth: Sendable { case standard, expanded }

/// How a preset draws its glyphs. S is the swatch, P its partner (`ColorMath.partner`), and
/// em the fitted font size. Shadow offsets and blurs are in device space (× renderHeight /
/// 1920); stroke widths scale with the CTM.
enum TextTreatment: Sendable {
    /// Fill S with the two-layer legibility shadow L(P): an ambient halo (zero offset, blur
    /// 0.40 em, P at α 0.38 when P is dark, 0.45 when light) cast by a transparency layer
    /// that holds a contact shadow (offset (0, −0.035 em), blur 0.08 em, P at α 0.60 dark /
    /// 0.35 light) and the one glyph fill.
    case legibility
    /// A stroke pass in P first (line width 0.17 em, round joins), then the fill in S. No shadow.
    case outline
    /// One rounded pill per line, all filled in S as one path: the line box extended 0.01 em
    /// up and down (so consecutive lines touch), 0.42 em horizontal padding, 0.30 em corners.
    /// Glyphs in P.
    case label
    /// Glow color G = S, or white when S is Ink. The glyphs in G three times: with a black
    /// α 0.35 backing shadow (blur 0.50 em), with G α 0.75 (blur 0.90 em), with G α 0.95
    /// (blur 0.28 em). Then the core fill, mix(G, white, 0.70).
    case neon
}

// MARK: - Presets

/// A text style. Every preset uses system fonts: nothing is bundled, every script falls back
/// through the system cascade, and the text keeps the case the user typed. Lines are centered.
///
/// Sizes are in em (the fitted font size) unless noted, so a layout is the same at every
/// resolution: `TextLayout` works in canonical 1080 × 1920 units and the renderer scales it.
struct TextStylePreset: Sendable {
    let id: TextStyleID
    /// Name under the style tile.
    let name: String
    let design: FontDesign
    let weight: FontWeight
    let width: FontWidth
    /// Font size at scale 1, as a fraction of the frame height.
    let size: Double
    /// Height of each line box.
    let lineHeight: Double
    /// Extra space between letters.
    let tracking: Double
    /// Transparent border of the layer bitmap on every side. Every decoration (shadow, stroke,
    /// pill, glow, scrim) fits inside it.
    let margin: Double
    /// The smallest scale the editor accepts: text that only fits below it is too long.
    let floor: Double
    let treatment: TextTreatment

    /// In picker order. Clean is the default.
    static let all: [TextStylePreset] = [
        TextStylePreset(id: .clean, name: "Clean", design: .standard, weight: .semibold, width: .standard,
                        size: 0.040, lineHeight: 1.18, tracking: 0, margin: 0.45, floor: 0.50,
                        treatment: .legibility),
        // SF Pro Expanded Heavy: the app's title face (ResultView).
        TextStylePreset(id: .bold, name: "Bold", design: .standard, weight: .heavy, width: .expanded,
                        size: 0.042, lineHeight: 1.10, tracking: 0, margin: 0.45, floor: 0.45,
                        treatment: .legibility),
        TextStylePreset(id: .outline, name: "Outline", design: .standard, weight: .black, width: .standard,
                        size: 0.044, lineHeight: 1.12, tracking: 0, margin: 0.30, floor: 0.50,
                        treatment: .outline),
        TextStylePreset(id: .label, name: "Label", design: .rounded, weight: .bold, width: .standard,
                        size: 0.034, lineHeight: 1.42, tracking: 0, margin: 0.48, floor: 0.55,
                        treatment: .label),
        TextStylePreset(id: .neon, name: "Neon", design: .rounded, weight: .semibold, width: .standard,
                        size: 0.042, lineHeight: 1.18, tracking: 0.01, margin: 0.65, floor: 0.50,
                        treatment: .neon),
        // New York: pairs with Old photo.
        TextStylePreset(id: .classic, name: "Classic", design: .serif, weight: .semibold, width: .standard,
                        size: 0.042, lineHeight: 1.16, tracking: 0.005, margin: 0.45, floor: 0.50,
                        treatment: .legibility),
    ]

    /// The preset for `id`. An unknown style renders as Clean.
    static func preset(_ id: TextStyleID) -> TextStylePreset {
        let resolved = id.resolved
        return all.first { $0.id == resolved } ?? all[0]
    }

    /// Font size in canonical units at `scale`, rounded to half a unit:
    /// `round(size × 1920 × scale × 2) / 2`.
    func fontSize(scale: Double) -> Double {
        (size * 1920 * scale * 2).rounded() / 2
    }
}

// MARK: - Swatches

/// A text color. The finish stores its `hex`, so a color added or retired later still renders.
struct Swatch: Identifiable, Hashable, Sendable {
    let id: String
    /// What VoiceOver calls it.
    let name: String
    let hex: HexColor

    /// The default.
    static let white = Swatch(id: "white", name: "White", hex: HexColor(0xFFFFFF))
    /// Near-black: gets a light halo, and Neon glows white with it.
    static let ink = Swatch(id: "ink", name: "Ink", hex: HexColor(0x0A0A0A))
    /// Old photo's highlight tone, and the default color on Old photo.
    static let paper = Swatch(id: "paper", name: "Paper", hex: HexColor(0xF3E6CB))
    static let sunflower = Swatch(id: "sunflower", name: "Sunflower yellow", hex: HexColor(0xFFD60A))
    /// The brand rose (the dark-mode accent).
    static let rose = Swatch(id: "rose", name: "Rose", hex: HexColor(0xFF4D6D))
    static let sky = Swatch(id: "sky", name: "Sky cyan", hex: HexColor(0x32D2FF))
    static let lime = Swatch(id: "lime", name: "Lime", hex: HexColor(0xB6F23A))
    static let violet = Swatch(id: "violet", name: "Violet", hex: HexColor(0xA78BFA))

    /// In picker order.
    static let all: [Swatch] = [.white, .ink, .paper, .sunflower, .rose, .sky, .lime, .violet]

    /// P: the shadow, stroke or glyph color that goes with this swatch.
    var partner: HexColor { ColorMath.partner(for: hex) }

    /// VoiceOver's name for a stored color: its swatch's, or "Custom color" for one that isn't
    /// in the table (it still renders as stored).
    static func name(for hex: HexColor) -> String {
        all.first { $0.hex == hex }?.name ?? "Custom color"
    }

    /// The color new text starts with: Paper on Old photo, White otherwise. The editor follows
    /// the look with it only until the user picks a color.
    static func defaultSwatch(for look: LookID) -> Swatch {
        look.resolved == .oldPhoto ? .paper : .white
    }
}

// MARK: - Color math

/// WCAG color math for the partner colors and the readability check. Mixing and compositing
/// work on sRGB-encoded values, the way CoreGraphics and the finish's Core Image context blend.
enum ColorMath {
    /// The color's sRGB-encoded channels, 0...1.
    static func components(_ c: HexColor) -> (r: Double, g: Double, b: Double) {
        (Double((c.rgb >> 16) & 0xFF) / 255, Double((c.rgb >> 8) & 0xFF) / 255, Double(c.rgb & 0xFF) / 255)
    }

    /// WCAG relative luminance: 0 for black, 1 for white.
    static func relativeLuminance(_ c: HexColor) -> Double {
        relativeLuminance(components(c))
    }

    /// The same for sRGB-encoded channels in 0...1, such as a `mix` or `composite` result.
    static func relativeLuminance(_ rgb: (Double, Double, Double)) -> Double {
        func linear(_ v: Double) -> Double {
            v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.0) + 0.7152 * linear(rgb.1) + 0.0722 * linear(rgb.2)
    }

    /// WCAG contrast ratio of two relative luminances, in either order: 1 to 21.
    static func contrast(_ l1: Double, _ l2: Double) -> Double {
        (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    /// P: #FFFFFF or #0A0A0A, whichever contrasts more with `c`. So Rose and Violet get the
    /// near-black partner (6.2:1 and 7.3:1), not white (3.2:1 and 2.7:1).
    static func partner(for c: HexColor) -> HexColor {
        let l = relativeLuminance(c)
        let white = Swatch.white.hex, ink = Swatch.ink.hex
        return contrast(l, relativeLuminance(white)) > contrast(l, relativeLuminance(ink)) ? white : ink
    }

    /// `a` moved toward `b` by `t` (0 gives `a`, 1 gives `b`), per encoded channel.
    static func mix(_ a: HexColor, _ b: HexColor, _ t: Double) -> (r: Double, g: Double, b: Double) {
        let x = components(a), y = components(b)
        return (x.r + (y.r - x.r) * t, x.g + (y.g - x.g) * t, x.b + (y.b - x.b) * t)
    }

    /// `top` at `alpha` drawn over the opaque color `bottom` (source-over, encoded values).
    static func composite(_ top: HexColor, alpha: Double, over bottom: (Double, Double, Double)) -> (Double, Double, Double) {
        let c = components(top), a = min(max(alpha, 0), 1)
        return (c.r * a + bottom.0 * (1 - a), c.g * a + bottom.1 * (1 - a), c.b * a + bottom.2 * (1 - a))
    }
}
