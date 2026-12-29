import CoreGraphics
import CoreImage
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Live, looping preview of a template in a look other than Original: the template screen's
/// preview and the generation progress card. (Original keeps the cheaper `MotionPreview`,
/// except for the layered scenes, which only this renderer draws.)
///
/// Every frame is the export's own frame at a smaller size: the export's motion renderer
/// (`CGFrameRenderer`, drawing the same `FrameComposer` steps at the same time) at 432×768 px,
/// then the finish's `LookRenderer` with the same frame index, frame count and `LookTuning`. So
/// the look the user picks here, grain, dust and flicker included, is the look that gets
/// generated; only the resolution differs. Old photo's print moves with the picture and keeps off
/// the photo's faces: the preview draws it with its own `PictureMotion` (the frame count of this
/// loop) and the photo's `PrintContext`, so it shows the marks the export will draw.
///
/// A `LookPreviewPump` draws the frames off the main thread, one ahead of the display: at frame k
/// the view shows the newest frame that's ready and asks for k + 1. Plays at the export's 30 fps,
/// and shows one still frame under Reduce Motion.
struct FinishedMotionPreview: View {
    /// The photo, upright: the user's photo at about 2× the preview (`renderablePhoto(for:)`),
    /// or the template's artwork (`ArtworkCache.cgImage(for:)`).
    let photo: CGImage
    /// The photo's own depth (`UIImage.photoDepth`), for the 3D templates.
    var depth: PhotoDepth?
    let config: ModelConfig
    let look: LookID
    /// LineCut's film grain and warm light, as the export draws them.
    var grain = false
    var light = false
    var isPlaying = true
    /// The user pressed play, so it moves under Reduce Motion too.
    var isChosen = false
    /// The photo's faces and print seed (`PhotoSession.printContext`; `.none` for the Sample photo
    /// and the template's artwork). A new context gets a new pump.
    var print: PrintContext = .none

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// When this preview appeared, so the loop starts from the first frame.
    @State private var start = Date()
    @State private var buffer = LookPreviewBuffer()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !isPlaying || isStill)) { timeline in
            let k = frameIndex(at: timeline.date)
            LookPreviewFrame(buffer: buffer, index: k)
                .onChange(of: k, initial: true) { _, k in buffer.show(k) }
        }
        .clipped()
        .accessibilityHidden(true)
        // A new look keeps the pump and its prepared photo; a new photo or template gets a new
        // pump. Either way the frame on screen stays until the first new one replaces it, so
        // switching never flashes black.
        .onChange(of: ClipFinish(look: look, grain: grain, light: light), initial: true) { _, finish in buffer.setFinish(finish) }
        .task(id: PumpSource(photo: ObjectIdentifier(photo), config: config, print: print)) {
            buffer.load(LookPreviewPump(photo: photo, depth: depth, config: config, print: print))
        }
    }

    private var isStill: Bool { reduceMotion && !isChosen }

    /// The frame to show at `date`: i = floor(t·N) for the loop time t, which is the frame
    /// index the look is seeded with (`LookRenderer`), as in the export.
    private func frameIndex(at date: Date) -> Int {
        let n = LookPreviewPump.frameCount(for: config)
        if isStill {
            return min(n - 1, Int(MotionEngine.thumbnailTime(for: config) * Double(n)))
        }
        // Paused: hold the frame on screen. (Frames arriving still update the view.)
        if !isPlaying, let held = buffer.shownFrame { return held }
        let duration = max(config.clipDuration, 0.1)
        let t = max(0, date.timeIntervalSince(start)).truncatingRemainder(dividingBy: duration) / duration
        return min(n - 1, Int(t * Double(n)))
    }

    /// What the pump draws from: any change gets a new pump.
    private struct PumpSource: Equatable {
        let photo: ObjectIdentifier
        let config: ModelConfig
        let print: PrintContext
    }
}

/// One frame of the preview: the newest ready frame for `index`, aspect-filling the view.
private struct LookPreviewFrame: View {
    let buffer: LookPreviewBuffer
    let index: Int

    var body: some View {
        // Every frame starts from black, so black is what the first one replaces.
        Color.black
            .overlay {
                if let image = buffer.image(for: index) {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                }
            }
            .clipped()
    }
}

// MARK: - Frame pacing

/// The frames a `FinishedMotionPreview` shows, and the pacing that keeps its pump one frame
/// ahead of the display.
///
/// The pump draws one frame at a time. When it finishes, the buffer asks for the frame after the
/// one on screen (or, for a new pump or look, that frame itself), so a pump that falls behind
/// skips frames instead of queueing them. A frame drawn early waits for its tick:
/// `image(for:)` never shows a frame ahead of the clock.
@MainActor
@Observable
final class LookPreviewBuffer {
    private struct Frame {
        let index: Int
        let image: CGImage
        /// Which pump and look it was drawn for (see `generation`).
        let generation: Int
    }

