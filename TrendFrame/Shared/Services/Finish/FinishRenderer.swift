import CoreGraphics
import CoreImage
import CoreMedia
import Foundation

/// The finish of one frame: the whole picture the editor preview, the export and the thumbnails
/// show. It is a pure function of the source frame, the frame index, the finish, the watermark
/// flag, the template's tuning and the render size:
///
///     source → Conform.fill → look → text layer (with its scrim) → watermark badge → crop
///
/// A renderer is immutable. The editor builds a new one for every draft and swaps it into a
/// `FinishRendererBox`. Building one lays the text out and draws the resting text layer and the
/// badge, which takes a few milliseconds (up to about 40 for Neon at 4K), so build it off the
/// main thread. Typewriter's partial layers are drawn when a frame first needs them, or ahead
/// of time by `prefetchTypewriterLayers(frames:)`, and the last 8 are kept.
///
/// Placement follows §4.6: a layer bitmap starts on a whole pixel and draws the fraction inside
/// itself, and Core Image (y up) puts a bitmap whose y-down top is `yTop` at `H − yTop − bh`.
final class FinishRenderer: @unchecked Sendable {
    let finish: ClipFinish
    let drawsWatermark: Bool
    let master: MasterInfo
    let renderSize: CGSize
    let tuning: LookTuning
    /// The photo's camera motion over the master, so Old photo's marks travel with the picture
    /// (`PictureMotion`, amendment P.3). `.none` for a still or an unknown template.
    let motion: PictureMotion
    /// The photo's faces and print seed: where Old photo's marks go (amendment P.4).
    let print: PrintContext
    /// The text, laid out by the render rule (`TextLayout.make`, which never fails); nil when
    /// the finish has no text.
    let layout: TextLayout?

    private let text: TextOverlay?
    /// The resting layer's rect on the frame, normalized, y down (`SafeZone.layerRect`).
    private let layerRect: CGRect
    /// Where the text layer's bitmap lands, and the fraction drawn inside it.
    private let placement: LayerPlacement
    /// Pixels per canonical unit: render height / 1920, or render height / 1080 for a 16:9 frame.
    private let deviceScale: CGFloat
    /// `deviceScale` times how much the user pinched the text larger or smaller: the scale the
    /// text layer is drawn at.
    private let textScale: CGFloat
    /// The whole text, in place. Every frame without Typewriter's partial reveal draws this.
    private let restingLayer: CIImage?
    /// The watermark badge, in place; nil when this render draws none.
    private let badge: CIImage?

    /// Typewriter's partial layers by graphemes revealed, the most recently used last.
    private var prefixLayers: [(revealed: Int, image: CIImage)] = []
    private let lock = NSLock()
    private static let prefixCacheSize = 8

    /// Call off the main thread: this lays the text out, draws its resting layer and the badge,
    /// and for Old photo builds the print's static layers for this size (19-40 ms the first time,
    /// then cached), so frame 0 doesn't pay for them.
    ///
    /// `motion` and `print` come from the clip: `PictureMotion(config: clip.template?.modelConfig,
    /// frameCount: master.frameCount)` and `clip.photoInfo.print` (`FinishJob.renderer(for:...)`
    /// does both).
    init(finish: ClipFinish, drawsWatermark: Bool, master: MasterInfo, renderSize: CGSize, tuning: LookTuning,
         motion: PictureMotion = .none, print: PrintContext = .none) {
        self.finish = finish
        self.drawsWatermark = drawsWatermark
        self.master = master
        self.renderSize = renderSize
        self.tuning = tuning
        self.motion = motion
        self.print = print
        if finish.look.resolved == .oldPhoto { OldPhotoLook.prepare(renderSize: renderSize, tuning: tuning, print: print) }
        let wide = renderSize.width > renderSize.height
        let scale = renderSize.height / (wide ? SafeZone.canonicalSize.width : SafeZone.canonicalSize.height)
        deviceScale = scale

        text = finish.text
        var layout: TextLayout?
        var rect = CGRect.zero
        var drawScale = scale
        if let text = finish.text {
            let laidOut = TextLayout.make(text.content, preset: TextStylePreset.preset(text.style))
            layout = laidOut
            rect = laidOut.layerRect(for: text)
            drawScale = scale * CGFloat(laidOut.drawScale(for: text))
            if wide {
                let place = laidOut.wide(for: text)
                rect = rect.applying(place.map)
                drawScale *= place.scale
            }
        }
        self.layout = layout
        layerRect = rect
        textScale = drawScale
        let placement = LayerPlacement(normalizedRect: rect, renderSize: renderSize)
        self.placement = placement
        restingLayer = Self.drawTextLayer(layout, text: finish.text, revealed: nil, placement: placement,
                                          scale: drawScale, renderHeight: renderSize.height)
        badge = drawsWatermark ? Self.drawBadge(renderSize: renderSize, scale: scale) : nil
    }

