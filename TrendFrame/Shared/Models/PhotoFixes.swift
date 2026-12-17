import Foundation

/// The fixes the user turned on for their own photo on the template screen (addendum §D.6):
/// Restore, Colorize, or both, in that order. They run once, before generation, and the
/// generated clip's master has them baked in, so they can't be changed afterwards.
struct PhotoFixes: Codable, Hashable, Sendable {
    var restore: Bool
    var colorize: Bool

    init(restore: Bool = false, colorize: Bool = false) {
        self.restore = restore
        self.colorize = colorize
    }

    /// Neither fix: the photo as picked.
    var isEmpty: Bool { !restore && !colorize }

    /// The Photo card's applied header and History's Photo row: "Restored", "Colorized" or
    /// "Restored and colorized"; nil when nothing was applied.
    var summary: String? {
        switch (restore, colorize) {
        case (true, true): "Restored and colorized"
        case (true, false): "Restored"
        case (false, true): "Colorized"
        case (false, false): nil
        }
    }

    private enum CodingKeys: String, CodingKey { case restore, colorize }

    /// Lenient, like `ClipFinish`: a missing or unreadable flag reads as off.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        restore = (try? c.decodeIfPresent(Bool.self, forKey: .restore)) ?? false
        colorize = (try? c.decodeIfPresent(Bool.self, forKey: .colorize)) ?? false
    }
    // encode(to:) is synthesized from CodingKeys.
}

/// What a clip knows about the photo it was made from, stored as JSON in `Clip.photoInfoData`
/// (amendment P.5, which replaces the addendum's `photoFixesData`):
///
/// ```json
/// {"fixes":{"colorize":true,"restore":true},"print":{"faces":[],"seed":0},"version":1}
/// ```
///
/// - `fixes`: what was baked into the photo, for History's Photo row.
/// - `print`: the faces and the variant seed that place the Old photo print's marks, so every
///   later re-finish of the clip draws the same marks as the template screen did.
///
/// No data (a clip made before this existed) means unknown: no fixes, and `PrintContext.none`.
struct ClipPhotoInfo: Codable, Hashable, Sendable {
    /// Recorded for a backend; this build reads every version the same way.
    static let specVersion = 1
    var version: Int
    var fixes: PhotoFixes
    var print: PrintContext

    /// A clip made before photo info existed, or one whose data can't be read.
    static let unknown = ClipPhotoInfo()

    init(fixes: PhotoFixes = PhotoFixes(), print: PrintContext = .none) {
        version = Self.specVersion
        self.fixes = fixes
        self.print = print
    }

    private enum CodingKeys: String, CodingKey { case version, fixes, print }

    /// Lenient: a missing or unreadable field falls back to its default (no fixes,
    /// `PrintContext.none`), so a malformed or future `photoInfoData` never breaks a clip.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decodeIfPresent(Int.self, forKey: .version)) ?? Self.specVersion
        fixes = (try? c.decodeIfPresent(PhotoFixes.self, forKey: .fixes)) ?? PhotoFixes()
        print = (try? c.decodeIfPresent(PrintContext.self, forKey: .print)) ?? .none
    }
    // encode(to:) is synthesized from CodingKeys.

    /// Sorted keys, so the same info always encodes to the same bytes.
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    func encoded() -> Data { (try? Self.encoder.encode(self)) ?? Data() }

    /// The stored info: `unknown` for no data, or data that isn't a JSON object.
    static func decode(_ data: Data?) -> ClipPhotoInfo {
        data.flatMap { try? JSONDecoder().decode(ClipPhotoInfo.self, from: $0) } ?? .unknown
    }
}
