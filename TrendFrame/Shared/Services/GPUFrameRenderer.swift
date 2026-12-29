import CoreGraphics
import CoreText
import CoreVideo
import Foundation
import Metal

/// Draws a clip's frames on the GPU: the same `FrameComposer` steps as `CGFrameRenderer`, with
/// the same geometry, colors, blending and 8-bit rounding, in a fraction of the time. Drawing a
/// 4K frame took an iPhone 15 Pro Max's processor about 0.4 s, over a minute for a 6 s clip.
///
/// `CGFrameRenderer` stays the reference, and draws whatever this can't: `draw` returns false
/// for a frame the GPU didn't finish (iOS refuses it to apps in the background), and the caller
/// draws that frame with CoreGraphics instead.
final class GPUFrameRenderer: @unchecked Sendable {
    private let kit: Kit
    private let cache: CVMetalTextureCache
    private let photoRect: CGRect
    private let size: CGSize
    /// The clip's photo, and its out-of-focus and clear versions when the template has them.
    private let plain: MTLTexture
    private let soft: MTLTexture?
    private let clear: MTLTexture?
    /// A scene's layers: the subject, its background and so on.
    private var layers: [PhotoLayer: MTLTexture] = [:]
    private let hasLayers: Bool
    private let info: SceneInfo
    /// Words and pencil lines, drawn once by CoreGraphics and then used like a photo.
    private var drawings: [String: MTLTexture] = [:]
    private let lock = NSLock()
    /// After a refused frame the GPU gets a pause: in the background it would refuse every one.
    private var pausedUntil: ContinuousClock.Instant?

