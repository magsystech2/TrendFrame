import CoreGraphics
import Foundation
import Vision

// MARK: - Measuring a photo's PrintContext

extension PrintContext {
    /// The print context of `photo` as it will be animated (after Restore and Colorize), for the
    /// Old photo look (amendment P.4): its largest faces and a per-photo seed.
    ///
    /// Run it once per chosen photo, off the main thread, alongside `PhotoAnalysis` (Vision takes
    /// tens of milliseconds on a 12 MP photo), and store the result with the clip, so every later
    /// render of the clip draws the same marks.
    static func make(photo: CGImage) -> PrintContext {
        PrintContext(faces: faces(in: photo), seed: seed(of: photo))
    }

    /// The `maxFaces` largest faces Vision finds in `photo`, in the canonical 9:16 print at the
    /// base framing (normalized 0…1, y down): each face box goes from photo-normalized coordinates
    /// through `FrameComposer.photoRect(photoSize:in: 1080×1920)`, the automatic 9:16 crop. Sorted
    /// top to bottom, then left to right, so the same photo always gives the same list. Empty
    /// when Vision finds none or fails.
    static func faces(in photo: CGImage) -> [CGRect] {
        guard photo.width > 0, photo.height > 0 else { return [] }
        let request = VNDetectFaceRectanglesRequest()
        // A fixed revision: a context stored with a clip stays what this build measured.
        request.revision = VNDetectFaceRectanglesRequestRevision3
        let handler = VNImageRequestHandler(cgImage: photo, orientation: .up, options: [:])
        guard (try? handler.perform([request])) != nil, let found = request.results, !found.isEmpty else { return [] }

        let print = CGSize(width: 1080, height: 1920)
        let photoSize = CGSize(width: photo.width, height: photo.height)
        let crop = FrameComposer.photoRect(photoSize: photoSize, in: print)
        let boxes: [CGRect] = found.map { face in
            // Vision's box is normalized with y up; flip it to y down, then into the crop.
            let box = face.boundingBox
            return CGRect(x: (crop.minX + box.minX * crop.width) / print.width,
                          y: (crop.minY + (1 - box.maxY) * crop.height) / print.height,
                          width: box.width * crop.width / print.width,
                          height: box.height * crop.height / print.height)
        }
        // Faces wholly outside the crop never meet the print's marks.
        let visible = boxes.filter { $0.intersects(CGRect(x: 0, y: 0, width: 1, height: 1)) && $0.width > 0 && $0.height > 0 }
        let largest = visible.sorted { $0.width * $0.height > $1.width * $1.height }.prefix(maxFaces)
        return largest.sorted { ($0.minY, $0.minX, $0.width, $0.height) < ($1.minY, $1.minX, $1.width, $1.height) }
    }

    /// FNV-1a (32-bit) of an 8×8, 8-bit grayscale thumbnail of `photo`: stable for one photo,
    /// different across photos.
    static func seed(of photo: CGImage) -> UInt32 {
        var pixels = [UInt8](repeating: 0, count: 64)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 8,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(photo, in: CGRect(x: 0, y: 0, width: 8, height: 8))
            return true
        }
        guard drawn else { return 0 }
        var hash: UInt32 = 2_166_136_261
        for byte in pixels {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return hash
    }
}
