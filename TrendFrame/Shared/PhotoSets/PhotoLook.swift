import CoreGraphics
import CoreImage
import Foundation
import Vision

/// What can be done to one photo of a design. The same fixes the one-photo templates have.
enum PhotoLook: String, CaseIterable, Sendable {
    case restore, colorize, blackAndWhite, oldPhoto

    var title: String {
        switch self { case .restore: "Restore"; case .colorize: "Colorize"; case .blackAndWhite: "Black and white"; case .oldPhoto: "Old photo" }
    }
    var symbol: String {
        switch self { case .restore: "wand.and.stars"; case .colorize: "paintpalette"; case .blackAndWhite: "circle.lefthalf.filled"; case .oldPhoto: "photo.artframe" }
    }

    /// `looks` with this one switched. Color and the two gray looks take each other's place.
    func switched(in looks: Set<PhotoLook>) -> Set<PhotoLook> {
        guard !looks.contains(self) else { return looks.subtracting([self]) }
        let out: Set<PhotoLook> = switch self {
        case .restore: []
        case .colorize: [.blackAndWhite, .oldPhoto]
        case .blackAndWhite: [.colorize, .oldPhoto]
        case .oldPhoto: [.colorize, .blackAndWhite]
        }
        return looks.subtracting(out).union([self])
    }

    /// The photo with `looks`, and the ones that changed it: a clean photo has nothing to restore.
    static func apply(_ looks: Set<PhotoLook>, to photo: CGImage) async throws -> (image: CGImage, looks: Set<PhotoLook>) {
        var image = photo, done = looks
        if looks.contains(.restore) {
            switch try await PhotoFixer.shared.restore(image, analysis: await PhotoFixer.shared.analyze(image)) {
            case .restored(let fixed): image = fixed
            case .alreadyClean: done.remove(.restore)
            }
        }
        if looks.contains(.colorize) { image = try await PhotoFixer.shared.colorize(image) { _ in } }
        try Task.checkCancellation()
        guard let look: LookID = looks.contains(.oldPhoto) ? .oldPhoto : looks.contains(.blackAndWhite) ? .blackAndWhite : nil else { return (image, done) }
        let source = image
        let drawn = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            let size = CGSize(width: source.width, height: source.height), print = look == .oldPhoto ? context(source) : .none
            let out = LookRenderer.apply(look, to: CIImage(cgImage: source), frame: 0, frameCount: 1, renderSize: size, tuning: LookTuning(), print: print)
            defer { if look == .oldPhoto { OldPhotoLook.purge(renderSize: size) } }
            return FinishContext.shared.createCGImage(out, from: CGRect(origin: .zero, size: size), format: .RGBA8, colorSpace: FinishContext.sRGB, deferred: false)
        }.value
        guard let drawn else { throw PhotoFixError.restoreFailed }
        return (drawn, done)
    }

    /// Where Old photo's marks go: the faces, in the 9:16 print that covers this photo whatever its shape.
    private static func context(_ photo: CGImage) -> PrintContext {
        let size = CGSize(width: photo.width, height: photo.height), paper = OldPhotoLook.canonicalSize(for: size)
        let look = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: photo).perform([look])
        let faces = (look.results ?? []).map(\.boundingBox).sorted { $0.width * $0.height > $1.width * $1.height }.prefix(PrintContext.maxFaces).map { box in
            CGRect(x: (box.minX * size.width + (paper.width - size.width) / 2) / paper.width,
                   y: ((1 - box.maxY) * size.height + (paper.height - size.height) / 2) / paper.height,
                   width: box.width * size.width / paper.width, height: box.height * size.height / paper.height)
        }
        return PrintContext(faces: Array(faces), seed: PrintContext.seed(of: photo))
    }
}
