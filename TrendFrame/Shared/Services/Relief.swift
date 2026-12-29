import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import simd

/// How near each part of a photo is. A camera that moves sees near things shift more than far
/// ones, and that is what makes a flat photo look 3D.
///
/// Many photos carry their own depth: Portrait photos, and most photos of people and pets from
/// newer iPhones. For all others it is worked out from what stands in the picture: the subject is
/// as near as the ground it stands on, and the ground gets nearer toward the bottom.
struct Relief: Equatable, Sendable {
    /// The grid the maps are made of. The part of a photo a frame shows is 9:16, so its cells are square.
    static let columns = 72, rows = 128

    /// How near each place is, row by row from the top: 0 is as far as the photo goes, 1 the
    /// nearest. `back` is the background, also where the subject hides it, `front` the subject.
    private(set) var back: [Float]
    private(set) var front: [Float]
    /// The background again, without anything steep: a camera that zooms moves things far.
    private(set) var calm: [Float]
    /// How near the subject is. It holds still, and everything else moves around it.
    private(set) var pivot: Float

    /// - Parameters:
    ///   - parts: which subject each cell belongs to, from 1; 0 is the background.
    ///   - depth: the photo's own depth, for the same part of the photo.
    init(parts: [UInt8], depth: PhotoDepth?) {
        let subjects = Subject.all(in: parts)
        let main = subjects.max { $0.weight < $1.weight }
        if let depth {
            let near = depth.grid()
            // The outline of the depth is less exact than the subject's own, so a little more is left out.
            let hidden = Self.grown(parts.map { $0 > 0 }, by: 2), inside = Self.grown(parts.map { $0 == 0 }, by: 1).map { !$0 }
            back = Self.softened(Self.filled(near, holes: hidden), subjects.isEmpty ? 2.6 : 2)
            front = subjects.isEmpty ? back : Self.softened(Self.spread(near, from: inside.contains(true) ? inside : parts.map { $0 > 0 }), 1.2)
            calm = Self.softened(back, 8)
            let own = near.indices.filter { cell in main.map { parts[cell] == $0.label } ?? Self.isMiddle(cell) }.map { near[$0] }.sorted()
            pivot = own.isEmpty ? 0.5 : own[own.count / 2]
            return
        }
        // Eye level: far things meet there. A standing subject's own eyes are near it.
        let stands = main.map { $0.bottom < 0.96 } ?? false
        let level: Float = main.map { stands ? min(max($0.top + 0.12 * ($0.bottom - $0.top), 0.34), $0.bottom - 0.1) : 0.5 } ?? 0.5
        // Without feet in the picture there may be no ground to see, just a wall.
        let slope: Float = main == nil || stands ? 1 : 0.45
        func ground(_ y: Float) -> Float {
            // Straight down to the nearest edge, with a soft start.
            let past = (y - level) / (1 - level), soft: Float = 0.07
            return past <= -soft ? 0 : past < soft ? (past + soft) * (past + soft) / (4 * soft) : past
        }
        back = (0..<Self.rows).flatMap { row in [Float](repeating: slope * ground((Float(row) + 0.5) / Float(Self.rows)), count: Self.columns) }
        // As near as the ground at its feet. What hangs in the air is somewhere in between.
        func nearness(_ subject: Subject) -> Float { subject.bottom >= 0.96 ? 1 : subject.bottom < level + 0.04 ? 0.45 : max(0.12, ground(subject.bottom)) }
        let known = Dictionary(uniqueKeysWithValues: subjects.map { ($0.label, nearness($0)) })
        // Nobody is flat: the middle is nearer than the outline, the more the larger someone is in the picture.
        let inside = Self.spread(parts.map { _ in 0 }, from: parts.map { $0 == 0 }, adding: 1), most = max(1, inside.max() ?? 1)
        let roundness = min(0.18, 0.5 * most / Float(Self.columns))
        let body = inside.map { let rim = 1 - $0 / most; return roundness * ((1 - rim * rim).squareRoot() - 0.6) }
        front = subjects.isEmpty ? back : Self.softened(Self.spread(parts.indices.map { (known[parts[$0]] ?? 0) + body[$0] }, from: parts.map { $0 > 0 }), 1.4)
        calm = back
        pivot = main.map(nearness) ?? 0.4
    }

