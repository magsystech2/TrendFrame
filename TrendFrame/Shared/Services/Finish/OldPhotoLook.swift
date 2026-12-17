import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// **Old photo v2**: an aged silver-gelatin print, neutral-to-warm gray, the kind people keep in a
/// shoebox (addendum §A, amendment P). The `.oldPhoto` branch of `LookRenderer.apply` calls it:
///
///     case .oldPhoto:
///         return OldPhotoLook.apply(image, frame: i, frameCount: n, renderSize: renderSize,
///                                   tuning: tuning, marks: marks, picture: picture, print: print)
///
/// Per frame, all on the GPU with built-in filters, sRGB-encoded math:
///   1. Mono       0.75 × (0.30, 0.56, 0.14) mix + 0.25 × max(R, G, B) (`CIDissolveTransition`).
///   2. Softness   Gaussian σ = 0.00055·Hc.
///   3. Halation   highlights above 0.55 rescaled to 0…1, blurred σ = 0.011·Hc at full
///                 resolution, × 0.30, screened over the softened mono.
///   4. Print      one `CIColorCurves` table (1024 entries): logistic S (contrast 4.0, pivot 0.47;
///                 4.8 for `fadedMaster`) from ink (0.072, 0.068, 0.066) to paper
///                 (0.905, 0.880, 0.827), per-channel gamma (0.96, 1, 1.07): split toning.
///   5. Grain      `LookGrain` at 1.1 px per texel at Hc = 1920, strength 0.20 × tuning.grain,
///                 soft light. It is in the print, so it **moves with the picture**. Below
///                 Hc = 1920 the field is the 1080×1920 field Lanczos-downscaled once (cached), so
///                 the preview shows the export's grain.
///   6. Paper      multiply by a cached 270×480 field, **fixed to the frame**: uneven lens falloff
///                 (0.30 × vignette), ±2.5% mottle, yellowing toward the edges.
///   7. Age        source-over, first the **fixed** `fixedAge` (uneven fading toward the edges, worn
///                 corners: the print's border), then the print's `marks` **moved with the
///                 picture**: one continuous crack showing the paper, a dog-ear crease, scuffs, 12
///                 pinholes + 6 dust specks, a hair, 17 foxing spots and a faint tide-line stain.
///   8. Clamp, crop.
///
/// The picture's motion comes in as `picture` (`PictureMotion.transform(frame:renderSize:)`): the
/// camera moves over the print, so the crack, the specks and the grain travel with the face under
/// them, as in a real animated old photo, while the print's border stays put. The photo's
/// `PrintContext` picks one of four damage layouts per photo and keeps the damage off faces.
///
/// Hc is the height of the canonical 9:16 print that aspect-fills the render frame: the frame's
/// own height for every 9:16 render, so 432×768, 1080×1920 and 2160×3840 show the same print,
/// and a square chip thumbnail shows the print's center instead of a squashed print. Nothing
/// depends on the frame index except through `picture`: with a still picture every frame is the
/// same, so the look adds a zero step at the loop point, and the same (render size, tuning,
/// print, picture) always gives the same bytes.
enum OldPhotoLook {
    // MARK: Parameters (distances × Hc unless stated)

    static let mix = CIVector(x: 0.30, y: 0.56, z: 0.14, w: 0)
    static let maxShare = 0.25
    static let softness = 0.00055
    static let halationThreshold = 0.55, halationRadius = 0.011, halationStrength = 0.30
    /// The glow is spread at full resolution: a ¼-size glow measured identical (70.5–74 dB) but
    /// slower, as `CIGaussianBlur` already works at reduced size for a large σ.
    static let glowScale = 1.0
    static let ink = (r: 0.072, g: 0.068, b: 0.066)
    static let paper = (r: 0.905, g: 0.880, b: 0.827)
    static let contrast = 4.0, contrastFadedMaster = 4.8, pivot = 0.47
    static let toneGamma = (r: 0.96, g: 1.0, b: 1.07)
    static let grainStrength = 0.20, grainCell = 1.1        // strength × tuning.grain; px per texel at Hc = 1920
    static let falloff = 0.30                               // × tuning.vignette
    static let coarse = (w: 270, h: 480)                    // the low-frequency fields, every size
    static let maxLayerHeight = 1920                        // marks and corners are built at most this tall
    static let referenceHeight = 1920.0                     // grain is defined at this height
    /// The canonical print's width in units of its height.
    static let printAspect = 9.0 / 16.0
    /// The small grain field reaches this fraction of the frame past every edge, so the picture
    /// can carry it anywhere without showing an edge.
    static let grainMargin = 0.25

    // MARK: The look

    static func apply(_ image: CIImage, frame i: Int, frameCount n: Int, renderSize: CGSize,
                      tuning: LookTuning, marks: LookRenderer.Marks = .all,
                      picture: CGAffineTransform = .identity, print: PrintContext = .none) -> CIImage {
        guard renderSize.width > 0, renderSize.height > 0 else { return image }
        let damage = marks.contains(.dust) || marks.contains(.scratch)
        let layers = Cache.shared.layers(for: renderSize, vignette: tuning.vignette, damage: damage, print: print)
        return render(image, layers: layers, renderSize: renderSize, tuning: tuning,
                      grain: marks.contains(.grain), picture: picture)
    }

