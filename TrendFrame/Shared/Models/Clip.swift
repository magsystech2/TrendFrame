import Foundation
import SwiftData

/// A generated video, persisted with SwiftData.
///
/// Only *file names* are stored, never absolute paths: the app container path changes
/// between installs (and between Simulator launches), so URLs are rebuilt on demand.
///
/// Every clip has a clean **master** (no look, no text, no watermark) that is never written
/// after it is made, and `videoFileName` names what the master looks like with the clip's
/// finish applied. Clips made before finishing existed have no separate master: their video
/// is their own master, which the four optional attributes below (nil on those rows) encode.
/// Adding them is a lightweight SwiftData migration, and so is `photoInfoData` after them.
@Model
final class Clip {
    @Attribute(.unique) var id: UUID
    var templateID: String
    var templateName: String
    /// A name of its own, such as "From this week" or one the user typed.
    var title: String?
    var createdAt: Date
    /// The file Share, Save and every player outside the editor use: the finished file, or the
    /// master when nothing is applied. It always names a file that exists, never one that is
    /// still rendering.
    var videoFileName: String
    var thumbnailFileName: String
    var duration: Double
    var pixelWidth: Int
    var pixelHeight: Int
    /// Whether `videoFileName` shows the watermark.
    var hasWatermark: Bool
    /// The clean master every finish starts from. nil on clips made before finishing existed:
    /// their `videoFileName` is their own master.
    var masterFileName: String?
    /// Whether the master itself shows the watermark (only pre-feature masters ever do).
    var masterHasWatermark: Bool?
    /// JSON `ClipFinish` that `videoFileName` shows. nil = identity (nothing applied).
    var finishData: Data?
    /// JSON `ClipFinish` the user committed that hasn't been rendered yet. nil = none.
    var pendingFinishData: Data?
    /// JSON `ClipPhotoInfo` (amendment P.5): the fixes baked into the photo, and the faces and seed
    /// that place Old photo's marks. nil = unknown, for clips made before it existed.
    var photoInfoData: Data?

    init(
        id: UUID = UUID(),
        templateID: String,
        templateName: String,
        title: String? = nil,
        createdAt: Date = .now,
        videoFileName: String,
        thumbnailFileName: String,
        duration: Double,
        pixelWidth: Int,
        pixelHeight: Int,
        hasWatermark: Bool,
        masterFileName: String? = nil,
        masterHasWatermark: Bool? = nil,
        finishData: Data? = nil,
        pendingFinishData: Data? = nil,
        photoInfoData: Data? = nil
    ) {
        self.id = id
        self.templateID = templateID
        self.templateName = templateName
        self.title = title
        self.createdAt = createdAt
        self.videoFileName = videoFileName
        self.thumbnailFileName = thumbnailFileName
        self.duration = duration
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.hasWatermark = hasWatermark
        self.masterFileName = masterFileName
        self.masterHasWatermark = masterHasWatermark
        self.finishData = finishData
        self.pendingFinishData = pendingFinishData
        self.photoInfoData = photoInfoData
    }

    var videoURL: URL { ClipStorage.url(for: videoFileName) }
    var thumbnailURL: URL { ClipStorage.url(for: thumbnailFileName) }

    var name: String { title ?? templateName }
    var isWide: Bool { pixelWidth > pixelHeight }
    var is4K: Bool { max(pixelWidth, pixelHeight) >= 3840 }
    var shapeLabel: String { isWide ? "16:9" : "9:16" }
    var resolutionLabel: String { is4K ? "4K" : "\(pixelWidth)×\(pixelHeight)" }
    var durationLabel: String { String(format: "0:%02d", Int(duration.rounded())) }
    var template: MotionTemplate? { TemplateCatalog.template(id: templateID) }

    // MARK: - Master and finish

    /// The master's file: its own, or for a clip made before finishing existed, its video.
    var effectiveMasterFileName: String { masterFileName ?? videoFileName }
    var masterURL: URL { ClipStorage.url(for: effectiveMasterFileName) }
    /// Whether the master has the watermark baked in. Only a pre-feature free clip's does, and
    /// then the finish never draws a second one (`drawsWatermark = !isPro && !masterIsWatermarked`).
    var masterIsWatermarked: Bool { masterFileName == nil ? hasWatermark : (masterHasWatermark ?? false) }
    /// What `videoFileName` shows. Unreadable data reads as identity, so the clip still plays.
    var finish: ClipFinish { ClipFinish.decode(finishData) ?? .identity }
    /// The finish the user committed that hasn't been rendered yet.
    var pendingFinish: ClipFinish? { ClipFinish.decode(pendingFinishData) }
    /// What the clip knows about its photo: the fixes baked in and the print context. Unreadable
    /// or missing data reads as `ClipPhotoInfo.unknown` (no fixes, `PrintContext.none`).
    var photoInfo: ClipPhotoInfo { ClipPhotoInfo.decode(photoInfoData) }
    /// Every library file this clip owns. The launch sweep keeps these; deletes remove them.
    /// Every file-deleting path goes through it, or a master would be lost.
    var allFileNames: Set<String> { Set([videoFileName, thumbnailFileName, masterFileName].compactMap { $0 }) }
}
