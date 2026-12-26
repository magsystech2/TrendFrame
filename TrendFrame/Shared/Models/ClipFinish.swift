import Foundation

/// Everything layered over a clean master: a look, plus optional text. The watermark is not
/// part of it: it is decided per render from the current plan and the master
/// (`drawsWatermark = !isPro && !clip.masterIsWatermarked`).
///
/// The master is never written after it is created and every render starts from it, so
/// finishes never stack. A clip stores its finish as JSON (`Clip.finishData`), byte for byte
/// what a backend `clips.finish` JSONB column would hold:
///
/// ```json
/// {"look":"old_photo","text":{"animation":"typewriter","backdrop":"none","color":"#F3E6CB",
///  "content":"Summer 1987","position":"bottom","style":"classic"},"version":1}
/// ```
struct ClipFinish: Codable, Hashable, Sendable {
    /// Recorded for the backend; V1 renders every version with the current spec.
    static let specVersion = 1
    var version: Int
    var look: LookID
    var text: TextOverlay?
    /// LineCut's film grain and warm light (`FilmFinish`), over the look and under the text.
    var grain = false
    var light = false

    /// No look and no text: the master as generated.
    static let identity = ClipFinish()

    init(look: LookID = .original, text: TextOverlay? = nil, grain: Bool = false, light: Bool = false) {
        version = Self.specVersion
        self.look = look
        self.text = text
        self.grain = grain
        self.light = light
    }

    /// Renders exactly as the master. A look this build doesn't know renders as Original.
    var isIdentity: Bool { look.resolved == .original && text == nil && !grain && !light }

    private enum CodingKeys: String, CodingKey { case version, look, text, grain, light }

    /// Lenient: a missing or unreadable field falls back to its default, and a broken text
    /// block drops only the text. So a malformed or future `finishData` never makes a clip
    /// unplayable; at worst the editor opens on defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? 1
        look = (try? c.decodeIfPresent(LookID.self, forKey: .look)) ?? .original
        text = try? c.decodeIfPresent(TextOverlay.self, forKey: .text)
        grain = (try? c.decodeIfPresent(Bool.self, forKey: .grain)) ?? false
        light = (try? c.decodeIfPresent(Bool.self, forKey: .light)) ?? false
    }

    /// Grain and light are written only when on, so a finish without them keeps the bytes it had
    /// before they existed, and an edit saved by an older version still matches.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(look, forKey: .look)
        try c.encodeIfPresent(text, forKey: .text)
        if grain { try c.encode(true, forKey: .grain) }
        if light { try c.encode(true, forKey: .light) }
    }

    /// Sorted keys, so the same finish always encodes to the same bytes: the finish job
    /// compares `encoded()` with `Clip.pendingFinishData` to spot a superseded edit.
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    func encoded() -> Data { (try? Self.encoder.encode(self)) ?? Data() }

    /// nil for no data or data that isn't a JSON object.
    static func decode(_ data: Data?) -> ClipFinish? {
        data.flatMap { try? JSONDecoder().decode(ClipFinish.self, from: $0) }
    }
}

// MARK: - Open vocabularies
//
// Looks, styles and animations are plain strings in the JSON, structs rather than enums,
// like `Effect` (ModelConfig.swift): a value this build doesn't know (from a newer app, or a
// backend) still decodes and round-trips unchanged, and renders as its `resolved` fallback.

/// The finish's look, applied to the whole frame before the text.
struct LookID: Hashable, Sendable, Codable, ExpressibleByStringLiteral {
    let rawValue: String

    init(_ rawValue: String) { self.rawValue = rawValue }
    init(stringLiteral value: String) { rawValue = value }
    init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// The video as generated.
    static let original: LookID = "original"
    /// Clean, crisp monochrome.
    static let blackAndWhite: LookID = "black_and_white"
    /// A still, aged silver print (`OldPhotoLook`): toned monochrome, neutral-to-warm gray, with a
    /// soft highlight glow, cream paper, fine grain, uneven fading toward the edges, one thin
    /// crack, a dog-eared corner and a few specks. Nothing flickers; the print's marks move with
    /// the picture and keep off faces.
    static let oldPhoto: LookID = "old_photo"

    /// The looks this build renders, in picker order.
    static let all: [LookID] = [.original, .blackAndWhite, .oldPhoto]

    /// The look that renders: an unknown one renders as Original.
    var resolved: LookID { Self.all.contains(self) ? self : .original }