    /// Steps 1–8 over prepared `layers` (`apply` takes them from the cache; tests pass their own,
    /// for example a probe `marks` layer).
    static func render(_ image: CIImage, layers: Layers, renderSize: CGSize, tuning: LookTuning,
                       grain drawsGrain: Bool, picture: CGAffineTransform) -> CIImage {
        let frame = CGRect(origin: .zero, size: renderSize)
        let hc = Double(canonicalSize(for: renderSize).height)
        let moves = !picture.isIdentity

        // 1–2. Mono, softened. A quarter of max(R, G, B) keeps saturated colors from going muddy.
        let weighted = matrix(image, r: mix, g: mix, b: mix, bias: CIVector(x: 0, y: 0, z: 0, w: 0))
        let mono = weighted.applyingFilter("CIDissolveTransition", parameters: [
            kCIInputTargetImageKey: image.applyingFilter("CIMaximumComponent"), kCIInputTimeKey: maxShare])
        let soft = mono.clampedToExtent().applyingGaussianBlur(sigma: softness * hc).cropped(to: frame)

        // 3. Halation: the highlights, spread wide at full resolution, screened back.
        let t = halationThreshold, gain = 1 / (1 - t), k = halationStrength
        let hi = clamp(matrix(soft, r: CIVector(x: gain, y: 0, z: 0, w: 0), g: CIVector(x: 0, y: gain, z: 0, w: 0),
                              b: CIVector(x: 0, y: 0, z: gain, w: 0),
                              bias: CIVector(x: -t * gain, y: -t * gain, z: -t * gain, w: 0)))
        let spread = hi.clampedToExtent().applyingGaussianBlur(sigma: halationRadius * hc).cropped(to: frame)
        let glow = matrix(spread, r: CIVector(x: k, y: 0, z: 0, w: 0), g: CIVector(x: 0, y: k, z: 0, w: 0),
                          b: CIVector(x: 0, y: 0, z: k, w: 0), bias: CIVector(x: 0, y: 0, z: 0, w: 0))
        var out = glow.applyingFilter("CIScreenBlendMode", parameters: [kCIInputBackgroundImageKey: soft])

        // 4. Print curve and split toning.
        out = out.applyingFilter("CIColorCurves", parameters: [
            "inputCurvesData": tuning.fadedMaster ? fadedCurve : printCurve,
            "inputCurvesDomain": CIVector(x: 0, y: 1),
            "inputColorSpace": FinishContext.sRGB,
        ])

        // 5. Grain in the emulsion, carried by the picture (before 6–7, so the crack and the
        //    pinholes over it show clean paper).
        let g = grainStrength * tuning.grain
        if drawsGrain, g > 0 {
            let field = (moves ? layers.grain.transformed(by: picture) : layers.grain).cropped(to: frame)
            let unit = matrix(field, r: CIVector(x: g, y: 0, z: 0, w: 0), g: CIVector(x: 0, y: g, z: 0, w: 0),
                              b: CIVector(x: 0, y: 0, z: g, w: 0),
                              bias: CIVector(x: 0.5 * (1 - g), y: 0.5 * (1 - g), z: 0.5 * (1 - g), w: 0))
            out = unit.applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: out])
        }

        // 6. Paper (multiply), fixed to the frame.
        out = layers.paper.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: out])

        // 7. The print's border (fixed), then its marks, moved with the picture.
        out = layers.fixedAge.composited(over: out)
        let marks = moves ? layers.marks.transformed(by: picture) : layers.marks
        out = marks.cropped(to: frame).composited(over: out)
        return clamp(out).cropped(to: frame)
    }

    /// Builds the static layers for `renderSize` and `print` ahead of the first frame (off the
    /// main thread), so frame 0 doesn't pay for them (19–40 ms on an M3 Max). Call it when a
    /// composition, an export or a preview pump is made for Old photo.
    static func prepare(renderSize: CGSize, tuning: LookTuning, print: PrintContext = .none) {
        guard renderSize.width > 0, renderSize.height > 0 else { return }
        _ = Cache.shared.layers(for: renderSize, vignette: tuning.vignette, damage: true, print: print)
    }

    /// Drops every cached layer: on a memory warning, when the scene goes to the background, in tests.
    static func purge() { Cache.shared.removeAll() }

    /// Drops the cached layers of one render size, for example after a 2160×3840 export.
    static func purge(renderSize: CGSize) { Cache.shared.remove(renderSize: renderSize) }

    /// The 9:16 print that aspect-fills `size`: `size` itself for every 9:16 render.
    static func canonicalSize(for size: CGSize) -> CGSize {
        let scale = max(size.width / 9, size.height / 16)
        // Snap to the frame when it is (within a pixel of) 9:16.
        if abs(size.width * 16 / 9 - size.height) < 1 { return size }
        return CGSize(width: 9 * scale, height: 16 * scale)
    }

    /// The aspect-fill, centered, of an `imageSize` layer (made for the canonical print) into
    /// `frame`: the identity for a 9:16 layer of the frame's size.
    static func placement(imageSize: CGSize, into frame: CGRect) -> CGAffineTransform {
        let scale = max(frame.width / imageSize.width, frame.height / imageSize.height)
        let tx = (frame.width - imageSize.width * scale) / 2, ty = (frame.height - imageSize.height * scale) / 2
        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: tx, ty: ty)
    }

    /// A fixed, opaque layer for the canonical print, aspect-filled into `frame` with its edges
    /// clamped (so the frame's border pixels never blend with transparency), cropped.
    static func place(_ image: CIImage, imageSize: CGSize, into frame: CGRect) -> CIImage {
        let fit = placement(imageSize: imageSize, into: frame)
        if fit.isIdentity { return image.cropped(to: frame) }
        return image.clampedToExtent().transformed(by: fit).cropped(to: frame)
    }

    // MARK: Tone

    /// The print response of a mono value v: a logistic S normalized to 0…1 (toe and shoulder),
    /// then per channel from ink to paper with its own gamma.
    static func tone(_ v: Double, contrast c: Double) -> (r: Double, g: Double, b: Double) {
        func logistic(_ x: Double) -> Double { 1 / (1 + exp(-c * (x - pivot))) }
        let s = min(max((logistic(v) - logistic(0)) / (logistic(1) - logistic(0)), 0), 1)
        return (ink.r + (paper.r - ink.r) * pow(s, toneGamma.r),
                ink.g + (paper.g - ink.g) * pow(s, toneGamma.g),
                ink.b + (paper.b - ink.b) * pow(s, toneGamma.b))
    }

    /// `tone` as `CIColorCurves` data: 1024 RGB Float entries over 0…1. `CIColorCurves` with
    /// `inputColorSpace` = sRGB is exact on encoded values (0.11/255 off the formula).
    static func curveData(contrast c: Double) -> Data {
        let count = 1024
        var table = [Float](repeating: 0, count: count * 3)
        for j in 0..<count {
            let t = tone(Double(j) / Double(count - 1), contrast: c)
            table[3 * j] = Float(t.r); table[3 * j + 1] = Float(t.g); table[3 * j + 2] = Float(t.b)
        }
        return table.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    static let printCurve = curveData(contrast: contrast)
    static let fadedCurve = curveData(contrast: contrastFadedMaster)

    // MARK: Layers and their cache

    /// One render size's layers, all in frame coordinates (y up).
    struct Layers {
        /// Unit grain field around 50% gray (strength applied per frame) at the base framing: the
        /// infinite `LookGrain` tile, or the small field with its margins, clamped. Moved by the
        /// picture per frame.
        let grain: CIImage
        /// Multiply layer, opaque, fixed to the frame.
        let paper: CIImage
        /// Source-over layer fixed to the frame: the edge fade and, with damage, the worn corners.
        let fixedAge: CIImage
        /// The print's marks at the base framing, transparent elsewhere (empty without damage).
        /// Moved by the picture per frame.
        let marks: CIImage
    }

    /// A small bitmap placed in a layer: the worn corners, the foxing clusters, the stain.
    struct Patch {
        let image: CGImage
        /// Its bottom-left corner in layer pixels (y up), and its scale to layer pixels.
        let origin: CGPoint
        let scale: CGFloat
        var bytes: Int { image.bytesPerRow * image.height }
        var ciImage: CIImage {
            CIImage(cgImage: image).transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: origin.x, ty: origin.y))
        }
    }

    /// One layout's marks at one layer size: the neutral marks as 8-bit gray + alpha on the
    /// dark-to-paper ramp (half the memory of RGBA), plus the colored stain and foxing patches.
    struct MarksBitmaps {
        let gray: Data
        let width: Int, height: Int
        let below: [Patch], above: [Patch]
        /// The marks in layer pixels (y up), made once: the stain, the neutral marks, the foxing.
        let image: CIImage

        init(gray: Data, width: Int, height: Int, below: [Patch], above: [Patch]) {
            self.gray = gray; self.width = width; self.height = height; self.below = below; self.above = above
            let la = CIImage(bitmapData: gray, bytesPerRow: width * 2, size: CGSize(width: width, height: height),
                             format: .LA8, colorSpace: nil)
            // L (unpremultiplied by CIColorMatrix) → dark + (paper − dark)·L: exact under
            // source-over, so overlapping marks mix as they were drawn.
            let d = markDark, p = paperShow
            var out = OldPhotoLook.matrix(la, r: CIVector(x: p.r - d.r, y: 0, z: 0, w: 0),
                                          g: CIVector(x: 0, y: p.g - d.g, z: 0, w: 0),
                                          b: CIVector(x: 0, y: 0, z: p.b - d.b, w: 0),
                                          bias: CIVector(x: d.r, y: d.g, z: d.b, w: 0))
            for patch in below { out = out.composited(over: patch.ciImage) }
            for patch in above { out = patch.ciImage.composited(over: out) }
            image = out
        }

        var bytes: Int { gray.count + (below + above).reduce(0) { $0 + $1.bytes } }
    }

    /// The small-size grain field: 8-bit gray with a margin on every side.
    struct GrainField {
        let data: Data
        let width: Int, height: Int
        let marginX: Int, marginY: Int
        /// The field in canonical-print pixels (y up); its central `width − 2·marginX` ×
        /// `height − 2·marginY` pixels cover the print.
        var image: CIImage {
            CIImage(bitmapData: data, bytesPerRow: width, size: CGSize(width: width, height: height), format: .L8, colorSpace: nil)
                .transformed(by: CGAffineTransform(translationX: CGFloat(-marginX), y: CGFloat(-marginY)))
        }
    }

    /// The placed layers per (render size, vignette, damage, print), least recently used evicted
    /// beyond `capacity` entries or `byteBudget` bytes of bitmaps (the newest entry always stays).
    /// The bitmaps behind them are shared: the marks per (layer size, layout), so photos with the
    /// same layout share one; the worn corners per layer size; the paper field per vignette; the
    /// small grain field per render size. A bitmap no live entry uses is dropped with the entry.
    /// Builds run outside the lock; if two threads build the same bitmap, the second result is
    /// dropped (both are byte-identical).
    final class Cache: @unchecked Sendable {
        static let shared = Cache()
        static let capacity = 6
        /// Three photos' marks at 1080×1920 fit (4.1 MB each); a fourth layout at that size
        /// evicts the least recently used entry instead of growing past it.
        static let byteBudget = 16_000_000

        struct Key: Hashable { let w: Int, h: Int, vignette: Int, damage: Bool, print: PrintContext }
        /// A canonical layer size (at most 1080×1920), or a render size for the grain.
        struct SizeKey: Hashable { let w: Int, h: Int }
        struct MarksKey: Hashable { let size: SizeKey, layout: Layout }
        struct Entry { let layers: Layers; let corners: SizeKey?; let marks: MarksKey?; let vignette: Int; let grain: SizeKey? }

        private let lock = NSLock()
        private var entries: [Key: Entry] = [:]
        private var order: [Key] = []
        private var corners: [SizeKey: [Patch]] = [:]
        private var marks: [MarksKey: MarksBitmaps] = [:]
        private var papers: [Int: CGImage] = [:]
        private var grains: [SizeKey: GrainField] = [:]

        func layers(for size: CGSize, vignette v: Double, damage: Bool, print: PrintContext = .none) -> Layers {
            let vk = Int((v * 1000).rounded())
            // Without damage there are no marks, so the photo doesn't matter.
            let key = Key(w: Int(size.width), h: Int(size.height), vignette: vk, damage: damage, print: damage ? print : .none)
            lock.lock()
            if let hit = entries[key] {
                order.removeAll { $0 == key }; order.append(key)
                lock.unlock()
                return hit.layers
            }
            lock.unlock()

            // Build (or find) the bitmaps outside the lock.
            let frame = CGRect(origin: .zero, size: size)
            let canon = OldPhotoLook.canonicalSize(for: size)
            let layerScale = min(1, Double(OldPhotoLook.maxLayerHeight) / Double(canon.height))
            let layer = SizeKey(w: max(1, Int((Double(canon.width) * layerScale).rounded())),
                                h: max(1, Int((Double(canon.height) * layerScale).rounded())))
            let toFrame = OldPhotoLook.placement(imageSize: CGSize(width: layer.w, height: layer.h), into: frame)

            let paper = cached(vk, in: \.papers) { OldPhotoLook.paperLayer(vignette: Double(vk) / 1000) }
            let fade = OldPhotoLook.fade
            var fixedAge = OldPhotoLook.place(CIImage(cgImage: fade), imageSize: CGSize(width: fade.width, height: fade.height), into: frame)
            var marksImage = CIImage.empty()
            var cornersKey: SizeKey?, marksKey: MarksKey?
            if damage {
                cornersKey = layer
                let patches = cached(layer, in: \.corners) { OldPhotoLook.cornerPatches(width: layer.w, height: layer.h) }
                let worn = patches.dropFirst().reduce(patches[0].ciImage) { $1.ciImage.composited(over: $0) }
                fixedAge = worn.transformed(by: toFrame).cropped(to: frame).composited(over: fixedAge)

                let layout = OldPhotoLook.layout(for: print)
                let mk = MarksKey(size: layer, layout: layout)
                marksKey = mk
                let bitmaps = cached(mk, in: \.marks) { OldPhotoLook.marksBitmaps(width: layer.w, height: layer.h, layout: layout) }
                marksImage = toFrame.isIdentity ? bitmaps.image : bitmaps.image.transformed(by: toFrame)
            }

            var grainKey: SizeKey?
            let grain: CIImage
            if Double(canon.height) < OldPhotoLook.referenceHeight {
                let gk = SizeKey(w: Int(size.width), h: Int(size.height))
                grainKey = gk
                let field = cached(gk, in: \.grains) { OldPhotoLook.smallGrainField(canonical: canon) }
                let central = CGSize(width: field.width - 2 * field.marginX, height: field.height - 2 * field.marginY)
                grain = field.image.transformed(by: OldPhotoLook.placement(imageSize: central, into: frame)).clampedToExtent()
            } else {
                grain = OldPhotoLook.tiledGrain(cell: OldPhotoLook.grainCell * Double(canon.height) / OldPhotoLook.referenceHeight,
                                                canonical: canon, into: frame)
            }
            let layers = Layers(
                grain: grain,
                paper: OldPhotoLook.place(CIImage(cgImage: paper), imageSize: CGSize(width: paper.width, height: paper.height), into: frame),
                fixedAge: fixedAge,
                marks: marksImage)

            lock.lock(); defer { lock.unlock() }
            if let raced = entries[key] { return raced.layers }
            entries[key] = Entry(layers: layers, corners: cornersKey, marks: marksKey, vignette: vk, grain: grainKey)
            order.append(key)
            while order.count > Self.capacity {
                let old = order.removeFirst()
                entries[old] = nil
            }
            dropUnused()
            while order.count > 1, bytes() > Self.byteBudget {
                let old = order.removeFirst()
                entries[old] = nil
                dropUnused()
            }
            return layers
        }

        /// Evicts the entries of one render size.
        func remove(renderSize size: CGSize) {
            lock.lock(); defer { lock.unlock() }
            let w = Int(size.width), h = Int(size.height)
            for key in entries.keys where key.w == w && key.h == h { entries[key] = nil }
            order.removeAll { $0.w == w && $0.h == h }
            dropUnused()
        }

        /// Drops the bitmaps no live entry uses. Call with the lock held.
        private func dropUnused() {
            let live = Array(entries.values)
            corners = corners.filter { k, _ in live.contains { $0.corners == k } }
            marks = marks.filter { k, _ in live.contains { $0.marks == k } }
            papers = papers.filter { k, _ in live.contains { $0.vignette == k } }
            grains = grains.filter { k, _ in live.contains { $0.grain == k } }
        }

        private func cached<K: Hashable, V>(_ key: K, in path: ReferenceWritableKeyPath<Cache, [K: V]>,
                                            build: () -> V) -> V {
            lock.lock()
            if let hit = self[keyPath: path][key] { lock.unlock(); return hit }
            lock.unlock()
            let made = build()
            lock.lock(); defer { lock.unlock() }
            if let raced = self[keyPath: path][key] { return raced }
            self[keyPath: path][key] = made
            return made
        }

        /// Live entries (for tests).
        var count: Int { lock.lock(); defer { lock.unlock() }; return entries.count }

        /// Bytes of every cached bitmap (for tests). The static 270×480 fade isn't counted.
        var bitmapBytes: Int {
            lock.lock(); defer { lock.unlock() }
            return bytes()
        }

        /// Call with the lock held.
        private func bytes() -> Int {
            corners.values.joined().reduce(0) { $0 + $1.bytes }
                + marks.values.reduce(0) { $0 + $1.bytes }
                + papers.values.reduce(0) { $0 + $1.bytesPerRow * $1.height }
                + grains.values.reduce(0) { $0 + $1.data.count }
        }

        func removeAll() {
            lock.lock(); defer { lock.unlock() }
            entries.removeAll(); order.removeAll(); corners.removeAll(); marks.removeAll(); papers.removeAll(); grains.removeAll()
        }
    }

    // MARK: Grain field

    /// `LookGrain` tiled at `cell` px per texel over the canonical print, aspect-filled into
    /// `frame`. Infinite, so the picture can carry it anywhere.
    static func tiledGrain(cell: Double, canonical: CGSize, into frame: CGRect) -> CIImage {
        let tile = CIFilter.affineTile()
        tile.inputImage = LookGrain.image
        tile.transform = CGAffineTransform(scaleX: cell, y: cell)
        let fit = placement(imageSize: canonical, into: frame)
        return fit.isIdentity ? tile.outputImage! : tile.outputImage!.transformed(by: fit)
    }

    /// Below the reference height: the reference (Hc = 1920) field, Lanczos-downscaled to the
    /// canonical print and rendered once, so a 432×768 preview shows the export's grain as it
    /// looks at that size, not a coarser, louder one (a texel under a pixel isn't averaged). It
    /// reaches `grainMargin` past every edge of the print, so the picture can move it; 8-bit gray
    /// (R = G = B), read unconverted.
    static func smallGrainField(canonical: CGSize) -> GrainField {
        let refH = referenceHeight
        let refW = (canonical.width * refH / canonical.height).rounded()
        let w = max(1, Int(canonical.width.rounded())), h = max(1, Int(canonical.height.rounded()))
        let mx = Int((Double(w) * grainMargin).rounded(.up)), my = Int((Double(h) * grainMargin).rounded(.up))
        let fw = w + 2 * mx, fh = h + 2 * my
        // The reference field over the print plus its margins, in reference pixels.
        let sx = Double(w) / refW, sy = Double(h) / refH
        let tile = CIFilter.affineTile()
        tile.inputImage = LookGrain.image
        tile.transform = CGAffineTransform(scaleX: grainCell, y: grainCell)
        let ref = tile.outputImage!.cropped(to: CGRect(x: -Double(mx) / sx, y: -Double(my) / sy,
                                                       width: Double(fw) / sx, height: Double(fh) / sy))
        let scaled = ref.applyingFilter("CILanczosScaleTransform", parameters: [
            kCIInputScaleKey: sy, kCIInputAspectRatioKey: sx / sy])
        var bytes = [UInt8](repeating: 128, count: fw * fh)
        FinishContext.shared.render(scaled, toBitmap: &bytes, rowBytes: fw,
                                    bounds: CGRect(x: -mx, y: -my, width: fw, height: fh), format: .L8, colorSpace: nil)
        return GrainField(data: Data(bytes), width: fw, height: fh, marginX: mx, marginY: my)
    }

    // MARK: Fixed layers (CPU, once)

    /// Hash-based value noise, smooth, 0…1.
    static func hash(_ x: Int, _ y: Int, _ seed: UInt64) -> Double {
        var h = UInt64(bitPattern: Int64(x)) &* 0x9E37_79B9_7F4A_7C15
        h ^= UInt64(bitPattern: Int64(y)) &* 0xC2B2_AE3D_27D4_EB4F
        h ^= seed &* 0x1656_67B1_9E37_79F9
        h ^= h >> 33; h &*= 0xFF51_AFD7_ED55_8CCD; h ^= h >> 33; h &*= 0xC4CE_B9FE_1A85_EC53; h ^= h >> 33
        return Double(h >> 11) / Double(UInt64(1) << 53)
    }

    static func valueNoise(_ x: Double, _ y: Double, _ seed: UInt64) -> Double {
        let xi = Int(floor(x)), yi = Int(floor(y))
        let fx = x - floor(x), fy = y - floor(y)
        let sx = fx * fx * (3 - 2 * fx), sy = fy * fy * (3 - 2 * fy)
        let a = hash(xi, yi, seed), b = hash(xi + 1, yi, seed), c = hash(xi, yi + 1, seed), d = hash(xi + 1, yi + 1, seed)
        return (a + (b - a) * sx) + ((c + (d - c) * sx) - (a + (b - a) * sx)) * sy
    }

    static func fbm(_ x: Double, _ y: Double, _ seed: UInt64, octaves: Int = 4) -> Double {
        var sum = 0.0, amp = 0.5, freq = 1.0, norm = 0.0
        for o in 0..<octaves {
            sum += amp * valueNoise(x * freq, y * freq, seed &+ UInt64(o) &* 101)
            norm += amp; amp *= 0.5; freq *= 2.03
        }
        return sum / norm
    }

    static func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Elliptical distance from the center: 0 at the center, 0.707 mid-edge, 1 in the corners.
    static func edgeDistance(_ nx: Double, _ ny: Double) -> Double { hypot(nx - 0.5, ny - 0.5) / 0.7071 }

    /// The multiply layer, 270×480 for every size, fixed to the frame: lens falloff, mottling
    /// and yellowing toward the edges. (The tide-line stain moved to the marks.)
    static func paperLayer(vignette v: Double) -> CGImage {
        let w = coarse.w, h = coarse.h
        var bytes = [UInt8](repeating: 255, count: w * h * 4)
        let aspect = Double(w) / Double(h)
        for py in 0..<h {
            for px in 0..<w {
                let nx = (Double(px) + 0.5) / Double(w), ny = (Double(py) + 0.5) / Double(h)
                let u = nx * aspect, y = ny
                let d = edgeDistance(nx, ny)
                let n1 = fbm(u * 2.6, y * 2.6, 11), n2 = fbm(u * 7, y * 7, 23, octaves: 3)
                let fall = falloff * v * pow(smoothstep(0.40, 1.02, d), 1.1) * (0.6 + 0.8 * n1)
                var r = 1 - fall, g = 1 - fall, b = 1 - fall
                let mott = 1 + 0.05 * (n2 - 0.5)
                r *= mott; g *= mott; b *= mott
                let e = smoothstep(0.50, 1.0, d) * (0.4 + 1.2 * n1)
                g *= 1 - 0.022 * e; b *= 1 - 0.075 * e
                let p = (py * w + px) * 4
                bytes[p] = UInt8(min(max(r, 0), 1) * 255 + 0.5)
                bytes[p + 1] = UInt8(min(max(g, 0), 1) * 255 + 0.5)
                bytes[p + 2] = UInt8(min(max(b, 0), 1) * 255 + 0.5)
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: FinishContext.sRGB, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }

    /// The coarse fading field: paper-colored, premultiplied, alpha 0.02 in the middle rising
    /// unevenly to at most 0.32 toward the edges. It lifts and yellows the blacks there.
    static func fadeLayer() -> CGImage {
        let w = coarse.w, h = coarse.h
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let aspect = Double(w) / Double(h)
        let color = (r: 0.84, g: 0.80, b: 0.72)
        for py in 0..<h {
            for px in 0..<w {
                let nx = (Double(px) + 0.5) / Double(w), ny = (Double(py) + 0.5) / Double(h)
                let u = nx * aspect, y = ny
                let d = edgeDistance(nx, ny)
                let n3 = fbm(u * 3.1 + 7, y * 3.1 + 3, 53), n4 = fbm(u * 9, y * 9, 61, octaves: 3)
                var a = 0.020 + 0.17 * pow(smoothstep(0.46, 1.04, d), 1.3) * (0.45 + 1.1 * n3) + 0.03 * max(n4 - 0.55, 0)
                a = min(max(a, 0), 0.32)
                let p = (py * w + px) * 4
                bytes[p] = UInt8(color.r * a * 255 + 0.5)
                bytes[p + 1] = UInt8(color.g * a * 255 + 0.5)
                bytes[p + 2] = UInt8(color.b * a * 255 + 0.5)
                bytes[p + 3] = UInt8(a * 255 + 0.5)
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: FinishContext.sRGB, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }
    static let fade = fadeLayer()

    /// The worn corners (mark 7): 70 abraded specks of paper per corner, densest at the very
    /// corner, as four small patches in layer pixels for a `width`×`height` layer.
    static func cornerPatches(width w: Int, height h: Int) -> [Patch] {
        let H = Double(h)
        let side = Int((0.0385 * H).rounded(.up)) + 2
        let ps = paperShow
        // Top-left, top-right, bottom-left, bottom-right, as the prototype drew them.
        let corners = [(left: true, top: true), (left: false, top: true), (left: true, top: false), (left: false, top: false)]
        return zip(corners, randomMarks.corners).map { corner, specks in
            let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: FinishContext.sRGB,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            // y down, units of H, from the patch's corner that is the print's corner.
            ctx.translateBy(x: corner.left ? 0 : CGFloat(side), y: corner.top ? CGFloat(side) : 0)
            ctx.scaleBy(x: corner.left ? CGFloat(H) : -CGFloat(H), y: corner.top ? -CGFloat(H) : CGFloat(H))
            for speck in specks {
                let c = speck.center, r = speck.radius, a = speck.alpha
                ctx.setFillColor(rgba(ps.r, ps.g, ps.b, a * 0.35))
                ctx.fillEllipse(in: CGRect(x: c.x - 1.7 * r, y: c.y - 1.7 * r, width: 3.4 * r, height: 3.4 * r))
                ctx.setFillColor(rgba(ps.r, ps.g, ps.b, a))
                ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            }
            let origin = CGPoint(x: corner.left ? 0 : w - side, y: corner.top ? h - side : 0)
            return Patch(image: ctx.makeImage()!, origin: origin, scale: 1)
        }
    }

    // MARK: Marks: geometry
    //
    // Units of the print's height H, y down; the print spans x 0…printAspect, y 0…1. Every size
    // draws the same geometry, and the face and keep-out decisions are pure math on it.

    struct Scuff: Sendable { var p: CGPoint, q: CGPoint, c: CGPoint; var alpha: Double, width: Double }
    struct Dot: Sendable { var center: CGPoint; var radius: Double; var alpha: Double }
    struct Branch: Sendable { var start: Int; var points: [CGPoint]; var salt: Int }
    struct Flake: Sendable { var index: Int; var center: CGPoint; var radius: Double }

    /// Every mark of one layout, before faces.
    struct MarkSet: Sendable {
        var crack: [CGPoint]
        var crackSalt: Int
        /// The side of the crack's dark lip and the dog-ear's shadow: −1 when mirrored.
        var side: Double
        var branches: [Branch]
        var flakes: [Flake]
        var dogEar: [CGPoint]        // the folded triangle
        var crease: [CGPoint]
        var scuffs: [Scuff]
        var pinholes: [Dot]
        var dust: [Dot]
        var hair: [CGPoint]          // start, control 1, control 2, end
        var foxing: [[Dot]]          // two clusters
        var stainCenter: CGPoint
        /// The stain samples the prototype's field mirrored.
        var mirrored: Bool
    }

    static let crackWidth = 0.00073, crackAlpha = 0.92
    static let branchWidth = 0.00045, branchAlpha = 0.65
    static let hairWidth = 0.00042, hairAlpha = 0.38
    static let taperSegments = 8
    static let stainRadius = 0.11, stainExtent = 0.20
    /// Neutral marks are drawn as gray L on a ramp from this dark (the crack's lip, the crease
    /// shadow) to the paper showing through the emulsion (cream).
    static let markDark = (r: 0.05, g: 0.05, b: 0.05)
    /// Paper showing through the emulsion: a little brighter and cleaner than the print's white.
    static let paperShow = (r: 0.935, g: 0.925, b: 0.890)
    /// The tide-line stain: a dark yellow-brown deposit, at the alpha that darkens the print's
    /// paper white by the prototype's multiply (in luminance); it lifts black by ≤ 4/255.
    static let stainColor = (r: 0.40, g: 0.27, b: 0.08)

    /// The free plan's watermark band (x 0.526–0.80 W, y 0.706–0.75 H): no mark touches it, and
    /// the hair stays below it.
    static let watermarkBand = CGRect(x: 0.526 * printAspect, y: 0.706, width: (0.80 - 0.526) * printAspect, height: 0.75 - 0.706)

    /// The random marks, from one generator in the prototype's order, so every layout and size
    /// gets the same scuffs, pinholes, dust and worn corners (corner specks are offsets inward
    /// from their corner).
    static let randomMarks: (scuffs: [Scuff], pinholes: [Dot], dust: [Dot], corners: [[Dot]]) = {
        var rand = Rand(state: 0x0DD_F00D_1938)
        let U = printAspect
        var scuffs: [Scuff] = [], pinholes: [Dot] = [], dust: [Dot] = [], corners: [[Dot]] = []
        // Scuffs: fine light arcs, mostly in the outer half of the frame.
        for _ in 0..<11 {
            var p = CGPoint(x: rand.range(0, U), y: rand.range(0, 1))
            if abs(p.x / U - 0.5) < 0.22 && abs(p.y - 0.42) < 0.2 { p.y = p.y < 0.42 ? p.y - 0.2 : p.y + 0.22 }
            let len = rand.range(0.02, 0.07), ang = rand.range(-0.6, 0.6) + (rand.next() < 0.5 ? 0 : 1.57)
            let bend = rand.range(-0.25, 0.25) * len
            let q = CGPoint(x: p.x + cos(ang) * len, y: p.y + sin(ang) * len)
            let c = CGPoint(x: (p.x + q.x) / 2 - sin(ang) * bend, y: (p.y + q.y) / 2 + cos(ang) * bend)
            let alpha = rand.range(0.10, 0.22)
            scuffs.append(Scuff(p: p, q: q, c: c, alpha: alpha, width: rand.range(0.0004, 0.0007)))
        }
        // 12 emulsion pinholes (light) and 6 dust specks (dark): small, soft.
        for _ in 0..<12 {
            let r = 0.0004 + 0.0008 * pow(rand.next(), 2)
            let c = CGPoint(x: rand.range(0, U), y: rand.range(0, 1))
            pinholes.append(Dot(center: c, radius: r, alpha: rand.range(0.35, 0.65)))
        }
        for _ in 0..<6 {
            let r = 0.0003 + 0.0007 * pow(rand.next(), 2)
            let c = CGPoint(x: rand.range(0, U), y: rand.range(0, 1))
            dust.append(Dot(center: c, radius: r, alpha: rand.range(0.30, 0.55)))
        }
        // Worn corners: abraded specks within 0.035 H of each corner.
        for _ in 0..<4 {
            var specks: [Dot] = []
            for _ in 0..<70 {
                let ang = rand.range(0, 1.5708), dist = 0.035 * pow(rand.next(), 2.2)
                let r = rand.range(0.0005, 0.0018)
                let a = rand.range(0.18, 0.5) * (1 - dist / 0.035)
                specks.append(Dot(center: CGPoint(x: cos(ang) * dist, y: sin(ang) * dist), radius: r, alpha: a))
            }
            corners.append(specks)
        }
        return (scuffs, pinholes, dust, corners)
    }()

    /// The four layouts: v0 as designed; v1 = v0 mirrored; v2 = the same marks with a crack from
    /// a second fixed seed; v3 = v2 mirrored. Each passes the keep-out rules (§A.3): where
    /// mirroring breaks one, the offending mark moves.
    static let markSets: [MarkSet] = (0..<4).map { makeMarkSet(variant: $0) }

    static func makeMarkSet(variant v: Int) -> MarkSet {
        let U = printAspect
        // The crack: v0 from the left edge at mid-height down to the bottom edge at 0.55 W, clear
        // of the face zone and left of the watermark; v2 from the second seed, along the same
        // rules (left edge at 0.45–0.62 H to the bottom edge at 0.25–0.6 W).
        let a: CGPoint, b: CGPoint, bend: Double, salt: Int, noise: Int
        if v < 2 {
            a = CGPoint(x: -0.01, y: 0.505); b = CGPoint(x: 0.31, y: 1.01); bend = -0.0197; salt = 100; noise = 600
        } else {
            a = CGPoint(x: -0.01, y: 0.45 + 0.17 * Noise.unit(1, 910))
            b = CGPoint(x: (0.25 + 0.35 * Noise.unit(2, 910)) * U, y: 1.01)
            bend = (Noise.unit(3, 910) - 0.5) * 0.04; salt = 1100; noise = 1600
        }
        // About one segment per 0.0054 H, as the prototype's 110 over its crack.
        let count = v < 2 ? 110 : max(40, Int((hypot(b.x - a.x, b.y - a.y) / 0.005437).rounded()))
        let crack = crackPath(from: a, to: b, count: count, bend: bend, jitter: 0.00253, salt: salt)
        var branches: [Branch] = []
        for j in 0..<3 {   // hairline branches
            func u(_ s: Int) -> Double { Noise.unit(noise + j, s) }
            let index = 20 + Int(u(1) * Double(count - 40))
            let start = crack[index]
            let angle = atan2(b.y - a.y, b.x - a.x) + (u(2) < 0.5 ? -1 : 1) * (0.5 + 0.6 * u(3))
            let length = 0.02 + 0.035 * u(4)
            let end = CGPoint(x: start.x + cos(angle) * length, y: start.y + sin(angle) * length)
            let points = crackPath(from: start, to: end, count: 18, bend: 0.00225 * (u(5) - 0.5), jitter: 0.0017, salt: salt + 20 + 10 * j)
            branches.append(Branch(start: index, points: points, salt: salt + 30 + 10 * j))
        }
        var flakes: [Flake] = []
        for j in 0..<10 {  // flakes of emulsion gone along the crack
            func u(_ s: Int) -> Double { Noise.unit(noise + 100 + j, s) }
            let index = 5 + Int(u(1) * Double(count - 10))
            let p = crack[index]
            flakes.append(Flake(index: index, center: CGPoint(x: p.x + (u(2) - 0.5) * 0.0034, y: p.y + (u(3) - 0.5) * 0.0034),
                                radius: 0.0004 + 0.0006 * u(4)))
        }
        // Foxing (sepia's spots): two clusters of soft rust spots, 9 + 8, scatter σ ≈ 0.03 H.
        var foxing: [[Dot]] = []
        for (ci, cluster) in [(CGPoint(x: 0.07, y: 0.30), 9), (CGPoint(x: 0.47, y: 0.86), 8)].enumerated() {
            foxing.append((0..<cluster.1).map { j in
                let s = ci * 100 + j
                func n(_ salt: Int) -> Double { Noise.unit(s, salt) }
                let gx = (n(500) + n(501) + n(502) - 1.5) * 0.06
                let gy = (n(503) + n(504) + n(505) - 1.5) * 0.06
                return Dot(center: CGPoint(x: cluster.0.x + gx, y: cluster.0.y + gy),
                           radius: 0.0011 + 0.0042 * pow(n(506), 2), alpha: 0.22 + 0.28 * n(507))
            })
        }
        let random = randomMarks
        var set = MarkSet(
            crack: crack, crackSalt: salt + 10, side: 1, branches: branches, flakes: flakes,
            dogEar: [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 0.088), CGPoint(x: 0.072, y: 0)],
            crease: crackPath(from: CGPoint(x: -0.004, y: 0.0925), to: CGPoint(x: 0.0755, y: -0.004),
                              count: 40, bend: 0.0012, jitter: 0.0005, salt: 200),
            scuffs: random.scuffs, pinholes: random.pinholes, dust: random.dust,
            hair: [CGPoint(x: 0.40, y: 0.905), CGPoint(x: 0.425, y: 0.88), CGPoint(x: 0.44, y: 0.955), CGPoint(x: 0.47, y: 0.94)],
            foxing: foxing, stainCenter: CGPoint(x: 0.88 * U, y: 0.12), mirrored: false)
        if v % 2 == 1 {
            // Mirrored about x = W/2. The hair stays where it was: mirrored, it would leave its
            // place below the watermark band.
            func m(_ p: CGPoint) -> CGPoint { CGPoint(x: U - p.x, y: p.y) }
            set.crack = set.crack.map(m)
            set.branches = set.branches.map { Branch(start: $0.start, points: $0.points.map(m), salt: $0.salt) }
            set.flakes = set.flakes.map { Flake(index: $0.index, center: m($0.center), radius: $0.radius) }
            set.dogEar = set.dogEar.map(m); set.crease = set.crease.map(m)
            set.scuffs = set.scuffs.map { Scuff(p: m($0.p), q: m($0.q), c: m($0.c), alpha: $0.alpha, width: $0.width) }
            set.pinholes = set.pinholes.map { Dot(center: m($0.center), radius: $0.radius, alpha: $0.alpha) }
            set.dust = set.dust.map { Dot(center: m($0.center), radius: $0.radius, alpha: $0.alpha) }
            set.foxing = set.foxing.map { $0.map { Dot(center: m($0.center), radius: $0.radius, alpha: $0.alpha) } }
            set.stainCenter = m(set.stainCenter)
            set.side = -1
            set.mirrored = true
        }
        clearWatermarkBand(&set)
        clearHair(&set)
        return set
    }

    /// Slides the hair sideways, still below the watermark band, when it would touch the crack or
    /// a branch (v3's mirrored crack runs through its place): nearest clear position first.
    static func clearHair(_ set: inout MarkSet) {
        let cracks = set.crack + set.branches.flatMap(\.points)
        let samples = hairPoints(set.hair)
        func clear(_ dx: Double) -> Bool {
            !samples.contains { h in cracks.contains { hypot($0.x - h.x - dx, $0.y - h.y) < 0.012 } }
        }
        guard !clear(0) else { return }
        for k in 1...30 {
            for dx in [0.005 * Double(k), -0.005 * Double(k)] {
                var moved = set
                moved.hair = set.hair.map { CGPoint(x: $0.x + dx, y: $0.y) }
                let xs = hairPoints(moved.hair).map(\.x)
                if clear(dx), xs.min()! > 0.01, xs.max()! < printAspect - 0.01, hairViolations(moved.hair).isEmpty {
                    set = moved
                    return
                }
            }
        }
    }

    /// Moves whatever touches the watermark band: the crack (with its branches and flakes)
    /// slides sideways toward the edge it starts from; any other mark steps up or down out of it.
    static func clearWatermarkBand(_ set: inout MarkSet) {
        let band = watermarkBand
        func crackTouches(_ dx: Double) -> Bool {
            set.crack.contains { touches(band, CGPoint(x: $0.x + dx, y: $0.y), 1.7 * crackWidth) }
                || set.branches.contains { $0.points.contains { touches(band, CGPoint(x: $0.x + dx, y: $0.y), 1.7 * branchWidth) } }
                || set.flakes.contains { touches(band, CGPoint(x: $0.center.x + dx, y: $0.center.y), $0.radius) }
        }
        let toward = (set.crack.first?.x ?? 0) > printAspect / 2 ? 1.0 : -1.0
        var dx = 0.0
        while crackTouches(dx), abs(dx) < 0.25 { dx += 0.005 * toward }
        if dx != 0 {
            func s(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + dx, y: p.y) }
            set.crack = set.crack.map(s)
            set.branches = set.branches.map { Branch(start: $0.start, points: $0.points.map(s), salt: $0.salt) }
            set.flakes = set.flakes.map { Flake(index: $0.index, center: s($0.center), radius: $0.radius) }
        }
        // The vertical step that takes a disc out of the band (0 when it is clear).
        func step(_ c: CGPoint, _ r: Double) -> Double {
            guard touches(band, c, r) else { return 0 }
            return c.y < band.midY ? band.minY - keepOutMargin - r - c.y - 0.001 : band.maxY + keepOutMargin + r - c.y + 0.001
        }
        set.scuffs = set.scuffs.map { scuff in
            let disc = scuffDisc(scuff), dy = step(disc.center, disc.radius)
            func s(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: p.y + dy) }
            return Scuff(p: s(scuff.p), q: s(scuff.q), c: s(scuff.c), alpha: scuff.alpha, width: scuff.width)
        }
        func moved(_ d: Dot, _ r: Double) -> Dot {
            Dot(center: CGPoint(x: d.center.x, y: d.center.y + step(d.center, r)), radius: d.radius, alpha: d.alpha)
        }
        set.pinholes = set.pinholes.map { moved($0, 1.7 * $0.radius) }
        set.dust = set.dust.map { moved($0, 1.7 * $0.radius) }
        set.foxing = set.foxing.map { $0.map { moved($0, $0.radius) } }
    }

    static let keepOutMargin = 0.002

    /// True when a disc (center, radius) comes within `keepOutMargin` of `rect`.
    static func touches(_ rect: CGRect, _ c: CGPoint, _ r: Double) -> Bool {
        let dx = max(rect.minX - c.x, 0, c.x - rect.maxX), dy = max(rect.minY - c.y, 0, c.y - rect.maxY)
        return hypot(dx, dy) < r + keepOutMargin
    }

    /// A disc around a scuff's arc and its stroke.
    static func scuffDisc(_ s: Scuff) -> (center: CGPoint, radius: Double) {
        let m = CGPoint(x: (s.p.x + s.q.x) / 2, y: (s.p.y + s.q.y) / 2)
        return (m, max(hypot(s.p.x - m.x, s.p.y - m.y), hypot(s.c.x - m.x, s.c.y - m.y)) + s.width)
    }

    /// Sample points along the hair's curve.
    static func hairPoints(_ h: [CGPoint]) -> [CGPoint] {
        (0...16).map { k in
            let t = Double(k) / 16, u = 1 - t
            let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
            return CGPoint(x: a * h[0].x + b * h[1].x + c * h[2].x + d * h[3].x, y: a * h[0].y + b * h[1].y + c * h[2].y + d * h[3].y)
        }
    }

    /// The keep-out rules a layout breaks, before faces (none for the four `markSets`): a mark
    /// touching the watermark band, or the hair not below it.
    static func keepOutViolations(_ set: MarkSet) -> [String] {
        let band = watermarkBand
        var found: [String] = []
        if set.crack.contains(where: { touches(band, $0, 1.7 * crackWidth) }) { found.append("crack") }
        for (j, b) in set.branches.enumerated() where b.points.contains(where: { touches(band, $0, 1.7 * branchWidth) }) {
            found.append("branch \(j)")
        }
        for (j, f) in set.flakes.enumerated() where touches(band, f.center, f.radius) { found.append("flake \(j)") }
        if set.dogEar.contains(where: { touches(band, $0, 0.004) }) || set.crease.contains(where: { touches(band, $0, 0.004) }) {
            found.append("dog-ear")
        }
        for (j, s) in set.scuffs.enumerated() where touches(band, scuffDisc(s).center, scuffDisc(s).radius) { found.append("scuff \(j)") }
        for (j, d) in set.pinholes.enumerated() where touches(band, d.center, 1.7 * d.radius) { found.append("pinhole \(j)") }
        for (j, d) in set.dust.enumerated() where touches(band, d.center, 1.7 * d.radius) { found.append("dust \(j)") }
        for (j, d) in set.foxing.joined().enumerated() where touches(band, d.center, d.radius) { found.append("foxing \(j)") }
        if touches(band, set.stainCenter, stainExtent) { found.append("stain") }
        return found + hairViolations(set.hair)
    }

    /// The hair touches the band, or isn't below it (its middle within the band's width, give or
    /// take 0.05 H, as v0's hair at the bottom right).
    static func hairViolations(_ hair: [CGPoint]) -> [String] {
        let band = watermarkBand, samples = hairPoints(hair)
        var found: [String] = []
        if samples.contains(where: { touches(band, $0, hairWidth) }) { found.append("hair touches the band") }
        let x = samples.map(\.x).reduce(0, +) / Double(samples.count)
        if samples.map(\.y).min()! < band.maxY || x < band.minX || x > band.maxX + 0.05 { found.append("hair not below the band") }
        return found
    }

    // MARK: Marks: faces and the layout

    /// An avoid region: an ellipse in units of H, y down.
    struct Ellipse: Hashable, Sendable {
        var cx: Double, cy: Double, a: Double, b: Double

        /// Inside the ellipse grown by `margin` on both semi-axes.
        func contains(_ p: CGPoint, margin: Double = 0) -> Bool {
            let x = (p.x - cx) / (a + margin), y = (p.y - cy) / (b + margin)
            return x * x + y * y <= 1
        }
    }

    /// Room kept between a face's avoid region and any mark: the widest stroke's half-width
    /// (the crack's halo, 0.0012 H) plus antialiasing down to a 432×768 render.
    static let faceClearance = 0.004

    /// Each face's avoid region (P.4): an ellipse on the face box's center shifted up by 0.12·h,
    /// semi-axes 0.75·w and 0.95·h, plus 0.01 H, covering hair, ears and chin.
    static func avoidRegions(for faces: [CGRect]) -> [Ellipse] {
        faces.map { f in
            let w = Double(f.width) * printAspect, h = Double(f.height)
            return Ellipse(cx: Double(f.midX) * printAspect, cy: Double(f.midY) - 0.12 * h, a: 0.75 * w + 0.01, b: 0.95 * h + 0.01)
        }
    }

    /// What one photo's print draws: the variant, how much of its crack, and which other marks
    /// survive the faces. Also the cache key of the marks bitmap, so photos whose faces change
    /// nothing share one.
    struct Layout: Hashable, Sendable {
        var variant: Int
        /// Points of the crack kept (all of them when no face cuts it).
        var crackPoints: Int
        /// The crack ends in a tip inside the print, tapered over its last segments.
        var tapered: Bool
        /// Bit j: mark j of that kind is drawn.
        var branches: UInt64, flakes: UInt64, scuffs: UInt64, pinholes: UInt64, dust: UInt64, foxing: UInt64
        var hair: Bool, dogEar: Bool, stain: Bool
        /// The avoid regions that cut into the stain (it fades out before them).
        var stainCuts: [Ellipse]
    }

    /// A variant measured against the faces: its layout and the crack length it keeps.
    struct Evaluation {
        var layout: Layout
        var keptLength: Double
        var fullLength: Double
        var fraction: Double { fullLength > 0 ? keptLength / fullLength : 0 }
    }

    /// The length of the polyline's segments that lie in the print (by their midpoints).
    static func lengthInPrint(_ points: ArraySlice<CGPoint>) -> Double {
        zip(points, points.dropFirst()).reduce(0) { sum, seg in
            let mid = CGPoint(x: (seg.0.x + seg.1.x) / 2, y: (seg.0.y + seg.1.y) / 2)
            let inPrint = mid.x >= 0 && mid.x <= printAspect && mid.y >= 0 && mid.y <= 1
            return sum + (inPrint ? hypot(seg.1.x - seg.0.x, seg.1.y - seg.0.y) : 0)
        }
    }

    /// Variant `v` against `regions` (P.4):
    /// - the crack is walked from its edge start and stops before the first point that enters a
    ///   region (with `faceClearance` for its halo); a cut crack tapers to a tip over its last
    ///   8 segments, and branches from the taper or beyond, and flakes beyond the tip, go;
    /// - every other mark that comes within `faceClearance` of a region is dropped (stricter than
    ///   "its center inside", so no mark pixel ever lands in a region);
    /// - the stain is dropped when its center is inside a region, and otherwise fades out
    ///   before any region that reaches it.
    static func evaluate(variant v: Int, regions: [Ellipse]) -> Evaluation {
        let set = markSets[v], m = faceClearance
        func clear(_ p: CGPoint, _ r: Double) -> Bool { !regions.contains { $0.contains(p, margin: m + r) } }
        func mask(_ flags: [Bool]) -> UInt64 { flags.enumerated().reduce(0) { $1.element ? $0 | (1 << UInt64($1.offset)) : $0 } }

        let count = set.crack.count
        var kept = set.crack.firstIndex { !clear($0, 1.7 * crackWidth) } ?? count
        if kept < 2 { kept = 0 }
        let tapered = kept < count
        let tip = kept - 1, taperStart = max(0, tip - taperSegments)
        let branches = set.branches.map { b in
            (!tapered || b.start <= taperStart) && b.start < kept && b.points.allSatisfy { clear($0, 1.7 * branchWidth) }
        }
        let flakes = set.flakes.map { $0.index <= tip && clear($0.center, $0.radius) }
        let scuffs = set.scuffs.map { s -> Bool in let d = scuffDisc(s); return clear(d.center, d.radius) }
        let pinholes = set.pinholes.map { clear($0.center, 1.7 * $0.radius) }
        let dust = set.dust.map { clear($0.center, 1.7 * $0.radius) }
        let foxing = set.foxing.joined().map { clear($0.center, $0.radius) }
        let hair = hairPoints(set.hair).allSatisfy { clear($0, hairWidth) }
        // The folded triangle over its whole area, and the fold line with its offset shadow.
        let dogEar = trianglePoints(set.dogEar).allSatisfy { clear($0, 0.003) } && set.crease.allSatisfy { clear($0, 0.003) }
        let stain = !regions.contains { $0.contains(set.stainCenter) }
        // The stain's fade reaches 1.15× a grown region; keep the regions that can reach it.
        let cuts = stain ? regions.filter { e in
            Ellipse(cx: e.cx, cy: e.cy, a: 1.15 * (e.a + m), b: 1.15 * (e.b + m)).contains(set.stainCenter, margin: stainExtent)
        } : []
        let layout = Layout(variant: v, crackPoints: kept, tapered: tapered && kept > 0,
                            branches: mask(branches), flakes: mask(flakes), scuffs: mask(scuffs), pinholes: mask(pinholes),
                            dust: mask(dust), foxing: mask(foxing), hair: hair, dogEar: dogEar, stain: stain, stainCuts: cuts)
        return Evaluation(layout: layout, keptLength: lengthInPrint(set.crack[..<kept]), fullLength: lengthInPrint(set.crack[...]))
    }

    /// A grid over the triangle `t`, at most 0.003 H from any point of it for the dog-ear.
    static func trianglePoints(_ t: [CGPoint], steps: Int = 24) -> [CGPoint] {
        var points: [CGPoint] = []
        for i in 0...steps {
            for j in 0...(steps - i) {
                let u = Double(i) / Double(steps), v = Double(j) / Double(steps), w = 1 - u - v
                points.append(CGPoint(x: w * t[0].x + u * t[1].x + v * t[2].x, y: w * t[0].y + u * t[1].y + v * t[2].y))
            }
        }
        return points
    }

    /// The layout a photo's print draws (P.4): the variants that keep at least 60% of their crack
    /// are the candidates, and the seed picks one (`seed % count`); when none can, the variant
    /// with the longest crack left, the lowest index on a tie. Pure math, no drawing.
    static func layout(for print: PrintContext) -> Layout {
        let regions = avoidRegions(for: print.faces)
        let all = markSets.indices.map { evaluate(variant: $0, regions: regions) }
        let candidates = all.filter { $0.fraction >= 0.6 }
        if !candidates.isEmpty { return candidates[Int(print.seed % UInt32(candidates.count))].layout }
        var best = all[0]
        for e in all.dropFirst() where e.keptLength > best.keptLength { best = e }
        return best.layout
    }

    // MARK: Marks: drawing (CPU, once per layer size and layout)

    struct Rand {
        var state: UInt64
        mutating func next() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z ^= z >> 31
            return Double(z >> 11) / Double(UInt64(1) << 53)
        }
        mutating func range(_ a: Double, _ b: Double) -> Double { a + (b - a) * next() }
    }

    /// A jagged path from `a` to `b` (units of H, y down): a mean-reverting random walk across a
    /// gentle bend, `count` segments, with a sharper kink now and then (silver's `crackPath`).
    static func crackPath(from a: CGPoint, to b: CGPoint, count: Int, bend: Double, jitter: Double, salt: Int) -> [CGPoint] {
        let dx = b.x - a.x, dy = b.y - a.y
        let len = hypot(dx, dy)
        let nx = -dy / len, ny = dx / len
        var offset = 0.0, points: [CGPoint] = []
        for k in 0...count {
            let t = Double(k) / Double(count)
            if k > 0, k < count {
                let kink = Noise.unit(k, salt + 1) < 0.12 ? 3.0 : 1.0
                offset = 0.80 * offset + (Noise.unit(k, salt) - 0.5) * jitter * kink
            } else {
                offset = 0
            }
            let o = offset + bend * sin(Double.pi * t)
            points.append(CGPoint(x: a.x + dx * t + nx * o, y: a.y + dy * t + ny * o))
        }
        return points
    }

    /// `points[range]` shifted sideways by `offset`, as one path, so a translucent stroke never
    /// doubles up at the joints.
    static func polyline(_ points: [CGPoint], _ range: ClosedRange<Int>, offset: Double = 0) -> CGPath {
        let path = CGMutablePath()
        for k in range {
            let a = points[max(k - 1, 0)], b = points[min(k + 1, points.count - 1)]
            let len = max(hypot(b.x - a.x, b.y - a.y), 0.000001)
            let q = CGPoint(x: points[k].x - (b.y - a.y) / len * offset, y: points[k].y + (b.x - a.x) / len * offset)
            if k == range.lowerBound { path.move(to: q) } else { path.addLine(to: q) }
        }
        return path
    }

    static func rgba(_ r: Double, _ g: Double, _ b: Double, _ a: Double) -> CGColor {
        CGColor(colorSpace: FinishContext.sRGB, components: [r, g, b, a])!
    }

    /// The gray L that the marks ramp maps to the color closest to (r, g, b).
    static func level(_ r: Double, _ g: Double, _ b: Double) -> Double {
        let d = markDark, p = paperShow
        let ramp = (p.r - d.r, p.g - d.g, p.b - d.b)
        let dot = (r - d.r) * ramp.0 + (g - d.g) * ramp.1 + (b - d.b) * ramp.2
        return min(max(dot / (ramp.0 * ramp.0 + ramp.1 * ramp.1 + ramp.2 * ramp.2), 0), 1)
    }

    static func gray(_ level: Double, _ a: Double) -> CGColor { rgba(level, level, level, a) }

    /// Strokes a crack as one continuous line (silver's `strokeCrack`), on the gray ramp: a faint
    /// soft halo where the emulsion lifts, a faint dark lip on one side, a thin paper core along
    /// the whole path, and wider openings on about half of the runs of 5–20 segments. No gaps.
    /// With `taper`, the last `taper` segments narrow and fade to nothing: a crack tip.
    static func strokeCrack(_ ctx: CGContext, _ points: [CGPoint], width: Double, alpha: Double, salt: Int,
                            side: Double, taper: Int = 0) {
        let segments = points.count - 1
        guard segments >= 1 else { return }
        let tip = min(taper, segments), bodyEnd = segments - tip
        func stroke(_ path: CGPath, _ level: Double, _ a: Double, _ w: Double) {
            ctx.addPath(path); ctx.setStrokeColor(gray(level, a)); ctx.setLineWidth(w); ctx.strokePath()
        }
        // Butt caps when the crack ends inside the print, so the tip's pieces meet without beads.
        ctx.setLineCap(tip > 0 ? .butt : .round); ctx.setLineJoin(.round)
        if bodyEnd >= 1 {
            let body = 0...bodyEnd
            stroke(polyline(points, body), 1, 0.08 * alpha, width * 3.4)
            stroke(polyline(points, body, offset: side * width * 0.9), 0, 0.16 * alpha, width * 0.8)
            stroke(polyline(points, body), 1, 0.58 * alpha, width * 0.6)
            var k = 0, j = 0
            while k < bodyEnd - 1 {
                let end = min(bodyEnd, k + 5 + Int(Noise.unit(j, salt) * 16))
                if Noise.unit(j, salt + 1) < 0.55 {
                    stroke(polyline(points, k...end), 1, 0.50 * alpha, width * (0.9 + 0.5 * Noise.unit(j, salt + 2)))
                }
                k = end; j += 1
            }
        }
        for s in bodyEnd..<segments {
            let f = (Double(segments - s) - 0.5) / Double(tip)
            stroke(polyline(points, s...(s + 1)), 1, 0.08 * alpha * f, width * 3.4 * f)
            stroke(polyline(points, s...(s + 1), offset: side * width * 0.9 * f), 0, 0.16 * alpha * f, width * 0.8 * f)
            stroke(polyline(points, s...(s + 1)), 1, 0.58 * alpha * f, width * 0.6 * f)
        }
        ctx.setLineCap(.round)
    }

    /// A soft spot on the gray ramp: `level` at `alpha` out to `hard`·radius, fading to 0 at the radius.
    static func spot(_ ctx: CGContext, at c: CGPoint, radius: Double, level: Double, alpha: Double, hard: Double) {
        let colors = [gray(level, alpha), gray(level, alpha), gray(level, 0)] as CFArray
        let gradient = CGGradient(colorsSpace: FinishContext.sRGB, colors: colors, locations: [0, hard, 1])!
        ctx.drawRadialGradient(gradient, startCenter: c, startRadius: 0, endCenter: c, endRadius: radius, options: [])
    }

    /// One layout's marks for a `width`×`height` canonical print (≤ 1080×1920): the neutral marks
    /// drawn as gray on the ramp and kept as 8-bit gray + alpha, the stain (a coarse patch,
    /// under them) and the foxing (patches, over them).
    static func marksBitmaps(width w: Int, height h: Int, layout: Layout) -> MarksBitmaps {
        let set = markSets[layout.variant]
        let H = CGFloat(h)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: FinishContext.sRGB,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.interpolationQuality = .high
        // From here on: y down, units of H.
        ctx.translateBy(x: 0, y: H)
        ctx.scaleBy(x: H, y: -H)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        func on(_ mask: UInt64, _ j: Int) -> Bool { mask & (1 << UInt64(j)) != 0 }

        // 1. The crack, cut short and tapered when a face is in its way, with its branches and
        //    the flakes of emulsion gone along it.
        let crack = Array(set.crack.prefix(layout.crackPoints))
        strokeCrack(ctx, crack, width: crackWidth, alpha: crackAlpha, salt: set.crackSalt, side: set.side,
                    taper: layout.tapered ? taperSegments : 0)
        for (j, branch) in set.branches.enumerated() where on(layout.branches, j) {
            strokeCrack(ctx, branch.points, width: branchWidth, alpha: branchAlpha, salt: branch.salt, side: set.side)
        }
        for (j, flake) in set.flakes.enumerated() where on(layout.flakes, j) {
            spot(ctx, at: flake.center, radius: flake.radius, level: 1, alpha: 0.6, hard: 0.5)
        }

        // 2. A dog-eared corner: the folded corner a little lighter, a light fold line with a
        //    soft shadow beside it. Continuous.
        if layout.dogEar {
            ctx.setFillColor(gray(level(0.93, 0.91, 0.86), 0.10))
            ctx.beginPath(); ctx.addLines(between: set.dogEar); ctx.closePath(); ctx.fillPath()
            let all = 0...(set.crease.count - 1)
            ctx.addPath(polyline(set.crease, all, offset: set.side * 0.0017))
            ctx.setStrokeColor(gray(0, 0.09)); ctx.setLineWidth(0.0022); ctx.strokePath()
            ctx.addPath(polyline(set.crease, all))
            ctx.setStrokeColor(gray(level(0.93, 0.92, 0.88), 0.36)); ctx.setLineWidth(0.00062); ctx.strokePath()
        }

        // 3. Scuffs: fine light arcs.
        for (j, s) in set.scuffs.enumerated() where on(layout.scuffs, j) {
            ctx.setStrokeColor(gray(1, s.alpha)); ctx.setLineWidth(s.width)
            ctx.beginPath(); ctx.move(to: s.p); ctx.addQuadCurve(to: s.q, control: s.c); ctx.strokePath()
        }

        // 4. Pinholes (light) and dust specks (dark): small, soft.
        func dot(_ d: Dot, _ level: Double) {
            spot(ctx, at: d.center, radius: 1.7 * d.radius, level: level, alpha: d.alpha * 0.30, hard: 0.0)
            spot(ctx, at: d.center, radius: d.radius, level: level, alpha: d.alpha, hard: 0.55)
        }
        for (j, d) in set.pinholes.enumerated() where on(layout.pinholes, j) { dot(d, 1) }
        let dustLevel = level(0.10, 0.09, 0.08)
        for (j, d) in set.dust.enumerated() where on(layout.dust, j) { dot(d, dustLevel) }

        // 5. A hair, below the watermark band.
        if layout.hair {
            ctx.setStrokeColor(gray(level(0.08, 0.07, 0.06), hairAlpha)); ctx.setLineWidth(hairWidth)
            ctx.beginPath(); ctx.move(to: set.hair[0])
            ctx.addCurve(to: set.hair[3], control1: set.hair[1], control2: set.hair[2])
            ctx.strokePath()
        }

        // Keep gray and alpha (premultiplied): half the memory of RGBA.
        let src = ctx.data!.assumingMemoryBound(to: UInt8.self)
        var grayAlpha = Data(count: w * h * 2)
        grayAlpha.withUnsafeMutableBytes { buffer in
            let dst = buffer.bindMemory(to: UInt8.self).baseAddress!
            for p in 0..<(w * h) {
                dst[2 * p] = src[4 * p]
                dst[2 * p + 1] = src[4 * p + 3]
            }
        }
        let below = layout.stain ? [stainPatch(set, cuts: layout.stainCuts, layerWidth: w, layerHeight: h)] : []
        return MarksBitmaps(gray: grayAlpha, width: w, height: h, below: below,
                            above: foxingPatches(set, kept: layout.foxing, layerHeight: h))
    }

    /// The foxing (mark 6, sepia's rust spots) as one patch per cluster, at half resolution for
    /// the 1080×1920 layer (the spots are soft): (105, 66, 34) → (128, 86, 46) at 0.6α → 0.
    static func foxingPatches(_ set: MarkSet, kept: UInt64, layerHeight h: Int) -> [Patch] {
        let scale = h > 1000 ? 0.5 : 1.0
        let pxPerH = Double(h) * scale
        var patches: [Patch] = [], bit = 0
        for cluster in set.foxing {
            let spots = cluster.indices.filter { kept & (1 << UInt64(bit + $0)) != 0 }.map { cluster[$0] }
            bit += cluster.count
            guard !spots.isEmpty else { continue }
            let x0 = floor(spots.map { ($0.center.x - $0.radius) * pxPerH }.min()!) - 1
            let y0 = floor(spots.map { ($0.center.y - $0.radius) * pxPerH }.min()!) - 1
            let x1 = ceil(spots.map { ($0.center.x + $0.radius) * pxPerH }.max()!) + 1
            let y1 = ceil(spots.map { ($0.center.y + $0.radius) * pxPerH }.max()!) + 1
            let pw = Int(x1 - x0), ph = Int(y1 - y0)
            let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0, space: FinishContext.sRGB,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            // y down, units of H, with the patch's top-left at (x0, y0) patch pixels.
            ctx.translateBy(x: 0, y: CGFloat(ph)); ctx.scaleBy(x: 1, y: -1)
            ctx.translateBy(x: -x0, y: -y0); ctx.scaleBy(x: pxPerH, y: pxPerH)
            for s in spots {
                let colors = [rgba(105 / 255, 66 / 255, 34 / 255, s.alpha), rgba(128 / 255, 86 / 255, 46 / 255, s.alpha * 0.6),
                              rgba(130 / 255, 88 / 255, 48 / 255, 0)] as CFArray
                let gradient = CGGradient(colorsSpace: FinishContext.sRGB, colors: colors, locations: [0, 0.55, 1])!
                ctx.drawRadialGradient(gradient, startCenter: s.center, startRadius: 0, endCenter: s.center, endRadius: s.radius, options: [])
            }
            let origin = CGPoint(x: x0 / scale, y: Double(h) - (y0 + Double(ph)) / scale)
            patches.append(Patch(image: ctx.makeImage()!, origin: origin, scale: CGFloat(1 / scale)))
        }
        return patches
    }

    /// The faint, broken tide-line stain (top right, or top left mirrored), on the prototype's
    /// 480-per-H grid: a dark yellow-brown deposit whose alpha darkens paper white as the
    /// prototype's multiply did (inside 1.4%, the ring 2.0% in luminance). It fades out before
    /// any avoid region in `cuts`.
    static func stainPatch(_ set: MarkSet, cuts: [Ellipse], layerWidth w: Int, layerHeight h: Int) -> Patch {
        let pxPerH = Double(min(coarse.h, h))
        let U = printAspect, c = set.stainCenter
        let x0 = floor(max(0, c.x - stainExtent) * pxPerH), x1 = ceil(min(U, c.x + stainExtent) * pxPerH)
        let y0 = floor(max(0, c.y - stainExtent) * pxPerH), y1 = ceil(min(1, c.y + stainExtent) * pxPerH)
        let pw = max(1, Int(x1 - x0)), ph = max(1, Int(y1 - y0))
        var bytes = [UInt8](repeating: 0, count: pw * ph * 4)
        let sc = CGPoint(x: 0.88 * U, y: 0.12), m = faceClearance
        let col = stainColor
        for py in 0..<ph {
            for px in 0..<pw {
                let x = (x0 + Double(px) + 0.5) / pxPerH, y = (y0 + Double(py) + 0.5) / pxPerH
                // The prototype's field, mirrored for a mirrored layout.
                let u = set.mirrored ? U - x : x
                let dx = u - sc.x, dy = y - sc.y
                let ang = atan2(dy, dx)
                let radius = stainRadius * (1 + 0.9 * (fbm(cos(ang) * 1.6 + 4, sin(ang) * 1.6 + 4, 37, octaves: 4) - 0.5))
                    * (1 + 0.25 * (fbm(u * 9, y * 9, 41, octaves: 2) - 0.5))
                let dist = hypot(dx, dy)
                let inside = smoothstep(radius + 0.006, radius - 0.010, dist)
                let ring = exp(-pow((dist - radius) / 0.0045, 2))
                var a = 0.0234 * inside + 0.0341 * ring
                for e in cuts {
                    let ex = (x - e.cx) / (e.a + m), ey = (y - e.cy) / (e.b + m)
                    a *= smoothstep(1, 1.15, (ex * ex + ey * ey).squareRoot())
                }
                let p = (py * pw + px) * 4
                bytes[p] = UInt8(col.r * a * 255 + 0.5)
                bytes[p + 1] = UInt8(col.g * a * 255 + 0.5)
                bytes[p + 2] = UInt8(col.b * a * 255 + 0.5)
                bytes[p + 3] = UInt8(a * 255 + 0.5)
            }
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let image = CGImage(width: pw, height: ph, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: pw * 4,
                            space: FinishContext.sRGB, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
        let scale = Double(h) / pxPerH
        return Patch(image: image, origin: CGPoint(x: x0 * scale, y: Double(h) - (y0 + Double(ph)) * scale), scale: CGFloat(scale))
    }

    /// The marks layer of `print` for a `renderSize` frame at the base framing (unmoved), from
    /// the cache: what P3 checks against the faces.
    static func marksLayer(renderSize: CGSize, print: PrintContext) -> CIImage {
        Cache.shared.layers(for: renderSize, vignette: 1, damage: true, print: print).marks
    }

    // MARK: Helpers

    static func matrix(_ image: CIImage, r: CIVector, g: CIVector, b: CIVector, bias: CIVector) -> CIImage {
        image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": r, "inputGVector": g, "inputBVector": b,
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1), "inputBiasVector": bias,
        ])
    }

    static func clamp(_ image: CIImage) -> CIImage {
        image.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1),
        ])
    }
}
