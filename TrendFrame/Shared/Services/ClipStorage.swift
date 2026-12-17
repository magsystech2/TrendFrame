import Foundation

/// Where generated videos and thumbnails live: `Documents/Clips/`.
/// Every file in there belongs to a `Clip`; renders in progress live in `tmp/` until done.
///
/// A clip owns up to three files (`Clip.allFileNames`): its clean master `<id>-master.mp4`,
/// the finished video `<id>-<hex8>.mp4` (the master itself when nothing is applied) and the
/// thumbnail `<id>-<hex8>.jpg`. Clips made before finishing existed own `<id>.mp4` and
/// `<id>.jpg`.
enum ClipStorage {
    static var directory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Clips", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    static func url(for fileName: String) -> URL {
        directory.appendingPathComponent(fileName)
    }

    /// Scratch location for a render in progress.
    static func temporaryURL(for fileName: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(partialPrefix + fileName)
    }

    /// Moves a finished render from `tmp/` into the library.
    static func moveIntoLibrary(_ partialURL: URL, as fileName: String) throws {
        let destination = url(for: fileName)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: partialURL, to: destination)
    }

    /// Fresh names for a finished video and its thumbnail: `<stem>-<hex8>.mp4` and `.jpg`, with
    /// the same 8 random hex digits, never in use in the library. A new file under a new name
    /// means no player, QuickLook preview or share sheet can show a cached copy of the old one.
    static func newFinishedNames(stem: String) -> (video: String, thumbnail: String) {
        while true {
            let hex = String(format: "%08x", UInt32.random(in: .min ... .max))
            let names = (video: "\(stem)-\(hex).mp4", thumbnail: "\(stem)-\(hex).jpg")
            let fileManager = FileManager.default
            if !fileManager.fileExists(atPath: url(for: names.video).path),
               !fileManager.fileExists(atPath: url(for: names.thumbnail).path) {
                return names
            }
        }
    }

    static func remove(_ fileNames: String...) {
        remove(fileNames)
    }

    /// Removes library files, e.g. a clip's `allFileNames`. Names that don't exist are skipped.
    static func remove(_ names: [String]) {
        for name in names {
            try? FileManager.default.removeItem(at: url(for: name))
        }
    }

    static func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Deletes library files that no clip refers to, plus leftover partial renders
    /// (e.g. from an app that was killed mid-generation). Run once at launch, with every
    /// clip's `allFileNames`: anything else in the library, a master included, is deleted.
    static func removeOrphans(keeping referenced: Set<String>) {
        let fileManager = FileManager.default
        if let names = try? fileManager.contentsOfDirectory(atPath: directory.path) {
            for name in names where !name.hasPrefix(".") && !referenced.contains(name) {
                try? fileManager.removeItem(at: url(for: name))
            }
        }
        let tmp = fileManager.temporaryDirectory
        if let names = try? fileManager.contentsOfDirectory(atPath: tmp.path) {
            for name in names where name.hasPrefix(partialPrefix) {
                try? fileManager.removeItem(at: tmp.appendingPathComponent(name))
            }
        }
    }

    private static let partialPrefix = "partial-render-"
}
