import Foundation
import SwiftData

/// A generated video, persisted with SwiftData.
///
/// Only *file names* are stored, never absolute paths: the app container path changes
/// between installs (and between Simulator launches), so URLs are rebuilt on demand.
@Model
final class Clip {
    @Attribute(.unique) var id: UUID
    var templateID: String
    var templateName: String
    var createdAt: Date
    var videoFileName: String
    var thumbnailFileName: String
    var duration: Double
    var pixelWidth: Int
    var pixelHeight: Int
    var hasWatermark: Bool

    init(
        id: UUID = UUID(),
        templateID: String,
        templateName: String,
        createdAt: Date = .now,
        videoFileName: String,
        thumbnailFileName: String,
        duration: Double,
        pixelWidth: Int,
        pixelHeight: Int,
        hasWatermark: Bool
    ) {
        self.id = id
        self.templateID = templateID
        self.templateName = templateName
        self.createdAt = createdAt
        self.videoFileName = videoFileName
        self.thumbnailFileName = thumbnailFileName
        self.duration = duration
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.hasWatermark = hasWatermark
    }

    var videoURL: URL { ClipStorage.url(for: videoFileName) }
    var thumbnailURL: URL { ClipStorage.url(for: thumbnailFileName) }

    var resolutionLabel: String { pixelHeight >= 3840 ? "4K" : "\(pixelWidth)×\(pixelHeight)" }
    var durationLabel: String { String(format: "0:%02d", Int(duration.rounded())) }
    var template: MotionTemplate? { TemplateCatalog.template(id: templateID) }
}