    /// Nil when this device can't do it, or is out of memory for the photo.
    init?(_ photo: PreparedPhoto, size: CGSize) {
        guard let kit = Kit.shared, let plain = kit.texture(photo.image) else { return nil }
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, kit.device, nil, &cache)
        guard let cache else { return nil }
        self.kit = kit
        self.cache = cache
        self.plain = plain
        self.size = size
        photoRect = FrameComposer.photoRect(photoSize: CGSize(width: photo.image.width, height: photo.image.height), in: size)
        soft = photo.soft.flatMap(kit.texture)
        clear = photo.clear.flatMap(kit.texture)
        hasLayers = photo.layers != nil
        info = photo.info
        for (layer, picture) in photo.layers?.images ?? [:] where layer != .photo {
            guard let texture = kit.texture(picture) else { return nil }
            layers[layer] = texture
        }
        if photo.soft != nil, soft == nil { return nil }
        if photo.clear != nil, clear == nil { return nil }
    }

    /// Draws one frame's steps into `buffer` (32BGRA, Metal compatible). False when it didn't:
    /// the buffer then holds nothing useful.
    func draw(_ ops: [DrawOp], into buffer: CVPixelBuffer) async -> Bool {
        guard let (steps, pictures, bends) = steps(for: ops), !steps.isEmpty,
              let wrapped = wrap(buffer), let target = CVMetalTextureGetTexture(wrapped),
              let list = kit.device.makeBuffer(bytes: steps, length: steps.count * MemoryLayout<Step>.stride),
              let moved = kit.device.makeBuffer(bytes: bends, length: bends.count * MemoryLayout<SIMD2<Float>>.stride),
              let commands = kit.queue.makeCommandBuffer()
        else { return false }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return false }
        var frame = SIMD2<Float>(Float(size.width), Float(size.height))
        encoder.setRenderPipelineState(kit.pipeline)
        encoder.setVertexBuffer(list, offset: 0, index: 0)
        encoder.setVertexBytes(&frame, length: MemoryLayout<SIMD2<Float>>.size, index: 1)
        encoder.setFragmentBuffer(list, offset: 0, index: 0)
        encoder.setFragmentBuffer(moved, offset: 0, index: 1)
        for (index, texture) in [plain, soft ?? plain, clear ?? plain, kit.grain].enumerated() {
            encoder.setFragmentTexture(texture, index: index)
        }
        // One rectangle per step, in order: each only touches the pixels it can change.
        // Steps with a picture of their own start a new batch.
        var first = 0
        while first < steps.count {
            var end = first + 1
            while end < steps.count, pictures[end] === pictures[first] { end += 1 }
            encoder.setFragmentTexture(pictures[first] ?? plain, index: 4)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: end - first, baseInstance: first)
            first = end
        }
        encoder.endEncoding()

        let held = Held(buffer: buffer, texture: wrapped)
        let drawn = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            commands.addCompletedHandler { finished in
                withExtendedLifetime(held) { done.resume(returning: finished.status == .completed) }
            }
            commands.commit()
        }
        if !drawn { lock.withLock { pausedUntil = .now + .seconds(1) } }
        return drawn
    }

    /// `buffer` as something the GPU can draw into. Nil during the pause.
    private func wrap(_ buffer: CVPixelBuffer) -> CVMetalTexture? {
        lock.withLock {
            if let pausedUntil, .now < pausedUntil { return nil }
            var wrapped: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil, .bgra8Unorm, Int(size.width), Int(size.height), 0, &wrapped)
            return wrapped
        }
    }

    // MARK: - Steps

    /// A drawing step as the shader reads it. Same layout as `Step` in `source`.
    private struct Step {
        /// What to draw: 0–2 the photo (plain, soft, clear), 3 a band of it, 4 one color,
        /// 5 a radial gradient, 6 a linear one, 7 a streak, 8 grain, 9 a picture of its own in a
        /// rounded rect, 10 a rounded rect in one color, 11 its shadow, 12 all but a rounded rect,
        /// 13 a picture whose parts move apart, by the bend that starts at `places.x`.
        var kind: UInt32 = 0
        var blend: UInt32 = 0
        var stopCount: UInt32 = 0
        /// Samples per pixel and side when the photo is shrunk.
        var samples: UInt32 = 1
        /// The pixels it can change: left, top, right, bottom.
        var box = SIMD4<Float>()
        /// Two points, or a center and one or two radii.
        var shape = SIMD4<Float>()
        /// Opacity, then the streak's width.
        var extra = SIMD4<Float>()
        /// From a pixel of the frame to one of the photo.
        var across = SIMD4<Float>()
        var down = SIMD4<Float>()
        var places = SIMD4<Float>()
        /// From a pixel of the frame to the rounded rect's own space. The rect is in `shape`: its
        /// center and half its size. `extra` has its corner, then how much larger it is drawn.
        var inAcross = SIMD4<Float>()
        var inDown = SIMD4<Float>()
        var colors = (SIMD4<Float>(), SIMD4<Float>(), SIMD4<Float>(), SIMD4<Float>())
    }

    /// The steps, for each the picture only it uses, and the bends of the 3D ones. Nil when a step
    /// is more than the shader takes (five colors, say). No template's is.
    private func steps(for ops: [DrawOp]) -> ([Step], [MTLTexture?], [SIMD2<Float>])? {
        let whole = SIMD4<Float>(0, 0, Float(size.width), Float(size.height))
        var steps: [Step] = []
        steps.reserveCapacity(ops.count)
        var pictures: [MTLTexture?] = []
        // Never empty: the shader always gets the buffer.
        var bends = [SIMD2<Float>.zero]
        func add(_ step: Step, _ picture: MTLTexture? = nil) {
            guard step.box.z > step.box.x, step.box.w > step.box.y else { return }
            steps.append(step)
            pictures.append(picture)
        }
        for op in ops {
            var step = Step()
            var picture: MTLTexture?
            step.box = whole
            switch op {
            case let .photo(transform, alpha, blend):
                step.kind = 0
                step.blend = blend.code
                step.extra.x = Float(alpha)
                aim(&step, transform, at: plain)

            case let .softPhoto(transform, alpha, _):
                guard let soft else { continue }
                step.kind = 1
                step.extra.x = Float(alpha)
                aim(&step, transform, at: soft)

            case let .clearPhoto(transform, alpha, _):
                guard let clear else { continue }
                step.kind = 2
                step.extra.x = Float(alpha)
                aim(&step, transform, at: clear)

            case let .photoBand(transform, center, inner, outer, alpha):
                step.kind = 3
                step.extra.x = Float(alpha)
                step.shape = SIMD4(Float(center.x), Float(center.y), Float(inner), Float(outer))
                step.box = box(center, outer + 1)
                aim(&step, transform, at: plain)

            case let .fill(color, blend):
                step.kind = 4
                step.blend = blend.code
                step.colors.0 = color.vector

            case let .radial(center, radius, stops, blend):
                guard radius > 0 else { continue }
                guard shade(&step, stops) else { return nil }
                step.kind = 5
                step.blend = blend.code
                step.shape = SIMD4(Float(center.x), Float(center.y), Float(radius), 0)
                // One that fades to nothing only changes its own square.
                if (stops.last?.color.a ?? 1) <= 0.002 { step.box = box(center, radius) }

            case let .linear(from, to, stops, blend):
                guard shade(&step, stops) else { return nil }
                step.kind = 6
                step.blend = blend.code
                step.shape = SIMD4(Float(from.x), Float(from.y), Float(to.x), Float(to.y))

            case let .streak(from, to, width, stops, blend):
                guard shade(&step, stops) else { return nil }
                step.kind = 7
                step.blend = blend.code
                step.shape = SIMD4(Float(from.x), Float(from.y), Float(to.x), Float(to.y))
                step.extra.y = Float(width)
                let reach = width / 2 + 1
                step.box = box(CGRect(x: min(from.x, to.x), y: min(from.y, to.y), width: abs(to.x - from.x), height: abs(to.y - from.y))
                    .insetBy(dx: -reach, dy: -reach))

            case let .grain(offset, tileSize, alpha, blend):
                step.kind = 8
                step.blend = blend.code
                step.extra.x = Float(alpha)
                // CoreGraphics repeats a tile every whole number of pixels, starting on one.
                let bottom = size.height - (size.height - (tileSize - offset.y)).rounded()
                step.shape = SIMD4(Float((-offset.x).rounded()), Float(bottom), Float(tileSize), Float(max(1, tileSize.rounded())))

            case let .layer(layer, transform, alpha, blend):
                guard let texture = texture(of: layer) else { continue }
                picture = texture
                step.kind = 9
                step.blend = blend.code
                step.extra.x = Float(alpha)
                aim(&step, transform, at: texture)
                frame(&step, photoRect, corner: 0, transform)

            case let .relief(layer, bend, transform, alpha):
                guard let texture = texture(of: layer) else { continue }
                picture = texture
                step.kind = 13
                step.extra.x = Float(alpha)
                step.places.x = Float(bends.count)
                bends += bend.shifts
                step.box = box(bend.area(of: info.part(layer), photoRect: photoRect, transform, frame: size))
                aim(&step, transform, at: texture)

            case let .panel(layer, source, rect, corner, transform, alpha):
                guard let texture = texture(of: layer), source.width > 0 else { continue }
                picture = texture
                step.kind = 9
                step.extra.x = Float(alpha)
                let k = rect.width / source.width
                aim(&step, CGAffineTransform(translationX: -source.minX, y: -source.minY)
                    .concatenating(CGAffineTransform(scaleX: k, y: k))
                    .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY))
                    .concatenating(transform), at: texture)
                frame(&step, rect, corner: corner, transform)

            case let .shape(rects, corner, color, shadow, transform):
                step.colors.0 = color.vector
                if shadow > 0 {
                    // The shadow of several rects at once would need all of them in one step.
                    guard rects.count == 1 else { return nil }
                    var dark = Step()
                    dark.kind = 11
                    dark.colors.0 = SIMD4(0.08, 0.05, 0.04, Float(0.5 * color.a))
                    let fall = transform.concatenating(CGAffineTransform(translationX: 0, y: shadow * 0.45))
                    frame(&dark, rects[0], corner: corner, fall, margin: shadow * 1.6)
                    // CoreGraphics blurs a shadow by half the number it is given.
                    dark.extra.y = Float(shadow / 2)
                    add(dark)
                }
                for rect in rects {
                    step.kind = 10
                    frame(&step, rect, corner: corner, transform)
                    add(step)
                }
                continue

            case let .text(string, font, points, color, transform, alpha):
                let width = font.unitWidth(string) * points
                // Room for letters that swing out past the line's own width and height.
                let base = font.capHeight * points / 2
                let area = CGRect(x: -width / 2 - points * 0.4, y: base - points * 1.2, width: width + points * 0.8, height: points * 1.8)
                let drawn = drawing("\(font.rawValue) \(points) \(color) \(string)", area, transform) { ctx in
                    ctx.scaleBy(x: 1, y: -1)
                    ctx.textMatrix = .identity
                    ctx.textPosition = CGPoint(x: -width / 2, y: -base)
                    CTLineDraw(font.line(string, size: points, color: color.cgColor), ctx)
                }
                guard let drawn else { return nil }
                picture = drawn
                step.kind = 9
                step.extra.x = Float(alpha)
                lay(&step, drawn, over: area, transform)

            case let .stroke(points, width, color, transform):
                guard let first = points.first, let last = points.last else { continue }
                let reach = points.dropFirst().reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
                let area = reach.insetBy(dx: -width, dy: -width)
                let drawn = drawing("line \(points.count) \(first) \(last) \(width) \(color)", area, transform) { ctx in
                    ctx.addLines(between: points)
                    ctx.setLineWidth(CGFloat(width))
                    ctx.setLineCap(.round)
                    ctx.setLineJoin(.round)
                    ctx.setStrokeColor(color.cgColor)
                    ctx.strokePath()
                }
                guard let drawn else { return nil }
                picture = drawn
                step.kind = 9
                step.extra.x = 1
                lay(&step, drawn, over: area, transform)

            case let .gate(rect, corner):
                // The same three edges as `CGFrameRenderer`.
                for (grow, alpha) in [(0.0, 0.45), (0.35, 0.6), (0.7, 1.0)] {
                    let by = grow * 0.012 * size.width
                    step.kind = 12
                    step.colors.0 = SIMD4(0.02, 0.02, 0.02, Float(alpha))
                    frame(&step, rect.insetBy(dx: -by, dy: -by), corner: corner + by, .identity)
                    step.box = whole
                    add(step)
                }
                continue
            }
            add(step, picture)
        }
        return (steps, pictures, bends)
    }

    /// The same picture as `PreparedPhoto.image(_:)`.
    private func texture(of layer: PhotoLayer) -> MTLTexture? {
        if layer == .photo { return plain }
        return layers[layer] ?? (layer == .plate && hasLayers ? plain : nil)
    }

    /// Keeps the step inside `rect`, with round corners, under `transform`.
    private func frame(_ step: inout Step, _ rect: CGRect, corner: Double, _ transform: CGAffineTransform, margin: Double = 0) {
        let back = transform.inverted()
        step.inAcross = SIMD4(Float(back.a), Float(back.c), Float(back.tx), 0)
        step.inDown = SIMD4(Float(back.b), Float(back.d), Float(back.ty), 0)
        step.shape = SIMD4(Float(rect.midX), Float(rect.midY), Float(rect.width / 2), Float(rect.height / 2))
        step.extra.z = Float(max(0, min(corner, min(rect.width, rect.height) / 2)))
        step.extra.w = Float(hypot(transform.a, transform.b))
        step.box = box(rect.applying(transform).insetBy(dx: -margin - 1, dy: -margin - 1))
    }

    /// Lays a drawing of `area` back where it belongs.
    private func lay(_ step: inout Step, _ drawn: MTLTexture, over area: CGRect, _ transform: CGAffineTransform) {
        let back = transform.inverted()
            .concatenating(CGAffineTransform(translationX: -area.minX, y: -area.minY))
            .concatenating(CGAffineTransform(scaleX: CGFloat(drawn.width) / area.width, y: CGFloat(drawn.height) / area.height))
        sample(&step, back)
        frame(&step, area, corner: 0, transform)
    }

    /// What `draw` draws in `area` (y down), large enough for `transform`. Kept for later frames,
    /// in steps of size, so a slow zoom doesn't draw it again each time.
    private func drawing(_ name: String, _ area: CGRect, _ transform: CGAffineTransform, _ draw: (CGContext) -> Void) -> MTLTexture? {
        func enough(_ scale: Double) -> Double { pow(2, (log2(max(scale, 0.01)) * 2 - 0.01).rounded(.up) / 2) }
        let across = enough(hypot(transform.a, transform.b)), down = enough(hypot(transform.c, transform.d))
        let key = "\(name) \(across) \(down)"
        if let made = lock.withLock({ drawings[key] }) { return made }
        let width = Int((area.width * across).rounded(.up)), height = Int((area.height * down).rounded(.up))
        guard width > 0, height > 0, width <= 8192, height <= 8192, let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: CGFloat(width) / area.width, y: -CGFloat(height) / area.height)
        ctx.translateBy(x: -area.minX, y: -area.minY)
        draw(ctx)
        guard let image = ctx.makeImage(), let texture = kit.texture(image) else { return nil }
        lock.withLock {
            // A pencil line is new on every frame while it is being drawn: only the latest stays.
            if name.hasPrefix("line ") { drawings = drawings.filter { !$0.key.hasPrefix("line ") } }
            drawings[key] = texture
        }
        return texture
    }

    /// Which photo pixel lands on each pixel of the frame, under `transform`.
    private func aim(_ step: inout Step, _ transform: CGAffineTransform, at photo: MTLTexture) {
        let back = transform.inverted()
            .concatenating(CGAffineTransform(translationX: -photoRect.minX, y: -photoRect.minY))
            .concatenating(CGAffineTransform(scaleX: CGFloat(photo.width) / photoRect.width, y: CGFloat(photo.height) / photoRect.height))
        sample(&step, back)
    }

    private func sample(_ step: inout Step, _ back: CGAffineTransform) {
        step.across = SIMD4(Float(back.a), Float(back.c), Float(back.tx), 0)
        step.down = SIMD4(Float(back.b), Float(back.d), Float(back.ty), 0)
        // Photo pixels under one pixel of the frame: every one of them has to count.
        step.samples = UInt32(min(max((max(hypot(back.a, back.b), hypot(back.c, back.d)) - 0.02).rounded(.up), 1), 8))
    }

    private func shade(_ step: inout Step, _ stops: [GradientStop]) -> Bool {
        guard (1...4).contains(stops.count) else { return false }
        step.stopCount = UInt32(stops.count)
        for (index, stop) in stops.enumerated() {
            step.places[index] = Float(stop.location)
            switch index {
            case 0: step.colors.0 = stop.color.vector
            case 1: step.colors.1 = stop.color.vector
            case 2: step.colors.2 = stop.color.vector
            default: step.colors.3 = stop.color.vector
            }
        }
        return true
    }

    private func box(_ center: CGPoint, _ radius: Double) -> SIMD4<Float> {
        box(CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }

    /// `rect` in whole pixels, inside the frame; empty when it lies outside.
    private func box(_ rect: CGRect) -> SIMD4<Float> {
        let inside = rect.integral.intersection(CGRect(origin: .zero, size: size))
        guard !inside.isNull else { return SIMD4() }
        return SIMD4(Float(inside.minX), Float(inside.minY), Float(inside.maxX), Float(inside.maxY))
    }
}

