import CoreGraphics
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
        if photo.soft != nil, soft == nil { return nil }
        if photo.clear != nil, clear == nil { return nil }
    }

    /// Draws one frame's steps into `buffer` (32BGRA, Metal compatible). False when it didn't:
    /// the buffer then holds nothing useful.
    func draw(_ ops: [DrawOp], into buffer: CVPixelBuffer) async -> Bool {
        guard let steps = steps(for: ops), !steps.isEmpty,
              let wrapped = wrap(buffer), let target = CVMetalTextureGetTexture(wrapped),
              let list = kit.device.makeBuffer(bytes: steps, length: steps.count * MemoryLayout<Step>.stride),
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
        for (index, texture) in [plain, soft ?? plain, clear ?? plain, kit.grain].enumerated() {
            encoder.setFragmentTexture(texture, index: index)
        }
        // One rectangle per step, in order: each only touches the pixels it can change.
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: steps.count)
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
        /// 5 a radial gradient, 6 a linear one, 7 a streak, 8 grain.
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
        var colors = (SIMD4<Float>(), SIMD4<Float>(), SIMD4<Float>(), SIMD4<Float>())
    }

    /// Nil when a step has more colors than the shader takes. No template's does.
    private func steps(for ops: [DrawOp]) -> [Step]? {
        let whole = SIMD4<Float>(0, 0, Float(size.width), Float(size.height))
        var steps: [Step] = []
        steps.reserveCapacity(ops.count)
        for op in ops {
            var step = Step()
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
            }
            if step.box.z > step.box.x, step.box.w > step.box.y { steps.append(step) }
        }
        return steps
    }

    /// Which photo pixel lands on each pixel of the frame, under `transform`.
    private func aim(_ step: inout Step, _ transform: CGAffineTransform, at photo: MTLTexture) {
        let back = transform.inverted()
            .concatenating(CGAffineTransform(translationX: -photoRect.minX, y: -photoRect.minY))
            .concatenating(CGAffineTransform(scaleX: CGFloat(photo.width) / photoRect.width, y: CGFloat(photo.height) / photoRect.height))
        step.across = SIMD4(Float(back.a), Float(back.c), Float(back.tx), 0)
        step.down = SIMD4(Float(back.b), Float(back.d), Float(back.ty), 0)
        // Photo pixels under one pixel of the frame: every one of them has to count.
        step.samples = UInt32(min(max((hypot(back.a, back.b) - 0.02).rounded(.up), 1), 8))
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
        float4 box, shape, extra, across, down, places;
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

    fragment float4 paint(Spot in [[stage_in]], float4 under [[color(0)]], constant Step *steps [[buffer(0)]],
                          texture2d<float> plain [[texture(0)]], texture2d<float> soft [[texture(1)]],
                          texture2d<float> clear [[texture(2)]], texture2d<float> grain [[texture(3)]]) {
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
        }
        return float4(blended(step.blend, under.rgb, top.rgb, top.a), 1);
    }
    """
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
