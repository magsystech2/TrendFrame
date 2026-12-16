import Foundation

/// Where generated videos and thumbnails live: `Documents/Clips/`.
/// Every file in there belongs to a `Clip`; renders in progress live in `tmp/` until done.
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

    static func remove(_ fileNames: String...) {
        for name in fileNames {
            try? FileManager.default.removeItem(at: url(for: name))
        }
    }

    static func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Deletes library files that no clip refers to, plus leftover partial renders
    /// (e.g. from an app that was killed mid-generation). Run once at launch.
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
