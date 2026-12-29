import CoreGraphics
import Foundation

/// The photo's camera motion in a finished frame, so a look's print can move with the picture
/// (amendment P.3). In a real animated old photo the camera moves over the print: the crack,
/// the specks and the grain travel with the face under them, not with the screen.
///
/// `transform(frame:renderSize:)` is the photo's transform on master frame `i`, the one
/// `CGFrameRenderer` drew it with, in Core Image coordinates (origin bottom-left, y up):
///
///     T_ci = F · T_cg · F,   T_cg = FrameComposer.photoTransform(MotionEngine.frame(for: config,
///                                     at: i / frameCount, aspect:, overscan:), size: renderSize)
///                            F(x, y) = (x, H − y)
///
/// with VideoRenderer's time mapping `t = i / frameCount`. It maps a point of the base framing
/// (the photo aspect-filled into the frame before any camera motion) to where that point is on
/// frame `i`. Pure and deterministic, like the composer: the preview, the export and the stills
/// get the same transform for the same frame.
///
/// Identity for `.none`, a missing config (a template no longer in the catalog) and frames that
/// aren't 9:16 (the 84×84 look chips show a still center crop).
struct PictureMotion: Sendable {
    /// The template's motion; nil for none.
    let config: ModelConfig?
    /// The master's frame count N (`round(duration × fps)`, as VideoRenderer makes it).
    let frameCount: Int
    /// The clip's overscan for a 9:16 frame, worked out once (it is one value per clip).
    private let overscan916: Double

    init(config: ModelConfig?, frameCount: Int) {
        // A scene moves its layers apart, or lays the photo out in a print: the frame has no one
        // motion, so a look's marks stay with the frame.
        self.config = config?.knownScene == nil ? config : nil
        self.frameCount = max(1, frameCount)
        overscan916 = config.map { MotionEngine.overscan(for: $0, aspect: 9.0 / 16.0) } ?? 1
    }

    /// No motion: every frame's transform is the identity.
    static let none = PictureMotion(config: nil, frameCount: 1)

    /// The photo's transform on frame `i` of a `renderSize` frame, in Core Image coordinates.
    func transform(frame i: Int, renderSize: CGSize) -> CGAffineTransform {
        let w = renderSize.width, h = renderSize.height
        // 9:16 only (within a pixel, the snap `OldPhotoLook.canonicalSize` uses).
        guard let config, w > 0, h > 0, abs(w * 16 / 9 - h) < 1 else { return .identity }
        // The same aspect and overscan `FrameComposer.ops` uses for a frame of this size.
        let aspect = Double(w / h)
        let overscan = aspect == 9.0 / 16.0 ? overscan916 : MotionEngine.overscan(for: config, aspect: aspect)
        let motion = MotionEngine.frame(for: config, at: Double(i) / Double(frameCount), aspect: aspect, overscan: overscan)
        let cg = FrameComposer.photoTransform(motion, size: renderSize)
        // y-down composer space to y-up Core Image space: F · T_cg · F (F is its own inverse).
        let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
        return flip.concatenating(cg).concatenating(flip)
    }
}