// MARK: - What every clip shares

/// The frame and its texture, kept until the GPU is done with them.
private struct Held: @unchecked Sendable {
    let buffer: CVPixelBuffer
    let texture: CVMetalTexture
}

/// The GPU, the shader and the grain, made once for the app.
private final class Kit: @unchecked Sendable {
    static let shared = Kit()

    let device: MTLDevice
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    let grain: MTLTexture

    private init?() {
        // Every iPhone with iOS 17 has this family. The simulator doesn't: its GPU can't read what
        // is already drawn, so videos are drawn on the processor there.
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple5),
              let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: Self.source, options: nil),
              let noise = GrainTile.image, let grain = Self.texture(noise, on: device)
        else { return nil }
        let description = MTLRenderPipelineDescriptor()
        description.vertexFunction = library.makeFunction(name: "place")
        description.fragmentFunction = library.makeFunction(name: "paint")
        description.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: description) else { return nil }
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
        self.grain = grain
    }

    func texture(_ image: CGImage) -> MTLTexture? { Self.texture(image, on: device) }

    /// `image` in 8-bit sRGB, top row first. The shader reads the stored values as they are,
    /// because CoreGraphics blends those too.
    private static func texture(_ image: CGImage, on device: MTLDevice) -> MTLTexture? {
        let width = image.width, height = image.height
        let description = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ), let texture = device.makeTexture(descriptor: description) else { return nil }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = context.data else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pixels, bytesPerRow: width * 4)
        return texture
    }

    /// Compiled when the first video is made; iOS keeps the result for later ones.
    private static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Step {
        uint kind, blend, stopCount, samples;
        float4 box, shape, extra, across, down, places, inAcross, inDown;
        float4 colors[4];
    };

    struct Spot {
        float4 position [[position]];
        uint step [[flat]];
    };

    vertex Spot place(uint corner [[vertex_id]], uint step [[instance_id]],
                      constant Step *steps [[buffer(0)]], constant float2 &frame [[buffer(1)]]) {
        float4 box = steps[step].box;
        float2 at = float2(corner & 1 ? box.z : box.x, corner & 2 ? box.w : box.y);
        return { float4(at.x / frame.x * 2 - 1, 1 - at.y / frame.y * 2, 0, 1), step };
    }

    // The color at a point of a picture, in its own pixels. Between two of them it eases from
    // one to the other, as CoreGraphics does.
    static float4 eased(texture2d<float> picture, float2 at) {
        constexpr sampler linearly(filter::linear, address::clamp_to_edge);
        at -= 0.5;
        float2 whole = floor(at), part = at - whole;
        part = part * part * (3 - 2 * part);
        return picture.sample(linearly, (whole + part + 0.5) / float2(picture.get_width(), picture.get_height()));
    }

    // The photo at a point of the frame. One that is shrunk is averaged over the pixel.
    static float4 photoAt(texture2d<float> photo, float2 point, constant Step &step) {
        uint n = step.samples;
        float4 sum = 0;
        for (uint y = 0; y < n; y++) {
            for (uint x = 0; x < n; x++) {
                float3 q = float3(point + (float2(x, y) + 0.5) / float(n) - 0.5, 1);
                sum += eased(photo, float2(dot(step.across.xyz, q), dot(step.down.xyz, q)));
            }
        }
        return sum / float(n * n);
    }

    // The same for a picture whose parts move apart. `bends` has, for every cell of it, how far
    // away what is seen there comes from. Between the cells it is in between.
    static float4 bentAt(texture2d<float> picture, float2 point, constant Step &step, constant float2 *bends) {
        constexpr uint columns = COLUMNS, rows = ROWS;
        float2 size = float2(picture.get_width(), picture.get_height());
        float3 middle = float3(point, 1);
        float2 cell = clamp(float2(dot(step.across.xyz, middle), dot(step.down.xyz, middle)) / size * float2(columns, rows) - 0.5,
                            0.0, float2(columns - 1, rows - 1));
        uint2 low = min(uint2(cell), uint2(columns - 2, rows - 2));
        float2 part = cell - float2(low);
        constant float2 *from = bends + uint(step.places.x) + low.y * columns + low.x;
        float2 shift = size * mix(mix(from[0], from[1], part.x), mix(from[columns], from[columns + 1], part.x), part.y);
        uint n = step.samples;
        float4 sum = 0;
        for (uint y = 0; y < n; y++) {
            for (uint x = 0; x < n; x++) {
                float3 q = float3(point + (float2(x, y) + 0.5) / float(n) - 0.5, 1);
                sum += eased(picture, float2(dot(step.across.xyz, q), dot(step.down.xyz, q)) + shift);
            }
        }
        return sum / float(n * n);
    }

    // How far a point of the frame is outside the step's rounded rect, in frame pixels.
    static float outside(float2 point, constant Step &step) {
        float3 q = float3(point, 1);
        float2 at = abs(float2(dot(step.inAcross.xyz, q), dot(step.inDown.xyz, q)) - step.shape.xy);
        float2 past = at - step.shape.zw + step.extra.z;
        return (length(max(past, 0)) + min(max(past.x, past.y), 0.0) - step.extra.z) * step.extra.w;
    }

    // The area under a bell curve of width 1, up to `x`.
    static float under(float x) {
        float a = abs(x) * 0.70710678, t = 1 / (1 + 0.3275911 * a);
        float rest = ((((1.061405429 * t - 1.453152027) * t + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t * exp(-a * a);
        return x < 0 ? rest / 2 : 1 - rest / 2;
    }

    // A rect blurred by `extra.y` frame pixels.
    static float shadowAt(float2 point, constant Step &step) {
        float3 q = float3(point, 1);
        float2 at = float2(dot(step.inAcross.xyz, q), dot(step.inDown.xyz, q)) - step.shape.xy;
        float2 low = (at + step.shape.zw) * step.extra.w / step.extra.y, high = (at - step.shape.zw) * step.extra.w / step.extra.y;
        return (under(low.x) - under(high.x)) * (under(low.y) - under(high.y));
    }

    // The gradient's color at `t`, keeping the end colors past either end.
    static float4 shadeAt(float t, constant Step &step) {
        if (t <= step.places[0]) { return step.colors[0]; }
        for (uint i = 1; i < step.stopCount; i++) {
            if (t < step.places[i]) {
                float share = (t - step.places[i - 1]) / max(step.places[i] - step.places[i - 1], 1e-6);
                return mix(step.colors[i - 1], step.colors[i], share);
            }
        }
        return step.colors[step.stopCount - 1];
    }

    static float lum(float3 c) { return dot(c, float3(0.3, 0.59, 0.11)); }

    static float3 setLum(float3 c, float l) {
        c += l - lum(c);
        float low = min(c.r, min(c.g, c.b)), high = max(c.r, max(c.g, c.b));
        if (low < 0) { c = l + (c - l) * l / max(l - low, 1e-6); }
        if (high > 1) { c = l + (c - l) * (1 - l) / max(high - l, 1e-6); }
        return c;
    }

    static float3 setSat(float3 c, float s) {
        float low = min(c.r, min(c.g, c.b)), high = max(c.r, max(c.g, c.b));
        return high > low ? (c - low) * s / (high - low) : float3(0);
    }

    // `top` over `under`: the blend modes of the PDF specification, which CoreGraphics follows.
    static float3 blended(uint mode, float3 under, float3 top, float alpha) {
        float3 mixed = top;
        switch (mode) {
            case 1: mixed = under + top - under * top; break;
            case 2: return min(under + top * alpha, 1);
            case 3: mixed = under * top; break;
            case 4: {
                float3 root = select(sqrt(under), ((16 * under - 12) * under + 4) * under, under <= 0.25);
                mixed = select(under + (2 * top - 1) * (root - under), under - (1 - 2 * top) * under * (1 - under), top <= 0.5);
                break;
            }
            case 5: mixed = select(1 - 2 * (1 - under) * (1 - top), 2 * under * top, under <= 0.5); break;
            case 6: mixed = setLum(setSat(under, max(top.r, max(top.g, top.b)) - min(top.r, min(top.g, top.b))), lum(under)); break;
        }
        return mix(under, mixed, alpha);
    }

    fragment float4 paint(Spot in [[stage_in]], float4 under [[color(0)]], constant Step *steps [[buffer(0)]], constant float2 *bends [[buffer(1)]],
                          texture2d<float> plain [[texture(0)]], texture2d<float> soft [[texture(1)]],
                          texture2d<float> clear [[texture(2)]], texture2d<float> grain [[texture(3)]],
                          texture2d<float> picture [[texture(4)]]) {
        constant Step &step = steps[in.step];
        float2 point = in.position.xy;
        float4 top = 0;
        switch (step.kind) {
            case 0: case 1: case 2: case 3: {
                float4 c = step.kind == 1 ? photoAt(soft, point, step) : step.kind == 2 ? photoAt(clear, point, step) : photoAt(plain, point, step);
                top = float4(c.a > 0 ? c.rgb / c.a : float3(0), c.a * step.extra.x);
                if (step.kind == 3) {
                    float away = distance(point, step.shape.xy);
                    top.a *= saturate(step.shape.w - away + 0.5) * (step.shape.z > 0 ? saturate(away - step.shape.z + 0.5) : 1);
                }
                break;
            }
            case 4: top = step.colors[0]; break;
            case 5: top = shadeAt(distance(point, step.shape.xy) / step.shape.z, step); break;
            case 6: case 7: {
                float2 along = step.shape.zw - step.shape.xy;
                float t = dot(point - step.shape.xy, along) / max(dot(along, along), 1e-6);
                top = shadeAt(t, step);
                if (step.kind == 7) {
                    float away = distance(point, step.shape.xy + saturate(t) * along);
                    top.a *= saturate(step.extra.y / 2 - away + 0.5) * min(step.extra.y, 1.0);
                }
                break;
            }
            case 8: {
                // Each tile stands on its head, because the frame's y points down.
                float2 at = float2(point.x - step.shape.x, step.shape.y - point.y);
                at -= floor(at / step.shape.w) * step.shape.w;
                top = float4(eased(grain, at / step.shape.z * float2(grain.get_width(), grain.get_height())).rgb, step.extra.x);
                break;
            }
            case 9: {
                float4 c = photoAt(picture, point, step);
                top = float4(c.a > 0 ? c.rgb / c.a : float3(0), c.a * step.extra.x * saturate(0.5 - outside(point, step)));
                break;
            }
            case 10: top = step.colors[0]; top.a *= saturate(0.5 - outside(point, step)); break;
            case 11: top = step.colors[0]; top.a *= shadowAt(point, step); break;
            case 12: top = step.colors[0]; top.a *= saturate(0.5 + outside(point, step)); break;
            case 13: {
                float4 c = bentAt(picture, point, step, bends);
                top = float4(c.a > 0 ? c.rgb / c.a : float3(0), c.a * step.extra.x);
                break;
            }
        }
        return float4(blended(step.blend, under.rgb, top.rgb, top.a), 1);
    }
    """.replacingOccurrences(of: "COLUMNS", with: "\(Relief.columns)").replacingOccurrences(of: "ROWS", with: "\(Relief.rows)")
}

private extension RGBA {
    var vector: SIMD4<Float> { SIMD4(Float(r), Float(g), Float(b), Float(a)) }
}

private extension FrameBlend {
    /// Its number in the shader's `blended`.
    var code: UInt32 {
        switch self {
        case .normal: 0
        case .screen: 1
        case .plusLighter: 2
        case .multiply: 3
        case .softLight: 4
        case .overlay: 5
        case .saturation: 6
        }
    }
}