    /// Short name for the look chips and cards.
    var title: String {
        switch resolved {
        case .blackAndWhite: "B&W"
        case .oldPhoto: "Old photo"
        default: "Original"
        }
    }

    /// Name VoiceOver reads ("B&W" would be spelled out).
    var spokenName: String {
        switch resolved {
        case .blackAndWhite: "Black and white"
        case .oldPhoto: "Old photo"
        default: "Original"
        }
    }

    /// The description line under the editor's look cards.
    var summary: String {
        switch resolved {
        case .blackAndWhite: "Crisp black and white"
        case .oldPhoto: "An aged print: soft glow, faded edges, a crack and specks"
        default: "Your video as generated"
        }
    }

    /// The look turns the picture monochrome, so a colorized photo loses its color under it (the
    /// Photo card says so). Old photo is toned monochrome.
    var removesColor: Bool { resolved == .blackAndWhite || resolved == .oldPhoto }
}

/// The text's style preset (`TextStylePreset`). An unknown one renders as Clean.
struct TextStyleID: Hashable, Sendable, Codable, ExpressibleByStringLiteral {
    let rawValue: String

    init(_ rawValue: String) { self.rawValue = rawValue }
    init(stringLiteral value: String) { rawValue = value }
    init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    static let clean: TextStyleID = "clean", bold: TextStyleID = "bold", outline: TextStyleID = "outline"
    static let label: TextStyleID = "label", neon: TextStyleID = "neon", classic: TextStyleID = "classic"

    /// The styles this build renders, in picker order.
    static let all: [TextStyleID] = [.clean, .bold, .outline, .label, .neon, .classic]

    /// The style that renders: an unknown one renders as Clean.
    var resolved: TextStyleID { Self.all.contains(self) ? self : .clean }
}

/// How the text comes in at the start of every loop (`TextAnimation`). An unknown one plays
/// as Fade.
struct TextAnimationID: Hashable, Sendable, Codable, ExpressibleByStringLiteral {
    let rawValue: String

    init(_ rawValue: String) { self.rawValue = rawValue }
    init(stringLiteral value: String) { rawValue = value }
    init(from decoder: Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    static let none: TextAnimationID = "none", fade: TextAnimationID = "fade", rise: TextAnimationID = "rise"
    static let pop: TextAnimationID = "pop", typewriter: TextAnimationID = "typewriter"

    /// The animations this build plays, in picker order.
    static let all: [TextAnimationID] = [.none, .fade, .rise, .pop, .typewriter]

    /// The animation that plays: an unknown one plays as Fade.
    var resolved: TextAnimationID { Self.all.contains(self) ? self : .fade }

    /// Name on the animation chip.
    var title: String {
        switch resolved {
        case .none: "None"
        case .rise: "Rise"
        case .pop: "Pop"
        case .typewriter: "Typewriter"
        default: "Fade"
        }
    }
}

/// Where the text sits (`SafeZone.layerRect`). An unknown value decodes as Bottom.
enum TextPosition: String, Codable, Sendable, CaseIterable {
    case top, middle, bottom

    init(from decoder: Decoder) throws {
        self = TextPosition(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .bottom
    }

    /// Name in the position picker.
    var title: String {
        switch self {
        case .top: "Top"
        case .middle: "Middle"
        case .bottom: "Bottom"
        }
    }
}

/// What the text layer draws behind the glyphs. An unknown value decodes as none.
enum TextBackdrop: String, Codable, Sendable {
    /// Nothing: the preset's own shadow, stroke, pill or glow carries the contrast.
    case none
    /// A soft dark (or, behind dark text, light) rounded box around the text block.
    case scrim

    init(from decoder: Decoder) throws {
        self = TextBackdrop(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .none
    }
}

// MARK: - Text

/// A free placement: where the text layer's center sits, as fractions of the frame's width
/// and height (y down). Set when the user drags the text; nil means "use the Top / Middle /
/// Bottom preset". `SafeZone.layerRect` clamps it so the layer stays inside the free area.
struct TextAnchor: Codable, Hashable, Sendable {
    var x: Double
    var y: Double
}

/// The text on the video: one block of up to 3 lines, laid out by `TextLayout`.
struct TextOverlay: Codable, Hashable, Sendable {
    /// What the user typed, trimmed (`TextLimits.committed`), in the case they typed it.
    var content: String
    var style: TextStyleID = .clean
    /// The fill color: a `Swatch`, or any stored color, which renders as stored.
    var color: HexColor = Swatch.white.hex
    var position: TextPosition = .bottom
    var animation: TextAnimationID = .fade
    /// Decided by the editor's readability check and stored, so the preview, the export and
    /// any backend agree.
    var backdrop: TextBackdrop = .none
    /// Where the user dragged the text to; nil uses `position`. Not written when nil, so clips
    /// saved before free placement read and write exactly as they did.
    var anchor: TextAnchor?
    /// How much the user pinched the text larger or smaller: 1 is the size the style fitted
    /// to. The layout (and so the line breaks) never changes; the layer is drawn at this
    /// multiple. Not written when it is 1.
    var sizeScale: Double = 1