    /// Frame `i` of the finish, from the master's frame `source`: `renderSize` at the origin.
    func image(source: CIImage, frame i: Int) -> CIImage {
        let frame = CGRect(origin: .zero, size: renderSize)
        var out = Conform.fill(source, into: renderSize)
        // Old photo's print moves with the picture: the photo's transform on this frame (identity
        // for a static template, and for every other look, which ignores it).
        let picture = finish.look.resolved == .oldPhoto ? motion.transform(frame: i, renderSize: renderSize) : .identity
        out = LookRenderer.apply(finish.look, to: out, frame: i, frameCount: master.frameCount,
                                 renderSize: renderSize, tuning: tuning, picture: picture, print: print)
        out = FilmFinish.draw(out, grain: finish.grain, light: finish.light, at: Double(i) / master.fps, size: renderSize)
        // Text and badge go over the look, so their colors are never grained or tinted.
        if let layer = textLayer(frame: i) { out = layer.composited(over: out) }
        if let badge { out = badge.composited(over: out) }
        return out.cropped(to: frame)
    }

    /// Draws Typewriter's partial layers for `frames` ahead of time, several at once, so the
    /// export doesn't wait for them one by one. The exporter calls it every 8 frames; any layer
    /// a frame finds missing is still drawn on demand, so this only ever saves time.
    func prefetchTypewriterLayers(frames: Range<Int>) {
        guard let layout, text?.animation.resolved == .typewriter else { return }
        var wanted: [Int] = []
        for i in frames {
            guard let n = animationState(frame: i).revealed, n > 0, n < layout.graphemeCount,
                  !wanted.contains(n) else { continue }
            wanted.append(n)
        }
        let missing = lock.withLock { wanted.filter { cachedPrefix($0) == nil } }
        guard !missing.isEmpty else { return }
        var drawn = [CIImage?](repeating: nil, count: missing.count)
        drawn.withUnsafeMutableBufferPointer { slots in
            DispatchQueue.concurrentPerform(iterations: missing.count) { k in
                slots[k] = drawTextLayer(revealed: missing[k])
            }
        }
        lock.withLock {
            for (n, image) in zip(missing, drawn) {
                if let image { storePrefix(n, image) }
            }
        }
    }

    // MARK: - Text

    /// The text's animation state on frame `i` (`TextAnimation`, timed by the master's own rate).
    private func animationState(frame i: Int) -> TextAnimationState {
        TextAnimation.state(text?.animation ?? .none, frame: i, fps: master.fps, frameCount: master.frameCount,
                            graphemes: layout?.graphemeCount ?? 0)
    }

