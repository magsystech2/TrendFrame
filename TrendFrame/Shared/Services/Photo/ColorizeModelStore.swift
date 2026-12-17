#if canImport(CoreML)
import CoreGraphics
import CoreML
import Foundation
#if os(iOS)
import os
#endif

/// Loads, shares and frees the Colorize model (addendum §C.3, with the lead's decision: the model
/// ships inside the app and works offline, so there is no download, no consent step and no
/// download state).
///
/// - **Where it comes from:** `DDColorTiny.mlmodelc` in the app bundle, which Xcode compiles from
///   the `.mlpackage` at build time. If only the `.mlpackage` (or `.mlmodel`) is bundled, it is
///   compiled on first use, once, into `Application Support/Models/` (excluded from backup) under
///   a key of the spec's name and version and a fingerprint of the model's files, and loaded from
///   there afterwards. Compiled copies of other versions are deleted.
/// - **No model:** `isAvailable` is false and the app hides Colorize.
/// - **Compute units:** the spec's (GPU for DDColor-tiny), or the CPU alone when less than 1.5 GB
///   is available; a GPU prediction that fails runs once more on the CPU.
/// - **Loading:** lazily on the first colorize, or ahead of time with `prewarm()` when a photo
///   that offers Colorize is shown. Concurrent callers share one load. The compute units come
///   from the spec; a load that fails is retried once on the CPU only, then reported as
///   `PhotoFixError.modelUnavailable`. A failed load isn't kept, so Try Again loads afresh.
/// - **Cancellation:** a caller cancelled while the model loads returns at once with
///   `CancellationError`. The load itself goes on, so the next colorize finds the model ready.
/// - **Releasing:** `release()` on a memory warning, when the app goes to the background, and
///   when the photo changes to a color photo (`photoChanged(offersColorize:)`).
///
/// Measured on an M3 Max with DDColor-tiny (a busy machine): compiling the package and the first
/// load took 0.5–0.65 s, later loads 2–80 ms; the first prediction after a load is slower than
/// the next (about 235 against 195–215 ms on the CPU). Device times are unmeasured (S11). A
/// marker file next to the compiled copies records the first load on this device, for
/// `ColorizeStatus.preparing(firstTime:)`.
actor ColorizeModelStore {
    /// Makes a colorizer. The app's loads the bundled Core ML model; tests inject their own.
    typealias Loader = @Sendable () async throws -> any ABColorizer

    /// The app's store, for the bundled `ColorizerSpec.ddcolorTiny`.
    static let shared = ColorizeModelStore()

    /// Whether the model is in the app. When it isn't, the app hides Colorize. Never changes.
    nonisolated let isAvailable: Bool

    private enum Source {
        case missing
        /// A Core ML model: `.mlmodelc`, or `.mlpackage` and `.mlmodel` to compile.
        case coreML(url: URL, spec: ColorizerSpec, cacheDirectory: URL)
        /// Any colorizer (tests), with an optional first-load marker.
        case custom(Loader, marker: URL?)
    }

    private let source: Source
    /// `<name>-<version>-<fingerprint>`, computed on first use (it reads the model's small files).
    private var key: String?

    private var colorizer: (any ABColorizer)?
    /// The load in flight. `id` tells a load that was released while it ran from the current one.
    private var loading: (id: Int, task: Task<any ABColorizer, Error>)?
    private var loadCount = 0

    /// The bundled model named `spec.name`, with compiled copies in `cacheDirectory` (default
    /// `Application Support/Models/`).
    init(bundle: Bundle = .main, spec: ColorizerSpec = .ddcolorTiny, cacheDirectory: URL? = nil) {
        self.init(modelURL: Self.locate(spec.name, in: bundle), spec: spec,
                  cacheDirectory: cacheDirectory ?? Self.defaultCacheDirectory)
    }

    /// The model at `modelURL` (`.mlmodelc`, `.mlpackage` or `.mlmodel`); nil means there is none.
    init(modelURL: URL?, spec: ColorizerSpec, cacheDirectory: URL) {
        if let modelURL {
            source = .coreML(url: modelURL, spec: spec, cacheDirectory: cacheDirectory)
            isAvailable = true
        } else {
            source = .missing
            isAvailable = false
        }
    }

    /// Any colorizer behind the store's sharing, cancellation and release (tests).
    init(loader: @escaping Loader, firstLoadMarker: URL? = nil) {
        source = .custom(loader, marker: firstLoadMarker)
        isAvailable = true
    }

    // MARK: - Using the model

    /// The loaded model, loading it first if needed; `status` then gets `.preparing(firstTime:)`.
    /// Throws `PhotoFixError.modelUnavailable` when there is no model or it doesn't load, and
    /// `CancellationError` at once when the caller is cancelled while the model loads.
    func colorizer(status: (@Sendable (ColorizeStatus) -> Void)? = nil) async throws -> any ABColorizer {
        if let colorizer { return colorizer }
        guard isAvailable else { throw PhotoFixError.modelUnavailable }
        try Task.checkCancellation()
        let load = loading ?? startLoad()
        status?(.preparing(firstTime: !hasLoadedBefore))
        return try await Self.value(of: load.task)
    }

    /// Whether the model is loaded and ready.
    var isLoaded: Bool { colorizer != nil }

    /// Loads the model ahead of the first tap. Call it from a `.utility` task when a photo that
    /// offers Colorize is shown: the load runs at the caller's priority. Does nothing when the
    /// model is missing or already loaded; a failure is reported by the next colorize.
    func prewarm() async {
        _ = try? await colorizer()
    }

    /// §C.3 for a newly shown photo: prewarm for one that offers Colorize (a black-and-white or
    /// toned photo, `PhotoAnalysis.offersColorize`), and free the model for a color photo.
    func photoChanged(offersColorize: Bool) async {
        if offersColorize { await prewarm() } else { release() }
    }

    /// Frees the model. A load in flight finishes and is dropped.
    func release() {
        colorizer = nil
        loading = nil
    }

    /// Frees the shared model, from anywhere (a memory warning, the app going to the background).
    nonisolated static func release() {
        Task { await shared.release() }
    }

    /// The whole of Colorize for `image` at its own size: the model (loaded if needed), the
    /// prediction and the recombination. `status` gets `.preparing(firstTime:)` when the model has
    /// to load, then `.running`. The work runs off the actor; it throws `PhotoFixError`,
    /// `CancellationError`, or the GPU's background refusal.
    nonisolated func colorize(_ image: CGImage, saturation: Double = 1,
                              status: @escaping @Sendable (ColorizeStatus) -> Void) async throws -> CGImage {
        let ab = try await predictAB(image, status: status)
        try Task.checkCancellation()
        return try ColorizePipeline.apply(ab, to: image, saturation: saturation)
    }

    /// The model's a*, b* for `image`, to keep per photo and recombine at any size with
    /// `ColorizePipeline.apply` (the preview and the full size share it, §C.1 step 7).
    nonisolated func predictAB(_ image: CGImage,
                               status: @escaping @Sendable (ColorizeStatus) -> Void) async throws -> ColorizeAB {
        let model = try await colorizer(status: status)
        try Task.checkCancellation()
        status(.running)
        return try await ColorizePipeline.predict(image, model: model)
    }

    // MARK: - Loading

    /// Marks the first load on this device: `<cache>/<key>.loaded`.
    private var firstLoadMarker: URL? {
        switch source {
        case .missing: nil
        case .custom(_, let marker): marker
        case .coreML(_, _, let cacheDirectory): cacheDirectory.appendingPathComponent(modelKey() + ".loaded")
        }
    }

    private var hasLoadedBefore: Bool {
        firstLoadMarker.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    private func modelKey() -> String {
        if let key { return key }
        guard case .coreML(let url, let spec, _) = source else { return "" }
        let made = "\(spec.name)-\(spec.version)-\(Self.fingerprint(of: url))"
        key = made
        return made
    }

    private func startLoad() -> (id: Int, task: Task<any ABColorizer, Error>) {
        loadCount += 1
        let id = loadCount
        let loader: Loader
        switch source {
        case .missing:
            loader = { throw PhotoFixError.modelUnavailable }
        case .custom(let custom, _):
            loader = custom
        case .coreML(let url, let spec, let cacheDirectory):
            let key = modelKey()
            loader = { try await Self.loadCoreML(url, spec: spec, key: key, cacheDirectory: cacheDirectory) }
        }
        // Detached, so a cancelled caller doesn't cancel the load the next caller needs, and the
        // load runs at the caller's priority (`.utility` for a prewarm) without holding the actor.
        let task = Task<any ABColorizer, Error>.detached(priority: Task.currentPriority) { try await loader() }
        loading = (id, task)
        Task { await self.finishLoad(id: id, task: task) }
        return (id, task)
    }

    /// Keeps a successful load unless it was released meanwhile; a failed one is forgotten, so
    /// Try Again loads afresh.
    private func finishLoad(id: Int, task: Task<any ABColorizer, Error>) async {
        let result = await task.result
        guard loading?.id == id else { return }
        loading = nil
        guard case .success(let loaded) = result else { return }
        colorizer = loaded
        if let marker = firstLoadMarker, !FileManager.default.fileExists(atPath: marker.path) {
            Self.makeCacheDirectory(marker.deletingLastPathComponent())
            FileManager.default.createFile(atPath: marker.path, contents: Data())
        }
    }

    /// `task`'s value, or `CancellationError` as soon as the calling task is cancelled (the task
    /// itself goes on).
    private static func value<T: Sendable>(of task: Task<T, Error>) async throws -> T {
        let gate = ResumeOnce<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                gate.arm(continuation)
                Task { gate.resume(with: await task.result) }
            }
        } onCancel: {
            gate.resume(with: .failure(CancellationError()))
        }
    }

    // MARK: - The Core ML model

    static var defaultCacheDirectory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("Models", isDirectory: true)
    }

    /// `<name>.mlmodelc` in `bundle`, else the uncompiled `<name>.mlpackage` or `<name>.mlmodel`.
    static func locate(_ name: String, in bundle: Bundle) -> URL? {
        bundle.url(forResource: name, withExtension: "mlmodelc")
            ?? bundle.url(forResource: name, withExtension: "mlpackage")
            ?? bundle.url(forResource: name, withExtension: "mlmodel")
    }

    /// Compiles if needed, loads with the spec's compute units, and once more on the CPU only.
    static func loadCoreML(_ url: URL, spec: ColorizerSpec, key: String, cacheDirectory: URL) async throws -> any ABColorizer {
        let compiled = url.pathExtension == "mlmodelc"
            ? url : try await compiledCopy(of: url, name: spec.name, key: key, in: cacheDirectory)
        let first = computeUnits(preferred: spec.mlComputeUnits, availableMemory: availableMemory())
        for units in first == .cpuOnly ? [MLComputeUnits.cpuOnly] : [first, .cpuOnly] {
            try Task.checkCancellation()
            let configuration = MLModelConfiguration()
            configuration.computeUnits = units
            guard let model = try? await MLModel.load(contentsOf: compiled, configuration: configuration) else { continue }
            // A model whose tensors don't fit fails the same on any compute unit.
            return try CoreMLColorizer(model: model, spec: spec, cpuFallbackURL: units == .cpuOnly ? nil : compiled)
        }
        // A compiled copy of ours that won't load may be damaged: the next try compiles afresh.
        if compiled != url { try? FileManager.default.removeItem(at: compiled) }
        throw PhotoFixError.modelUnavailable
    }

    /// The model needs about 1.2 GB on the GPU and 0.5 GB on the CPU (measured on a Mac).
    static let gpuMemoryNeeded = 1_500_000_000

    /// `preferred`, except that a GPU choice falls back to the CPU when less than 1.5 GB is
    /// available (nil: unknown, keep `preferred`).
    static func computeUnits(preferred: MLComputeUnits, availableMemory: Int?) -> MLComputeUnits {
        guard preferred != .cpuOnly, let availableMemory, availableMemory < gpuMemoryNeeded else { return preferred }
        return .cpuOnly
    }

    /// Bytes the app may still allocate before iOS ends it; nil where the system doesn't say.
    static func availableMemory() -> Int? {
        #if os(iOS)
        return Int(os_proc_available_memory())
        #else
        return nil
        #endif
    }

    /// The compiled copy of the model package at `url`, compiling it the first time.
    static func compiledCopy(of url: URL, name: String, key: String, in directory: URL) async throws -> URL {
        let fileManager = FileManager.default
        let target = directory.appendingPathComponent(key + ".mlmodelc", isDirectory: true)
        if fileManager.fileExists(atPath: target.path) { return target }
        do {
            let temporary = try await MLModel.compileModel(at: url)
            makeCacheDirectory(directory)
            try? fileManager.removeItem(at: target)
            try fileManager.moveItem(at: temporary, to: target)
        } catch {
            throw PhotoFixError.modelUnavailable
        }
        // Drop the compiled copies and first-load markers of other versions of this model.
        for old in (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        where old.hasPrefix(name + "-") && !old.hasPrefix(key + ".") && (old.hasSuffix(".mlmodelc") || old.hasSuffix(".loaded")) {
            try? fileManager.removeItem(at: directory.appendingPathComponent(old))
        }
        return target
    }

    /// Creates the cache directory, excluded from backup: everything in it can be made again.
    static func makeCacheDirectory(_ directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var excluded = directory
        try? excluded.setResourceValues(resourceValues)
    }

    /// A hash of the model's files: their relative paths, sizes and modification dates, and the
    /// contents of the small ones (the package manifest, the model spec and metadata), so a
    /// re-converted model never reuses an old compiled copy.
    static func fingerprint(of url: URL) -> String {
        let fileManager = FileManager.default
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325  // FNV-1a, 64-bit
        func mix(_ bytes: some Sequence<UInt8>) { for byte in bytes { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 } }
        var files: [URL] = []
        if let walker = fileManager.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let file as URL in walker where (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                files.append(file)
            }
        }
        if files.isEmpty { files = [url] }
        let root = url.standardizedFileURL.path
        for file in files.sorted(by: { $0.path < $1.path }) {
            let attributes = (try? fileManager.attributesOfItem(atPath: file.path)) ?? [:]
            let size = (attributes[.size] as? NSNumber)?.int64Value ?? -1
            let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
            mix(Array(file.standardizedFileURL.path.dropFirst(root.count).utf8))
            mix(withUnsafeBytes(of: size.littleEndian, Array.init))
            mix(withUnsafeBytes(of: modified.bitPattern.littleEndian, Array.init))
            if size >= 0, size <= 1 << 20, let contents = fileManager.contents(atPath: file.path) { mix(contents) }
        }
        return String(hash, radix: 16)
    }
}

/// Resumes a continuation once: with the first result, or with an error that arrives before the
/// continuation does.
private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var early: Result<T, Error>?
    private var finished = false

    func arm(_ continuation: CheckedContinuation<T, Error>) {
        lock.lock()
        if let early {
            finished = true
            lock.unlock()
            continuation.resume(with: early)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func resume(with result: Result<T, Error>) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        guard let continuation else {
            if early == nil { early = result }
            lock.unlock()
            return
        }
        finished = true
        self.continuation = nil
        lock.unlock()
        continuation.resume(with: result)
    }
}
#endif
