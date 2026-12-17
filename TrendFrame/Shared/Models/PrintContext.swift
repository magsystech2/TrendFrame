import CoreGraphics
import Foundation

/// What the Old photo print needs to know about the photo under it, so the damage keeps off
/// faces and differs from photo to photo (amendment P.4).
///
/// It is measured once per photo, as the photo will be animated (after Restore and Colorize), by
/// `PrintContext.make(photo:)` (`PrintContextBuilder.swift`), stored with the clip, and handed to
/// every Old photo render of that clip, so the preview, the export and any later re-finish draw
/// the same marks. Sample artwork and anything without a photo use `.none`.
///
/// `faces` are in the canonical 9:16 print, normalized 0…1 with y down, at the base framing: the
/// photo aspect-filled into the frame before any camera motion. That is the coordinate space of
/// the print's `marks` layer, which then moves with the picture.
struct PrintContext: Sendable, Hashable, Codable {
    /// The largest faces (at most `maxFaces`), sorted so the same photo always gives the same
    /// context.
    var faces: [CGRect]
    /// Picks among the print's damage layouts: an FNV-1a hash of an 8×8 grayscale thumbnail of
    /// the photo, so it is stable for one photo and differs across photos.
    var seed: UInt32

    /// Faces kept per photo: the largest ones.
    static let maxFaces = 6

    /// No faces, seed 0: sample artwork, a clip made before contexts existed, tests.
    static let none = PrintContext(faces: [], seed: 0)

    init(faces: [CGRect], seed: UInt32) {
        self.faces = faces
        self.seed = seed
    }

    private enum CodingKeys: String, CodingKey { case faces, seed }

    /// Lenient: a missing or unreadable field falls back to `.none`'s value, and faces that
    /// aren't finite, positive-sized rectangles are dropped. So a malformed context never stops
    /// a clip from rendering; at worst its damage ignores the faces.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = (try? c.decodeIfPresent([CGRect].self, forKey: .faces)) ?? []
        faces = Array(decoded.filter { rect in
            [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite) && rect.width > 0 && rect.height > 0
        }.prefix(Self.maxFaces))
        seed = (try? c.decodeIfPresent(UInt32.self, forKey: .seed)) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(faces, forKey: .faces)
        try c.encode(seed, forKey: .seed)
    }
}