    /// The middle of the picture, which stands in for the subject when none is found.
    private static func isMiddle(_ cell: Int) -> Bool {
        abs(Double(cell % columns) / Double(columns) - 0.5) < 0.16 && abs(Double(cell / columns) / Double(rows) - 0.5) < 0.12
    }

    // MARK: The camera

    /// Where the camera went: shares of the photo's width and height, and how much closer it came.
    struct Camera: Equatable, Sendable {
        var x = 0.0, y = 0.0, push = 0.0
        /// The point it closes in on, in shares of the photo.
        var toward = CGPoint(x: 0.5, y: 0.5)
        /// Whatever is in front of the subject holds still with it.
        var onlyBehind = false
    }

    /// For every cell of the picture this camera sees, how far away in the photo its content is.
    struct Bend: Equatable, Sendable {
        var shifts: [SIMD2<Float>]
    }

    /// `front` for the subject, otherwise the background.
    func bend(front isFront: Bool, _ camera: Camera) -> Bend {
        let near = isFront ? front : camera.onlyBehind ? calm : back
        let slide = SIMD2(Float(camera.x), Float(camera.y)), push = Float(camera.push)
        let toward = SIMD2(Float(camera.toward.x), Float(camera.toward.y)), nearest: Float = camera.onlyBehind ? 0 : 1
        var shifts = [SIMD2<Float>](repeating: .zero, count: near.count)
        near.withUnsafeBufferPointer { near in
            for row in 0..<Self.rows {
                for column in 0..<Self.columns {
                    let here = SIMD2((Float(column) + 0.5) / Float(Self.columns), (Float(row) + 0.5) / Float(Self.rows))
                    // What is seen here moved by its own nearness, so its place is found step by step.
                    var from = here
                    for _ in 0..<7 {
                        let more = min(Self.value(near, at: from) - pivot, nearest)
                        let next = (here - more * (slide - toward * push)) / (1 + more * push), step = next - from
                        from = next
                        if abs(step.x) + abs(step.y) < 0.00002 { break }
                    }
                    shifts[row * Self.columns + column] = from - here
                }
            }
        }
        return Bend(shifts: shifts)
    }

    /// The least zoom about the middle that keeps the photo's edges out of the frame while the camera goes up to this far.
    func cover(x: Double, y: Double = 0, push: Double = 0) -> Double {
        let sides = (0..<Self.rows).flatMap { [back[$0 * Self.columns], back[($0 + 1) * Self.columns - 1]] }, ends = back.prefix(Self.columns) + back.suffix(Self.columns)
        func most(_ values: some Sequence<Float>) -> Double { Double(values.map { abs($0 - pivot) }.max() ?? 0) }
        return 1 / max(0.5, 1 - max(2 * most(sides) * x, 2 * most(ends) * y) - 1.4 * max(most(sides), most(ends)) * push)
    }

    static func value(_ map: UnsafeBufferPointer<Float>, at place: SIMD2<Float>) -> Float {
        let x = min(max(place.x * Float(columns) - 0.5, 0), Float(columns - 1)), y = min(max(place.y * Float(rows) - 0.5, 0), Float(rows - 1))
        let left = min(Int(x), columns - 2), top = min(Int(y), rows - 2), across = x - Float(left), down = y - Float(top), at = top * columns + left
        let upper = map[at] + (map[at + 1] - map[at]) * across, lower = map[at + columns] + (map[at + columns + 1] - map[at + columns]) * across
        return upper + (lower - upper) * down
    }

    // MARK: Maps

    /// One person, pet or thing in front.
    private struct Subject {
        var label: UInt8, top: Float = 1, bottom: Float = 0, cells = 0, middle = 0.0
        /// Large, and near the middle of the picture.
        var weight: Double { Double(cells) * middle }