    /// The newest frames, oldest first. Once the current pump and look have one, only theirs.
    private var frames: [Frame] = []
    @ObservationIgnored private var pump: LookPreviewPump?
    @ObservationIgnored private var finish = ClipFinish.identity
    @ObservationIgnored private var frameCount = 1
    /// Bumped by every new pump or look, so older frames are told apart and dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var isDrawing = false
    /// The frame index the display is on: the latest `show`.
    @ObservationIgnored private(set) var shownFrame: Int?

    /// Enough for the frame on screen, the one ahead, and one spare.
    private static let capacity = 3

    /// Starts drawing from `pump`, replacing the previous pump, in the current look.
    func load(_ pump: LookPreviewPump) {
        self.pump = pump
        frameCount = pump.frameCount
        restart()
    }

    /// Switches the look. The pump and its prepared photo stay. The view calls it with every
    /// look it shows, first to last, so the newest look always wins over a pump still loading.
    func setFinish(_ finish: ClipFinish) {
        guard finish != self.finish else { return }
        self.finish = finish
        restart()
    }

    /// The display is on frame `k`: keep the pump one ahead of it.
    func show(_ k: Int) {
        shownFrame = k
        drawNext()
    }

    /// The newest ready frame that isn't ahead of `k`: frame `k` itself when it was drawn in
    /// time. Until the current pump and look have drawn one, the last frame drawn before.
    func image(for k: Int) -> CGImage? {
        let current = frames.filter { $0.generation == generation }
        guard !current.isEmpty else { return frames.last?.image }
        if let exact = current.last(where: { $0.index == k }) { return exact.image }
        let ahead = (k + 1) % frameCount
        return (current.last { $0.index != ahead } ?? current.last)?.image
    }

    private func restart() {
        generation += 1
        // A draw still running finishes on its own and is dropped.
        isDrawing = false
        drawNext()
    }

    /// The frame the pump should draw next: the one after the frame on screen or, until the
    /// current pump and look have drawn one, the frame on screen itself, so their first frame
    /// is never ahead of the clock. (The view shows a frame as soon as it's ready.)
    private var wanted: Int? {
        guard let shownFrame else { return nil }
        let k = (shownFrame % frameCount + frameCount) % frameCount
        let hasCurrent = frames.contains { $0.generation == generation }
        return hasCurrent ? (k + 1) % frameCount : k
    }

    private func drawNext() {
        guard !isDrawing, let pump, let target = wanted,
              !frames.contains(where: { $0.generation == generation && $0.index == target })
        else { return }
        isDrawing = true
        let generation = self.generation, finish = self.finish
        Task {
            let image = await pump.frame(target, finish: finish)
            // Replaced meanwhile: the new pump or look has its own draws.
            guard generation == self.generation else { return }
            isDrawing = false
            if let image {
                frames.removeAll { $0.generation != generation || $0.index == target }
                frames.append(Frame(index: target, image: image, generation: generation))
                if frames.count > Self.capacity { frames.removeFirst(frames.count - Self.capacity) }
            }
            drawNext()
        }
    }
}

// MARK: - Frame pump