    /// The text layer on frame `i`, faded, scaled and moved for its animation; nil when the
    /// frame shows no text.
    private func textLayer(frame i: Int) -> CIImage? {
        guard let layout, let restingLayer else { return nil }
        let state = animationState(frame: i)
        guard state.alpha > 0 else { return nil }

        var layer = restingLayer
        if let revealed = state.revealed, revealed < layout.graphemeCount {
            guard revealed > 0, let prefix = prefixLayer(revealed) else { return nil }
            layer = prefix
        }
        let height = renderSize.height
        if state.scale != 1 {
            // Pop: about the layer's center, in Core Image's y-up pixels.
            let center = CGPoint(x: layerRect.midX * renderSize.width, y: height - layerRect.midY * height)
            layer = layer.transformed(by: CGAffineTransform(translationX: center.x, y: center.y)
                .scaledBy(x: state.scale, y: state.scale)
                .translatedBy(x: -center.x, y: -center.y))
        }
        if state.dy != 0 {
            // Rise: dy is down, Core Image is y up.
            layer = layer.transformed(by: CGAffineTransform(translationX: 0, y: -state.dy * height))
        }
        if state.alpha < 1 {
            layer = layer.applyingFilter("CIColorMatrix", parameters: [
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: state.alpha),
            ])
        }
        return layer
    }

    /// Typewriter's layer with `revealed` graphemes: from the cache, or drawn now and kept.
    private func prefixLayer(_ revealed: Int) -> CIImage? {
        if let cached = lock.withLock({ cachedPrefix(revealed) }) { return cached }
        guard let image = drawTextLayer(revealed: revealed) else { return nil }
        lock.withLock { storePrefix(revealed, image) }
        return image
    }

    /// Typewriter's layer with its first `revealed` graphemes, in place on the frame.
    private func drawTextLayer(revealed: Int) -> CIImage? {
        Self.drawTextLayer(layout, text: text, revealed: revealed, placement: placement, scale: textScale,
                           renderHeight: renderSize.height)
    }

    /// The text layer bitmap in place on the frame: all of it when `revealed` is nil, else
    /// Typewriter's first `revealed` graphemes, drawn from the full layout so nothing reflows.
    private static func drawTextLayer(_ layout: TextLayout?, text: TextOverlay?, revealed: Int?, placement: LayerPlacement,
                                      scale: CGFloat, renderHeight: CGFloat) -> CIImage? {
        guard let layout, let text,
              let bitmap = TextLayerRenderer.render(layout, color: text.color, backdrop: text.backdrop, revealed: revealed,
                                                    scale: scale, fractionalOrigin: placement.fraction)
        else { return nil }
        let origin = placement.ciOrigin(bitmapHeight: bitmap.height, renderHeight: renderHeight)
        return CIImage(cgImage: bitmap).transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y))
    }

    /// The watermark badge in place on a `renderSize` frame, laid out in canonical units like
    /// the text, so it sits in the same spot at every resolution.
    private static func drawBadge(renderSize: CGSize, scale: CGFloat) -> CIImage? {
        let placement = LayerPlacement(normalizedRect: WatermarkBadge.normalizedRect(wide: renderSize.width > renderSize.height),
                                       renderSize: renderSize)
        guard let bitmap = WatermarkBadge.render(scale: scale, fractionalOrigin: placement.fraction) else { return nil }
        let origin = placement.ciOrigin(bitmapHeight: bitmap.height, renderHeight: renderSize.height)
        return CIImage(cgImage: bitmap).transformed(by: CGAffineTransform(translationX: origin.x, y: origin.y))
    }

    // MARK: - Typewriter cache (call with `lock` held)

    private func cachedPrefix(_ revealed: Int) -> CIImage? {
        guard let index = prefixLayers.firstIndex(where: { $0.revealed == revealed }) else { return nil }
        let entry = prefixLayers.remove(at: index)
        prefixLayers.append(entry)
        return entry.image
    }

    private func storePrefix(_ revealed: Int, _ image: CIImage) {
        prefixLayers.removeAll { $0.revealed == revealed }
        prefixLayers.append((revealed, image))
        if prefixLayers.count > Self.prefixCacheSize { prefixLayers.removeFirst(prefixLayers.count - Self.prefixCacheSize) }
    }
}

/// The renderer a live composition draws with, swapped atomically when the editor's draft
/// changes (the pattern of `ProgressBox`, GenerationService.swift). The handler reads it once
/// per frame, so the next frame shows the edit.
final class FinishRendererBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: FinishRenderer

    init(_ renderer: FinishRenderer) {
        current = renderer
    }

    /// A box holding a pass-through renderer (Original, no text, no watermark) until the first
    /// real one is swapped in: the editor creates its box before the master's `MasterInfo` has
    /// loaded. Building it draws nothing.
    convenience init() {
        let placeholder = MasterInfo(naturalSize: SafeZone.canonicalSize, fps: 30,
                                     frameDuration: CMTime(value: 1, timescale: 30), frameCount: 1, hasAudio: false)
        self.init(FinishRenderer(finish: .identity, drawsWatermark: false, master: placeholder,
                                 renderSize: SafeZone.canonicalSize, tuning: LookTuning()))
    }

    var renderer: FinishRenderer {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
}
