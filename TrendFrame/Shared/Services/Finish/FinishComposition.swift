import AVFoundation
import CoreGraphics
import CoreImage
import Foundation

// MARK: - The master

/// What the finish needs to know about a master's video track, read once when a job, a still or
/// the editor opens it.
///
/// Any master works, whether the mock rendered it or a cloud model made it: any size, any frame
/// rate, with or without sound. The frame count N and the frame rate come from the track itself,
/// never from the template, so nothing assumes 30 fps or 150, 180 or 210 frames. Text animations
/// run in seconds and looks are seeded by the frame index, so every rate gets the same finish.
struct MasterInfo: Sendable {
    /// The frame as it is shown (the track's preferred transform applied), in pixels.
    let naturalSize: CGSize
    /// Frames per second, from the track's shortest frame duration: 24, 25, 29.97 or 30.
    let fps: Double
    /// One frame. It is also the composition's frame duration, so a master is never resampled.
    let frameDuration: CMTime
    /// N: round(duration × fps), at least 1.
    let frameCount: Int
    /// Whether the master has a sound track. The export copies it through untouched.
    let hasAudio: Bool

    /// Reads the master's first video track, and whether it has sound.
    static func load(_ asset: AVAsset) async throws -> MasterInfo {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw FinishError.readFailed("the file has no video track")
        }
        let (size, transform, minFrameDuration, nominalRate, timeRange) = try await track.load(
            .naturalSize, .preferredTransform, .minFrameDuration, .nominalFrameRate, .timeRange)
        let hasAudio = !(try await asset.loadTracks(withMediaType: .audio)).isEmpty

        // Upright, as the composition hands the frames to the finish.
        let shown = CGRect(origin: .zero, size: size).applying(transform)
        let natural = CGSize(width: abs(shown.width).rounded(), height: abs(shown.height).rounded())
        // One frame: the shortest frame duration, else the nominal rate, else 30 fps. A 90 kHz
        // timescale holds 24, 25, 29.97 and 30 fps exactly.
        var frame = minFrameDuration
        if !(frame.isNumeric && frame.seconds > 0) {
            frame = nominalRate > 0
                ? CMTime(seconds: 1 / Double(nominalRate), preferredTimescale: 90_000)
                : CMTime(value: 1, timescale: 30)
        }
        let fps = 1 / frame.seconds
        let seconds = timeRange.duration.isNumeric ? timeRange.duration.seconds : 0
        return MasterInfo(naturalSize: natural, fps: fps, frameDuration: frame,
                          frameCount: max(1, Int((seconds * fps).rounded())), hasAudio: hasAudio)
    }

    /// The index i in 0..<N of the frame shown at `time`: round(t × fps), clamped. The
    /// composition handler and every still derive i this way, so the preview, the export and
    /// the thumbnails seed the look and time the text identically.
    func frameIndex(at time: CMTime) -> Int {
        guard time.isNumeric else { return 0 }
        let index = (time.seconds * fps).rounded()
        // Compared as a Double first, so no time can overflow the conversion.
        guard index > 0 else { return 0 }
        return index >= Double(frameCount - 1) ? frameCount - 1 : Int(index)
    }

    /// When frame `i` is shown: i × the frame duration.
    func time(ofFrame i: Int) -> CMTime {
        CMTimeMultiply(frameDuration, multiplier: Int32(clamping: min(max(i, 0), frameCount - 1)))
    }

    /// T, the loop's length in seconds: N / fps.
    var seconds: Double { Double(frameCount) / fps }
}

// MARK: - The composition

/// The one `AVVideoComposition` every finish is shown and saved through: the editor preview and
/// pending cards (`AVPlayerItem.videoComposition`), the export
/// (`AVAssetReaderVideoCompositionOutput`) and the thumbnails, look cards and readability
/// samples (`AVAssetImageGenerator`). Its handler is `FinishRenderer.image(source:frame:)`
/// rendered with `FinishContext.shared`, so all of them draw the same frame the same way.
enum FinishComposition {
    /// BT.709 primaries, transfer function and matrix, as AVFoundation settings: the
    /// `AVVideoColorPropertiesKey` of the export's reader output and writer, and of
    /// `VideoRenderer`'s writer, so masters are tagged too. Untagged, an export came out
    /// 8/255 brighter than its preview; tagged, the two agree within 0.2/255.
    static let bt709ColorProperties: [String: Any] = [
        AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
    ]

    /// The finished file's size: the master's own when it is a 9:16 frame at least 1080 wide
    /// (every mock master, 1080p or 4K), so nothing is resampled. A full-size 16:9 master, from a
    /// design made wide, keeps its size too. Anything else, such as a
    /// provider's 720×1280 or a frame of another shape, is aspect-filled into 1080×1920, the
    /// smallest plan size (`Conform.fill`), so a finished file is always a full-size 9:16 video.
    static func exportRenderSize(for master: MasterInfo) -> CGSize {
        let size = master.naturalSize
        let isVertical916 = size.height > 0 && abs(size.width / size.height - 9.0 / 16.0) <= 0.01
        if size.height >= 1080, isWide(size) { return size }
        return isVertical916 && size.width >= 1080 ? size : CGSize(width: 1080, height: 1920)
    }

    static func isWide(_ size: CGSize) -> Bool { size.height > 0 && abs(size.width / size.height - 16.0 / 9.0) <= 0.02 }

    /// The live preview's size (the editor, and a card whose finish is rendering): the export's
    /// size, scaled down to fit 1080×1920. A 4K master previews at 0.5×. Every look and text
    /// parameter is relative to the frame, so it is the same picture with fewer pixels.
    static func previewRenderSize(for master: MasterInfo) -> CGSize {
        let size = exportRenderSize(for: master)
        let scale = min(1, 1080 / min(size.width, size.height), 1920 / max(size.width, size.height))
        guard scale < 1 else { return size }
        return CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }

    /// The composition for `asset` at `renderSize`. The handler asks `renderer` for the current
    /// renderer on every frame, so the editor can swap in a new draft (`FinishRendererBox`) and
    /// the next frame shows it. The frame duration is the master's own, and the output is tagged
    /// BT.709.
    static func make(asset: AVAsset, master: MasterInfo, renderSize: CGSize,
                     renderer: @escaping @Sendable () -> FinishRenderer) async throws -> AVMutableVideoComposition {
        let composition = try await AVMutableVideoComposition.videoComposition(
            with: asset,
            applyingCIFiltersWithHandler: { request in
                let frame = master.frameIndex(at: request.compositionTime)
                request.finish(with: renderer().image(source: request.sourceImage, frame: frame),
                               context: FinishContext.shared)
            })
        composition.renderSize = renderSize
        composition.frameDuration = master.frameDuration
        composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        return composition
    }
}