    init(content: String, style: TextStyleID = .clean, color: HexColor = Swatch.white.hex,
         position: TextPosition = .bottom, animation: TextAnimationID = .fade, backdrop: TextBackdrop = .none,
         anchor: TextAnchor? = nil, sizeScale: Double = 1) {
        self.content = content
        self.style = style
        self.color = color
        self.position = position
        self.animation = animation
        self.backdrop = backdrop
        self.anchor = anchor
        self.sizeScale = SafeZone.clampedSizeScale(sizeScale)
    }

    private enum CodingKeys: String, CodingKey { case content, style, color, position, animation, backdrop, anchor, sizeScale }

    /// `content` is required: without it the whole text block is dropped. Every other field
    /// falls back to its default when it's missing or unreadable (a malformed color, say).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        content = try c.decode(String.self, forKey: .content)
        style = (try? c.decodeIfPresent(TextStyleID.self, forKey: .style)) ?? .clean
        color = (try? c.decodeIfPresent(HexColor.self, forKey: .color)) ?? Swatch.white.hex
        position = (try? c.decodeIfPresent(TextPosition.self, forKey: .position)) ?? .bottom
        animation = (try? c.decodeIfPresent(TextAnimationID.self, forKey: .animation)) ?? .fade
        backdrop = (try? c.decodeIfPresent(TextBackdrop.self, forKey: .backdrop)) ?? .none
        let stored = try? c.decodeIfPresent(TextAnchor.self, forKey: .anchor)
        anchor = (stored ?? nil).flatMap { $0.x.isFinite && $0.y.isFinite ? $0 : nil }
        sizeScale = SafeZone.clampedSizeScale((try? c.decodeIfPresent(Double.self, forKey: .sizeScale)) ?? 1)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(content, forKey: .content)
        try c.encode(style, forKey: .style)
        try c.encode(color, forKey: .color)
        try c.encode(position, forKey: .position)
        try c.encode(animation, forKey: .animation)
        try c.encode(backdrop, forKey: .backdrop)
        try c.encodeIfPresent(anchor, forKey: .anchor)
        if sizeScale != 1 { try c.encode(sizeScale, forKey: .sizeScale) }
    }
}

/// Hard caps on the text, checked on the committed string. The number of lines after
/// wrapping depends on the style, so `TextLayout` checks `maxLines`; the rest need only the
/// string.
enum TextLimits {
    /// Grapheme clusters (`String.count`).
    static let maxGraphemes = 80
    /// Lines after wrapping.
    static let maxLines = 3
    /// Line breaks the user typed.
    static let maxNewlines = 2
    /// Unicode scalars in the whole text.
    static let maxScalars = 240
    /// Unicode scalars in one grapheme: guards against Zalgo text and pathological clusters
    /// (the longest emoji sequences, a couple with skin tones, have 10).
    static let maxScalarsPerGrapheme = 10

    /// Whether `text` is within every cap that doesn't need a layout. It stops at the first
    /// cap exceeded, so a huge paste costs no more than the caps themselves.
    static func passesCaps(_ text: String) -> Bool {
        var graphemes = 0, scalars = 0, newlines = 0
        for character in text {
            let count = character.unicodeScalars.count
            graphemes += 1
            scalars += count
            if character.isNewline { newlines += 1 }  // "\r\n" is one grapheme, one line break
            if graphemes > maxGraphemes || scalars > maxScalars || newlines > maxNewlines
                || count > maxScalarsPerGrapheme {
                return false
            }
        }
        return true
    }

    /// Trimmed for storage; nil when nothing is left. Whole graphemes are trimmed, so a
    /// combining mark on a leading space goes with it rather than being left dangling.
    static func committed(_ raw: String) -> String? {
        guard let first = raw.firstIndex(where: { !$0.isWhitespace }),
              let last = raw.lastIndex(where: { !$0.isWhitespace }) else { return nil }
        return String(raw[first...last])
    }
}