        static func all(in parts: [UInt8]) -> [Subject] {
            var found: [UInt8: Subject] = [:]
            for (cell, label) in parts.enumerated() where label > 0 {
                var one = found[label] ?? Subject(label: label)
                let y = Float(cell / Relief.columns), x = Double(cell % Relief.columns) / Double(Relief.columns)
                one.top = min(one.top, y / Float(Relief.rows)); one.bottom = max(one.bottom, (y + 1) / Float(Relief.rows))
                one.cells += 1; one.middle += (1.2 - abs(x - 0.5) - one.middle) / Double(one.cells)
                found[label] = one
            }
            return found.values.sorted { $0.label < $1.label }
        }
    }

    /// Cells next to a marked one are marked too, `by` times.
    private static func grown(_ marks: [Bool], by: Int) -> [Bool] {
        var out = marks
        for _ in 0..<by {
            let before = out
            for cell in before.indices where !before[cell] {
                let x = cell % columns, y = cell / columns
                out[cell] = (x > 0 && before[cell - 1]) || (x < columns - 1 && before[cell + 1]) || (y > 0 && before[cell - columns]) || (y < rows - 1 && before[cell + columns])
            }
        }
        return out
    }

    /// The background goes on behind the subject: from both sides, or from above and below where it spans the whole width.
    private static func filled(_ map: [Float], holes: [Bool]) -> [Float] {
        var out = map, empty: [Int] = []
        for y in 0..<rows {
            let row = y * columns
            guard let first = (0..<columns).first(where: { !holes[row + $0] }) else { empty.append(y); continue }
            var x = 0, left = map[row + first]
            while x < columns {
                if !holes[row + x] { left = map[row + x]; x += 1; continue }
                let end = (x..<columns).first { !holes[row + $0] } ?? columns
                let right = end < columns ? map[row + end] : left
                for hole in x..<end { out[row + hole] = left + (right - left) * Float(hole - x + 1) / Float(end - x + 1) }
                x = end
            }
        }
        guard empty.count < rows else { return [Float](repeating: 0, count: map.count) }
        let whole = Set(0..<rows).subtracting(empty)
        for y in empty {
            guard let from = whole.min(by: { abs($0 - y) < abs($1 - y) }) else { continue }
            for x in 0..<columns { out[y * columns + x] = out[from * columns + x] }
        }
        return out
    }

    /// The marked cells' values, carried on over all others from the nearest one, `adding` this much with every step.
    private static func spread(_ map: [Float], from marks: [Bool], adding: Float = 0) -> [Float] {
        var out = map, known = marks, edge = marks.indices.filter { marks[$0] }
        while !edge.isEmpty {
            var next: [Int] = []
            for cell in edge {
                let x = cell % columns, y = cell / columns
                for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1)] where (0..<columns).contains(x + dx) && (0..<rows).contains(y + dy) {
                    let other = (y + dy) * columns + x + dx
                    if !known[other] { known[other] = true; out[other] = out[cell] + adding; next.append(other) }
                }
            }
            edge = next
        }
        return out
    }

    /// A blur of `sigma` cells. Without sharp steps no line in the photo breaks or bends when it moves.
    private static func softened(_ map: [Float], _ sigma: Double) -> [Float] {
        let reach = Int((sigma * 2.6).rounded(.up)), raw = (-reach...reach).map { exp(-Double($0 * $0) / (2 * sigma * sigma)) }, sum = raw.reduce(0, +)
        let share = raw.map { Float($0 / sum) }
        var across = map, out = map
        for y in 0..<rows { for x in 0..<columns {
            var total: Float = 0
            for k in -reach...reach { total += share[k + reach] * map[y * columns + min(max(x + k, 0), columns - 1)] }
            across[y * columns + x] = total
        } }
        for y in 0..<rows { for x in 0..<columns {
            var total: Float = 0
            for k in -reach...reach { total += share[k + reach] * across[min(max(y + k, 0), rows - 1) * columns + x] }
            out[y * columns + x] = total
        } }
        return out
    }
}

// MARK: - Drawing it on the processor

/// The pixels of a photo's layers. Read when the processor first draws one, and then kept: the
/// graphics chip has its own copy.
final class LayerPixels: @unchecked Sendable {
    /// Blue, green, red and opacity, with the opacity already in the colors, y down.
    final class Pixels: @unchecked Sendable {
        let width: Int, height: Int
        fileprivate let values: UnsafeMutableBufferPointer<SIMD4<UInt8>>