/// Draws `FinishedMotionPreview`'s frames off the main thread, one at a time.
///
/// Frame i is the export's frame i (`VideoRenderer.drawFrame`) at 432×768 px: the photo
/// prepared once with the template's grade, the same `FrameComposer` steps at t = i / N drawn
/// by `CGFrameRenderer` into one reusable 8-bit sRGB bitmap, then `LookRenderer` with the
/// template's `LookTuning`, rendered by `FinishContext.shared` like every other finish. N is
/// the export's frame count, so grain, dust, scratches and flicker land on the same frames.
/// The look is chosen per frame, so switching looks reuses the prepared photo.
actor LookPreviewPump {
    /// About the template screen's preview at 2×, and a sixth of a 1080p frame's pixels. Memory
    /// Glow on a 1536 px photo takes about 11 ms a frame on one Apple M3 Max core (9 ms of it
    /// CoreGraphics); lighter templates 3–5 ms.
    static let frameSize = CGSize(width: 432, height: 768)

    /// N, the frames in one loop: `frameCount(for:)`.
    nonisolated let frameCount: Int

    private let photo: CGImage
    private let depth: PhotoDepth?
    private let config: ModelConfig
    private let tuning: LookTuning
    private let size: CGSize
    /// The picture's motion over this loop's frames (amendment P.3) and the photo's print context.
    private let motion: PictureMotion
    private let print: PrintContext
    /// Old photo's static layers for `size` and `print` have been built (the first Old photo frame
    /// would otherwise pay for them).
    private var preparedOldPhoto = false
    /// Made with the first frame, on the pump rather than the caller's thread: the photo as
    /// the export draws it, and the bitmap every frame is drawn into.
    private var prepared: PreparedPhoto?
    private var context: CGContext?

    init(photo: CGImage, depth: PhotoDepth? = nil, config: ModelConfig, size: CGSize = LookPreviewPump.frameSize, print: PrintContext = .none) {
        self.photo = photo
        self.depth = depth
        self.config = config
        self.size = size
        self.print = print
        tuning = LookTuning(effects: config.effects)
        frameCount = Self.frameCount(for: config)
        motion = PictureMotion(config: config, frameCount: frameCount)
    }

    /// The export's frame count at 30 fps, rounded like `VideoRenderer`'s (4.1 s is 123 frames,
    /// 128 bpm over 11 beats is 155). It depends only on the template, never on the device.
    static func frameCount(for config: ModelConfig) -> Int {
        max(1, Int((config.clipDuration * 30).rounded()))
    }

    /// Frame `k` of the loop (wrapped into 0..<N), with the look and film of `finish`.
    func frame(_ k: Int, finish: ClipFinish) -> CGImage? {
        let look = finish.look
        let n = frameCount
        let i = (k % n + n) % n
        if prepared == nil { prepared = CGFrameRenderer.prepare(photo, depth: depth, config: config, frameSize: size) }
        if context == nil { context = Self.bitmap(size) }
        guard let prepared = prepared, let context = context else { return nil }

        // Every frame starts with an opaque black fill, so the bitmap needs no clearing.
        CGFrameRenderer.draw(FrameComposer.ops(for: config, at: Double(i) / Double(n), size: size, info: prepared.info),
                             photo: prepared, in: context, size: size)
        guard let drawn = context.makeImage() else { return nil }
        guard !finish.isIdentity else { return drawn }

        // On a switch to Old photo the print's layers are built here, on the pump, not on the
        // main thread. They are cached by size and context, so a second pump with the same
        // photo reuses them.
        if look.resolved == .oldPhoto, !preparedOldPhoto {
            OldPhotoLook.prepare(renderSize: size, tuning: tuning, print: print)
            preparedOldPhoto = true
        }
        var finished = LookRenderer.apply(look, to: CIImage(cgImage: drawn), frame: i, frameCount: n,
                                          renderSize: size, tuning: tuning,
                                          picture: motion.transform(frame: i, renderSize: size), print: print)
        finished = FilmFinish.draw(finished, grain: finish.grain, light: finish.light, at: Double(i) / 30, size: size)
        // Rendered now, on the pump, not lazily when SwiftUI first draws the image.
        return FinishContext.shared.createCGImage(finished, from: CGRect(origin: .zero, size: size), format: .RGBA8,
                                                  colorSpace: FinishContext.sRGB, deferred: false)
    }

    /// The look chips' thumbnails: a `side`×`side` px center crop of `photo` in every look this
    /// build renders, at frame 0. Original is the plain crop. Synchronous: call it off the main
    /// thread.
    static func thumbnails(of photo: CGImage, tuning: LookTuning, side: Int = 84,
                           print: PrintContext = .none) -> [LookID: CGImage] {
        let size = CGSize(width: side, height: side)
        guard let ctx = bitmap(size) else { return [:] }
        // Black under the photo, as in every frame; high quality, so the big downscale doesn't alias.
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.interpolationQuality = .high
        ctx.draw(photo, in: FrameComposer.photoRect(photoSize: CGSize(width: photo.width, height: photo.height), in: size))
        guard let crop = ctx.makeImage() else { return [:] }

        var thumbnails: [LookID: CGImage] = [.original: crop]
        let source = CIImage(cgImage: crop)
        // The chip is a still center crop (not 9:16), so the picture doesn't move; Old photo's
        // layers for the chip's size are built first.
        if LookID.all.contains(where: { $0.resolved == .oldPhoto }) {
            OldPhotoLook.prepare(renderSize: size, tuning: tuning, print: print)
        }
        for look in LookID.all where look != .original {
            let image = LookRenderer.apply(look, to: source, frame: 0, frameCount: 1, renderSize: size, tuning: tuning,
                                           print: print)
            thumbnails[look] = FinishContext.shared.createCGImage(image, from: CGRect(origin: .zero, size: size),
                                                                  format: .RGBA8, colorSpace: FinishContext.sRGB,
                                                                  deferred: false)
        }
        return thumbnails
    }

    /// An 8-bit sRGB bitmap in the export's pixel format.
    private static func bitmap(_ size: CGSize) -> CGContext? {
        CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: FinishContext.sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
    }
}

// MARK: - The photo

#if canImport(UIKit)
extension FinishedMotionPreview {
    /// `image` as the look preview and the look chips draw it: upright, with its long edge at
    /// most 1536 px (about 2× the preview). Made off the main thread, and kept for the photo
    /// made last, so the template screen and the progress card prepare a photo only once.
    @MainActor
    static func renderablePhoto(for image: UIImage) async -> CGImage? {
        if let cached = cachedRenderablePhoto(for: image) { return cached }
        let made = await Task.detached(priority: .userInitiated) {
            ImageLoader.renderable(image, maxDimension: 1536)
        }.value
        if let made {
            RenderablePhotoCache.source = image
            RenderablePhotoCache.image = made
        }
        return made
    }

    /// The prepared photo, if `image` is the photo prepared last.
    @MainActor
    static func cachedRenderablePhoto(for image: UIImage) -> CGImage? {
        RenderablePhotoCache.source === image ? RenderablePhotoCache.image : nil
    }
}

/// The last photo `renderablePhoto(for:)` made. The photo itself isn't kept alive: once it's
/// gone, so is the match.
@MainActor
private enum RenderablePhotoCache {
    static weak var source: UIImage?
    static var image: CGImage?
}
#endif