        fileprivate init?(_ image: CGImage) {
            (width, height) = (image.width, image.height)
            values = .allocate(capacity: width * height)
            guard let context = CGContext(data: values.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return nil }
            context.setBlendMode(.copy)
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }

        deinit { values.deallocate() }
    }

    private let lock = NSLock()
    private var kept: [PhotoLayer: Pixels] = [:]

    func of(_ layer: PhotoLayer, _ image: CGImage) -> Pixels? {
        lock.withLock {
            if let made = kept[layer] { return made }
            kept[layer] = Pixels(image)
            return kept[layer]
        }
    }
}

extension Relief.Bend {
    /// `photo` with its parts moved apart: `area` of the frame, in whole pixels. `back` leads from
    /// a pixel of the frame to one of the photo. The same picture as `GPUFrameRenderer`'s shader makes.
    func drawn(_ photo: LayerPixels.Pixels, _ back: CGAffineTransform, area: CGRect) -> CGImage? {
        let width = Int(area.width), height = Int(area.height)
        guard width > 0, height > 0, let out = malloc(width * height * 4) else { return nil }
        let job = Job(photo: photo, shifts: shifts, out: out.assumingMemoryBound(to: SIMD4<UInt8>.self), width: width,
                      back: CGAffineTransform(translationX: area.minX, y: area.minY).concatenating(back))
        let bands = 8
        DispatchQueue.concurrentPerform(iterations: bands) { job.draw(rows: height * $0 / bands..<height * ($0 + 1) / bands) }
        guard let provider = CGDataProvider(dataInfo: nil, data: out, size: width * height * 4, releaseData: { _, data, _ in free(UnsafeMutableRawPointer(mutating: data)) })
        else { free(out); return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Where in the frame `part` (in shares of the photo) can be seen, in whole pixels.
    func area(of part: CGRect, photoRect: CGRect, _ transform: CGAffineTransform, frame: CGSize) -> CGRect {
        let most = shifts.reduce(SIMD2<Float>.zero) { simd_max($0, simd_abs($1)) } + 0.01
        let near = part.insetBy(dx: -CGFloat(most.x), dy: -CGFloat(most.y))
        let rect = CGRect(x: photoRect.minX + near.minX * photoRect.width, y: photoRect.minY + near.minY * photoRect.height,
                          width: near.width * photoRect.width, height: near.height * photoRect.height)
        let seen = rect.applying(transform).integral.intersection(CGRect(origin: .zero, size: frame))
        return seen.isNull ? .zero : seen
    }

    /// Each band of rows is drawn on its own, and only writes to its own part of `out`.
    private struct Job: @unchecked Sendable {
        let photo: LayerPixels.Pixels, shifts: [SIMD2<Float>], out: UnsafeMutablePointer<SIMD4<UInt8>>, width: Int
        let across: SIMD2<Float>, down: SIMD2<Float>, start: SIMD2<Float>
        /// Pixels of the photo under one of the frame, per side: every one of them has to count.
        let samples: Int

        init(photo: LayerPixels.Pixels, shifts: [SIMD2<Float>], out: UnsafeMutablePointer<SIMD4<UInt8>>, width: Int, back: CGAffineTransform) {
            (self.photo, self.shifts, self.out, self.width) = (photo, shifts, out, width)
            across = SIMD2(Float(back.a), Float(back.b)); down = SIMD2(Float(back.c), Float(back.d)); start = SIMD2(Float(back.tx), Float(back.ty))
            samples = Int(min(max((max(hypot(back.a, back.b), hypot(back.c, back.d)) - 0.02).rounded(.up), 1), 8))
        }

        func draw(rows: Range<Int>) {
            let size = SIMD2(Float(photo.width), Float(photo.height)), last = size - 1, line = photo.width, bottom = photo.height - 1
            let columns = Relief.columns, grid = SIMD2(Float(Relief.columns), Float(Relief.rows)), end = grid - 1, cells = grid / size
            let share = 1 / Float(samples), all = share * share, zero = SIMD2<Float>.zero
            // The places inside one pixel, as steps in the photo.
            let parts = (0..<samples * samples).map { across * ((Float($0 % samples) + 0.5) * share - 0.5) + down * ((Float($0 / samples) + 0.5) * share - 0.5) }
            guard let pixels = photo.values.baseAddress else { return }
            shifts.withUnsafeBufferPointer { shifts in
                parts.withUnsafeBufferPointer { parts in
                    for y in rows {
                        let row = start + down * (Float(y) + 0.5)
                        for x in 0..<width {
                            let middle = row + across * (Float(x) + 0.5)
                            // How far away the content of this place is: between the four cells around it.
                            let cell = simd_clamp(middle * cells - 0.5, zero, end)
                            let left = min(Int(cell.x), columns - 2), top = min(Int(cell.y), Relief.rows - 2), first = top &* columns &+ left
                            let above = simd_mix(shifts[first], shifts[first &+ 1], SIMD2(repeating: cell.x - Float(left)))
                            let below = simd_mix(shifts[first &+ columns], shifts[first &+ columns &+ 1], SIMD2(repeating: cell.x - Float(left)))
                            let from = middle + simd_mix(above, below, SIMD2(repeating: cell.y - Float(top))) * size - 0.5
                            var sum = SIMD4<Float>.zero
                            for part in parts {
                                let at = simd_clamp(from + part, zero, last)
                                // Between two pixels it eases from one to the other, as CoreGraphics does.
                                let column0 = Int(at.x), row0 = Int(at.y)
                                let on = SIMD2(at.x - Float(column0), at.y - Float(row0)), mix = on * on * (3 - 2 * on)
                                let place = pixels + (row0 &* line &+ column0), right = column0 &+ 1 < line ? 1 : 0, next = row0 < bottom ? line : 0
                                let upper = simd_mix(simd_float(place[0]), simd_float(place[right]), SIMD4(repeating: mix.x))
                                let lower = simd_mix(simd_float(place[next]), simd_float(place[next &+ right]), SIMD4(repeating: mix.x))
                                sum += simd_mix(upper, lower, SIMD4(repeating: mix.y))
                            }
                            out[y &* width &+ x] = simd_uchar(sum * all + 0.5)
                        }
                    }
                }
            }
        }
    }
}

/// The depth a photo carries: 0 = the background, 1 = what's closest. Upright, row by row from the top.
struct PhotoDepth: Equatable, Sendable {
    let width: Int
    let height: Int
    private(set) var values: [Float]

    /// Nothing a camera can measure is closer than 10 cm (1 / meters).
    private static let closest: Float = 10
    /// The least difference between near and far that counts as depth (1 / meters),
    /// about the one between 3 and 5 meters.
    private static let leastSpan: Float = 0.15

    /// `raw` holds one value per pixel: nearness (1 / meters), or meters. Nil for a photo with hardly any depth.
    init?(raw: [Float], width: Int, height: Int, inMeters: Bool) {
        guard width > 8, height > 8, raw.count == width * height else { return nil }
        self.width = width
        self.height = height
        values = raw.map { value in
            let near = inMeters ? (value > 0 ? 1 / value : .nan) : value
            return near.isFinite && near < Self.closest ? near : .nan
        }
        fillHoles()
        guard stretch() else { return nil }
    }

    private init(width: Int, height: Int, values: [Float]) { (self.width, self.height, self.values) = (width, height, values) }

    /// The depth in a photo file. Nil when it has none, or none that fits the picture.
    static func read(_ data: Data) -> PhotoDepth? {
        guard let depth = CIImage(data: data, options: [.auxiliaryDisparity: true, .applyOrientationProperty: true]),
              let photo = CIImage(data: data, options: [.applyOrientationProperty: true]), photo.extent.height > 0, depth.extent.height > 0,
              abs(depth.extent.width / depth.extent.height / (photo.extent.width / photo.extent.height) - 1) < 0.03
        else { return nil }
        // Some photos (LiDAR) store meters, and Core Image hands those over as they are.
        let inMeters = [kCVPixelFormatType_DepthFloat16, kCVPixelFormatType_DepthFloat32].contains(depth.depthData?.depthDataType ?? 0)
        let area = depth.extent.integral, width = Int(area.width), height = Int(area.height)
        var raw = [Float](repeating: 0, count: width * height)
        CIContext(options: [.cacheIntermediates: false]).render(depth, toBitmap: &raw, rowBytes: width * 4, bounds: area, format: .Rf, colorSpace: nil)
        return PhotoDepth(raw: raw, width: width, height: height, inMeters: inMeters)
    }

    /// The part of it inside `part`, in shares of the photo, y down.
    func cropped(to part: CGRect) -> PhotoDepth {
        let left = min(max(Int((part.minX * Double(width)).rounded()), 0), width - 1), top = min(max(Int((part.minY * Double(height)).rounded()), 0), height - 1)
        let across = min(max(Int((part.width * Double(width)).rounded()), 1), width - left), down = min(max(Int((part.height * Double(height)).rounded()), 1), height - top)
        guard across < width || down < height else { return self }
        return PhotoDepth(width: across, height: down, values: (top..<top + down).flatMap { values[($0 * width + left)..<($0 * width + left + across)] })
    }

    /// The same depth with at most this many places per side. A `Relief` has fewer still, and a set would keep millions of them for ten photos.
    func reduced(to most: Int = 256) -> PhotoDepth {
        let step = (max(width, height) + most - 1) / most, across = width / max(1, step), down = height / max(1, step)
        guard step > 1, across > 8, down > 8 else { return self }
        return PhotoDepth(width: across, height: down, values: (0..<down).flatMap { row in
            (0..<across).map { column in
                var sum: Float = 0
                for y in row * step..<(row + 1) * step { for x in column * step..<(column + 1) * step { sum += values[y * width + x] } }
                return sum / Float(step * step)
            }
        })
    }

    /// The mean of what falls into each cell of a `Relief`.
    func grid() -> [Float] {
        let columns = Relief.columns, rows = Relief.rows
        var out = [Float](repeating: 0, count: columns * rows)
        for row in 0..<rows {
            let top = row * height / rows, bottom = max(top + 1, (row + 1) * height / rows)
            for column in 0..<columns {
                let left = column * width / columns, right = max(left + 1, (column + 1) * width / columns)
                var sum: Float = 0
                for y in top..<bottom { for x in left..<right { sum += values[y * width + x] } }
                out[row * columns + column] = sum / Float((bottom - top) * (right - left))
            }
        }
        return out
    }

    /// Depth cameras leave holes, mostly beside something close, where one of their eyes
    /// can't see the background. So a hole gets the farther one of its two neighbors.
    private mutating func fillHoles() {
        var empty: [Int] = []
        for y in 0..<height {
            let row = y * width
            guard let first = (0..<width).first(where: { !values[row + $0].isNaN }) else {
                empty.append(y)
                continue
            }
            var left = values[row + first], x = 0
            while x < width {
                if !values[row + x].isNaN { left = values[row + x]; x += 1; continue }
                let end = (x..<width).first { !values[row + $0].isNaN } ?? width
                let fill = end < width ? min(left, values[row + end]) : left
                for hole in x..<end { values[row + hole] = fill }
                x = end
            }
        }
        guard empty.count < height else {
            values = Array(repeating: 0, count: values.count)
            return
        }
        let full = Set(0..<height).subtracting(empty)
        for y in empty {
            guard let from = full.min(by: { abs($0 - y) < abs($1 - y) }) else { continue }
            for x in 0..<width { values[y * width + x] = values[from * width + x] }
        }
    }

    /// Spreads the depth over 0...1. The closest and farthest 2% don't count, so one odd
    /// spot, or a finger in the corner, can't press everything else flat. The curve pulls
    /// the layers of the background apart, which are close together in nearness.
    private mutating func stretch() -> Bool {
        var sample: [Float] = []
        for y in stride(from: height / 32, to: height - height / 32, by: 3) {
            for x in stride(from: width / 32, to: width - width / 32, by: 3) { sample.append(values[y * width + x]) }
        }
        guard !sample.isEmpty else { return false }
        sample.sort()
        let low = sample[sample.count / 50], high = sample[sample.count - 1 - sample.count / 50], span = high - low
        guard span >= Self.leastSpan else { return false }
        values = values.map { pow(min(max(($0 - low) / span, 0), 1), 0.7) }
        return true
    }
}
