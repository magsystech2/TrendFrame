import AVFoundation
import Foundation
import Observation
import SwiftData
import UIKit

/// Applies finishes to saved clips: the edit path. Done in the editor, the Pro re-finish and
/// Try Again all end here. The app creates one (`TrendFrameApp`) and injects it with
/// `.environment(...)`; screens read it with `@Environment(FinishCoordinator.self)`.
///
/// Public API (main actor; everything else in this file is private):
/// - `commit(_:to:isPro:context:)`: the editor's Done, and the Pro re-finishes ("Remove
///   watermark", "Export again without watermark": commit `clip.pendingFinish ?? clip.finish`
///   with `isPro: true`). Saves the finish as pending, which survives a relaunch; replaces this
///   clip's job; queues the new job first; builds the card preview; announces "Saving your
///   video". When the file lands it announces "Your video is ready", so callers announce
///   neither. A missing master fails at once (`.failed`, the master-missing message).
/// - `retry(_:isPro:context:)`: Try Again on the failure banner (commits the pending finish
///   again).
/// - `discardPending(_:context:)`: Discard Edit on the failure banner. Stops the job and clears
///   `pendingFinishData`; the clip keeps its last good file.
/// - `cancel(clipID:)`: HistoryView and ClipDetailView, before they delete a clip and
///   `ClipStorage.remove(Array(clip.allFileNames))`.
/// - `cancelAll()`: Clear History, before its deletes.
/// - `resumePending(isPro:context:)`: RootView, once at launch right after the orphan sweep,
///   and on every `.active`. Queues each clip that has a pending finish and no job, and restarts
///   the jobs `suspendAll` stopped. Jobs that haven't started take the plan as it is now (a
///   purchase returns through `.active`). A failed job waits for Try Again or Discard Edit.
/// - `suspendAll()`: RootView on `.background`. The coordinator also calls it itself on
///   `UIApplication.didEnterBackgroundNotification`, the earliest word that the app is leaving.
/// - `states`, `state(for:)`: nil when nothing is pending; else `.queued`, `.running(0...1)`,
///   `.waitingForForeground` (stopped in the background, restarts on `.active`) or
///   `.failed(message)`.
/// - `pendingProgress(for:)`: the `pendingProgress` for `ShareRow` and `SaveToPhotosButton`
///   (0...1 while pending; nil when nothing is pending or the job failed, since the clip keeps
///   its last good file then).
/// - `failureMessage(for:)`: the banner's text when the job failed: "Not enough storage for
///   this video. Free up about N MB." for a full disk, else the error's description.
/// - `previewSource(for:)`: what the clip's card plays while its finish is pending:
///   `.composed(master:box:info:)`, the master through the pending finish at preview size, built
///   from the same finish and watermark flag as the export in flight. nil otherwise (and until
///   the preview is built, a few milliseconds after `commit`): play
///   `.file(clip.videoURL)`. The card swaps to the new file when this turns nil.
/// - `isMasterMissing(_:)`: true when the master is gone, or a job found it unreadable
///   (`FinishError.masterMissing`): disable the Edit row and show "The original video is
///   missing, so this clip can't be edited."
///
/// How a job runs (spec §8.2, §8.4):
/// - **One at a time, app-wide.** `commit` puts its job first in line; `resumePending` adds
///   jobs at the back, newest clip first.
/// - **Render.** Identity with no watermark: the master is the video, so only a thumbnail is
///   rendered. Anything else: `FinishExporter.exportVideo` (which checks storage first), then
///   `writeThumbnail`. Both write to `tmp/partial-render-…`, which the launch sweep removes.
/// - **Swap, on the main actor, transactional.** The master is never written. The new files
///   move into the library under fresh names (`<clip id>-<hex8>.mp4/.jpg`: a new URL defeats
///   AVPlayer, QuickLook and ShareLink caching); a clip made before finishing existed adopts
///   its video as its master; the clip points at the new files and the pending finish clears,
///   in one save; only then are the old files deleted. A crash between the move and the save
///   leaves unreferenced new files, and one after the save unreferenced old files: the launch
///   sweep removes either, and a finish still pending resumes.
/// - **Never in the background.** iOS refuses GPU work to apps in the background, and a refused
///   frame is no error the export sees: it would be saved black. So leaving the app cancels the
///   job (`suspendAll`) and the clip keeps its pending finish; any result from a job that was
///   running then is thrown away, and the job runs again from the start on return.
/// - **Late results are dropped.** A job whose clip was deleted, or whose pending finish was
///   replaced or discarded, deletes its files instead of landing.
///
/// It is SwiftData and UIKit glue, so the macOS test programs leave this file out.
@MainActor
@Observable
final class FinishCoordinator {
    /// Where a clip's pending finish is. A clip with nothing pending has no state.
    enum JobState: Equatable {
        /// In line behind another clip's job.
        case queued
        /// Rendering, 0...1.
        case running(Double)
        /// Stopped because the app left the foreground; it starts over on `.active`.
        case waitingForForeground
        /// The job failed with this message. The clip keeps its last good file, and its
        /// pending finish until Try Again or Discard Edit.
        case failed(String)
    }

    /// Every clip with a pending finish (or a failed one), by clip ID.
    private(set) var states: [UUID: JobState] = [:]

    /// The card preview of each queued, running or waiting job, once built.
    private var previews: [UUID: Preview] = [:]
    /// Clips whose master exists but couldn't be read by a job. It stays unreadable, so
    /// editing stays off for the session, as for a missing master.
    private var unreadableMasters: Set<UUID> = []

    /// The job of each clip that has one, by clip ID.
    @ObservationIgnored private var jobs: [UUID: Job] = [:]
    /// Clips whose job waits for its turn, first in line first.
    @ObservationIgnored private var queue: [UUID] = []
    /// The job rendering now. Cancelling a job forgets it here at once, so its result, if it
    /// still comes, is recognized as stale by its token.
    @ObservationIgnored private var running: Running? {
        didSet { StayAwake.set(running != nil, for: .finish) }
    }
    /// Between `suspendAll` and `resumePending`: no job may start.
    @ObservationIgnored private var isSuspended = false
    /// The preview build each clip waits for; an older build that finishes late is dropped.
    @ObservationIgnored private var previewTokens: [UUID: UUID] = [:]
    @ObservationIgnored private let observers = NotificationObservers()

    /// Test seam for the Catalyst harness's crash check (C7): called on the main actor with the
    /// clip ID and the library names of a finished job's files right after they moved into the
    /// library, before the clip is saved. nil in the app.
    @ObservationIgnored var didMoveFilesHook: ((UUID, [String]) -> Void)?

    init() {
        // The earliest word that the app is leaving the foreground. Stop the GPU work now,
        // ahead of the scene's `.background` phase, before iOS starts refusing it.
        observers.add(NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated { self.suspendAll() }
        })
    }

    // MARK: - Reading

    /// True while any edit is waiting or rendering.
    var isRendering: Bool { !jobs.isEmpty }

    func state(for clipID: UUID) -> JobState? {
        states[clipID]
    }

    /// 0...1 while the clip's finish is pending (0 while it waits), nil otherwise.
    func pendingProgress(for clipID: UUID) -> Double? {
        switch states[clipID] {
        case .queued?, .waitingForForeground?: 0
        case .running(let progress)?: progress
        case .failed?, nil: nil
        }
    }

    /// The failure banner's message, when the clip's job failed.
    func failureMessage(for clipID: UUID) -> String? {
        if case .failed(let message)? = states[clipID] { return message }
        return nil
    }

    /// The master through the pending finish, while the clip's finish is pending and its
    /// preview is built; nil means play the clip's file.
    func previewSource(for clip: Clip) -> PlaybackSource? {
        guard Self.isAlive(clip), let preview = previews[clip.id] else { return nil }
        return .composed(master: preview.master, box: preview.box, info: preview.info)
    }

    /// Whether the clip's master is gone or unreadable, so it can't be edited. A deleted clip
    /// reads false.
    func isMasterMissing(_ clip: Clip) -> Bool {
        guard Self.isAlive(clip) else { return false }
        return unreadableMasters.contains(clip.id) || !FileManager.default.fileExists(atPath: clip.masterURL.path)
    }

    // MARK: - Commands

    /// Renders `finish` over the clip's master in the background of the app, replacing any
    /// job the clip had. The watermark follows `isPro` and the master (§2.6).
    func commit(_ finish: ClipFinish, to clip: Clip, isPro: Bool, context: ModelContext) {
        guard Self.isAlive(clip) else { return }
        let clipID = clip.id
        // 1. Every finish starts from the master: without it there is nothing to render, and
        // nothing is saved as pending.
        guard FileManager.default.fileExists(atPath: clip.masterURL.path) else {
            drop(clipID)
            fail(clipID, FinishError.masterMissing)
            return
        }
        // 2. Durable: once saved, a relaunch resumes it.
        let data = finish.encoded()
        clip.pendingFinishData = data
        try? context.save()
        // 3–5. The clip's old job is superseded (cancelled, its partial deleted); the new one
        // goes first in line, with its plan snapshot and card preview.
        drop(clipID)
        enqueue(makeJob(clip, finish: finish, data: data, isPro: isPro, context: context), first: true)
        UIAccessibility.post(notification: .announcement, argument: "Saving your video")
        pump()
    }

    /// Try Again: renders the clip's pending finish again, first in line.
    func retry(_ clip: Clip, isPro: Bool, context: ModelContext) {
        guard Self.isAlive(clip) else { return }
        guard let finish = clip.pendingFinish else {
            drop(clip.id)
            return
        }
        commit(finish, to: clip, isPro: isPro, context: context)
    }

    /// Discard Edit: forgets the pending finish. The clip keeps the file it has.
    func discardPending(_ clip: Clip, context: ModelContext) {
        guard Self.isAlive(clip) else { return }
        drop(clip.id)
        clip.pendingFinishData = nil
        try? context.save()
        pump()
    }

    /// Called at launch after the orphan sweep, and on every `.active`. Every clip with a
    /// pending finish and no job gets one; jobs stopped in the background start over, with the
    /// plan as it is now (the watermark is decided when a job starts).
    func resumePending(isPro: Bool, context: ModelContext) {
        isSuspended = false
        let clips = (try? context.fetch(FetchDescriptor<Clip>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))) ?? []
        var pending = Set<UUID>()
        for clip in clips {
            guard let data = clip.pendingFinishData else { continue }
            let clipID = clip.id
            guard let finish = ClipFinish.decode(data) else {
                // Not a finish at all (`ClipFinish.decode` reads any JSON object leniently):
                // nothing can render it, so it must not stay pending forever.
                drop(clipID)
                clip.pendingFinishData = nil
                try? context.save()
                continue
            }
            pending.insert(clipID)
            switch states[clipID] {
            case .running?, .failed?:
                continue // rendering, or waiting for Try Again or Discard Edit
            case .queued?, .waitingForForeground?:
                // Not started (or stopped in the background), so it takes the plan as it is
                // now: the watermark is decided when a job starts (§2.6), and the app comes
                // back through `.active` after a purchase. It keeps its place in line.
                let job = makeJob(clip, finish: finish, data: data, isPro: isPro, context: context)
                if let old = jobs[clipID], queue.contains(clipID) {
                    jobs[clipID] = job
                    states[clipID] = .queued
                    if old.render.drawsWatermark != job.render.drawsWatermark || old.pendingData != job.pendingData {
                        buildPreview(for: job)
                    }
                } else {
                    enqueue(job, first: false)
                }
            case nil:
                enqueue(makeJob(clip, finish: finish, data: data, isPro: isPro, context: context), first: false)
            }
        }
        // Jobs whose pending finish went away without the coordinator (it was cleared or the
        // clip deleted), and states of clips that no longer exist.
        let alive = Set(clips.map(\.id))
        for clipID in Set(states.keys).union(jobs.keys) where !pending.contains(clipID) {
            if jobs[clipID] != nil || !alive.contains(clipID) { drop(clipID) }
        }
        pump()
    }

    /// Called when the app leaves the foreground: cancels the running job and holds the line.
    /// Every pending finish stays pending, and the stopped job is first in line on return.
    func suspendAll() {
        isSuspended = true
        if let running {
            running.task.cancel()
            self.running = nil
            queue.removeAll { $0 == running.clipID }
            queue.insert(running.clipID, at: 0)
        }
        for clipID in queue { states[clipID] = .waitingForForeground }
    }

    /// Called before a clip is deleted: its job stops, and nothing of it lands.
    func cancel(clipID: UUID) {
        drop(clipID)
        unreadableMasters.remove(clipID)
        pump()
    }

    /// Called by Clear History before it deletes everything.
    func cancelAll() {
        running?.task.cancel()
        running = nil
        queue.removeAll()
        jobs.removeAll()
        states.removeAll()
        previews.removeAll()
        previewTokens.removeAll()
        unreadableMasters.removeAll()
    }

    // MARK: - The line

    private func makeJob(_ clip: Clip, finish: ClipFinish, data: Data, isPro: Bool, context: ModelContext) -> Job {
        // §8.2 step 4: the plan, the template's tuning and its thumbnail moment, as of now.
        let config = clip.template?.modelConfig
        let render = FinishJob(
            master: clip.masterURL,
            finish: finish,
            drawsWatermark: !isPro && !clip.masterIsWatermarked,
            tuning: LookTuning(templateID: clip.templateID),
            thumbnailTime: config.map { MotionEngine.thumbnailTime(for: $0) } ?? PhotoSet.steadyTime(templateID: clip.templateID),
            // Old photo's print moves with the picture and keeps off the photo's faces (amendment
            // P.5): the same motion and print context every render of this clip uses.
            motionConfig: config,
            print: clip.photoInfo.print
        )
        return Job(clipID: clip.id, clip: clip, context: context, pendingData: data, finish: finish, render: render)
    }

    private func enqueue(_ job: Job, first: Bool) {
        jobs[job.clipID] = job
        queue.removeAll { $0 == job.clipID }
        if first {
            queue.insert(job.clipID, at: 0)
        } else {
            queue.append(job.clipID)
        }
        states[job.clipID] = isSuspended ? .waitingForForeground : .queued
        buildPreview(for: job)
    }

    /// Forgets the clip's job: cancels it if it is rendering (it deletes its partial files as
    /// it stops, and its result is ignored), takes it out of line, and drops its state and
    /// preview.
    private func drop(_ clipID: UUID) {
        if let running, running.clipID == clipID {
            running.task.cancel()
            self.running = nil
        }
        queue.removeAll { $0 == clipID }
        jobs[clipID] = nil
        states[clipID] = nil
        previews[clipID] = nil
        previewTokens[clipID] = nil
    }

    /// Starts the first job in line, unless one is rendering or the app is in the background.
    private func pump() {
        guard running == nil, !isSuspended else { return }
        if UIApplication.shared.applicationState == .background {
            // In the background without `suspendAll` having run: hold everything until `.active`.
            suspendAll()
            return
        }
        while !queue.isEmpty {
            let clipID = queue.removeFirst()
            guard let job = jobs[clipID] else {
                states[clipID] = nil
                continue
            }
            // Deleted, or its pending finish changed without the coordinator.
            guard Self.isAlive(job.clip), job.clip.pendingFinishData == job.pendingData else {
                drop(clipID)
                continue
            }
            start(job)
            return
        }
    }

    private func start(_ job: Job) {
        let clipID = job.clipID, token = UUID()
        let render = job.render, targetIsMaster = job.targetIsMaster
        states[clipID] = .running(0)
        // Progress arrives on the export's thread, at most 20 times a second.
        let report: @Sendable (Double) -> Void = { [weak self] progress in
            Task { @MainActor [weak self] in self?.progressed(clipID, token: token, to: progress) }
        }
        // Off the main actor: the export pulls frames synchronously from AVFoundation.
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            let result: Result<Rendered, Error>
            do {
                let files = try await Self.render(render, targetIsMaster: targetIsMaster, clipID: clipID, token: token,
                                                  progress: report)
                result = .success(files)
            } catch {
                result = .failure(error)
            }
            if let self {
                await self.jobEnded(clipID, token: token, result: result)
            } else if case .success(let files) = result {
                files.removeAll()
            }
        }
        running = Running(clipID: clipID, token: token, task: task)
    }

    private func progressed(_ clipID: UUID, token: UUID, to progress: Double) {
        guard running?.token == token, case .running(let shown)? = states[clipID] else { return }
        // Whole percents: plenty for a ring, and far fewer view updates.
        let percent = (min(max(progress, 0), 1) * 100).rounded(.down) / 100
        if percent > shown { states[clipID] = .running(percent) }
    }

    private func jobEnded(_ clipID: UUID, token: UUID, result: Result<Rendered, Error>) {
        guard let current = running, current.token == token else {
            // Cancelled, replaced or stopped for the background: nothing it made is wanted.
            if case .success(let files) = result { files.removeAll() }
            return
        }
        running = nil
        defer { pump() }
        guard let job = jobs[clipID], Self.isAlive(job.clip) else {
            // The clip was deleted without `cancel(clipID:)`: drop the late result.
            if case .success(let files) = result { files.removeAll() }
            drop(clipID)
            return
        }
        let interrupted: Bool
        if case .failure(let error) = result, error is CancellationError {
            interrupted = true
        } else {
            interrupted = UIApplication.shared.applicationState == .background
        }
        if interrupted {
            // Frames rendered in the background may be black: run it again on return.
            if case .success(let files) = result { files.removeAll() }
            queue.insert(clipID, at: 0)
            suspendAll()
            return
        }
        switch result {
        case .success(let files): swap(job, files)
        case .failure(let error): fail(clipID, error)
        }
    }

    /// §8.2 "Swap": lands a finished job's files, transactionally. The master is never written.
    private func swap(_ job: Job, _ files: Rendered) {
        let clip = job.clip, clipID = job.clipID
        // 1. Guard: a deleted clip, or one whose pending finish changed, gets nothing.
        guard Self.isAlive(clip), clip.pendingFinishData == job.pendingData else {
            files.removeAll()
            drop(clipID)
            return
        }

        // 2. Into the library under fresh names.
        let names = ClipStorage.newFinishedNames(stem: clipID.uuidString)
        var moved: [String] = []
        do {
            if let video = files.video {
                try ClipStorage.moveIntoLibrary(video, as: names.video)
                moved.append(names.video)
            }
            try ClipStorage.moveIntoLibrary(files.thumbnail, as: names.thumbnail)
            moved.append(names.thumbnail)
        } catch {
            ClipStorage.remove(moved)
            files.removeAll()
            fail(clipID, FinishError.writeFailed(error.localizedDescription))
            return
        }
        didMoveFilesHook?(clipID, moved)

        // 3. A clip made before finishing existed adopts its video as its master, watermark
        // and all. Its later finishes never draw a second watermark over it.
        let before = ClipFields(clip)
        if clip.masterFileName == nil {
            clip.masterFileName = clip.videoFileName
            clip.masterHasWatermark = clip.hasWatermark
        }
        // 4. Point the clip at the new files and clear the pending finish, in one save.
        let masterName = clip.effectiveMasterFileName
        let videoName = files.video == nil ? masterName : names.video
        clip.videoFileName = videoName
        clip.thumbnailFileName = names.thumbnail
        clip.finishData = job.finish.isIdentity ? nil : job.finish.encoded()
        clip.hasWatermark = job.render.drawsWatermark || clip.masterIsWatermarked
        clip.pendingFinishData = nil
        do {
            try job.context.save()
        } catch {
            before.restore(clip)
            ClipStorage.remove(moved)
            fail(clipID, FinishError.writeFailed(error.localizedDescription))
            return
        }

        // 5. The old video and thumbnail, unless the clip still uses the name (the master).
        let inUse: Set<String> = [masterName, videoName, names.thumbnail]
        ClipStorage.remove([before.videoFileName, before.thumbnailFileName].filter { !inUse.contains($0) })

        // 6. Done: the card swaps to the new file as the preview goes away.
        drop(clipID)
        UIAccessibility.post(notification: .announcement, argument: "Your video is ready")
    }

    /// The clip's job failed: it keeps its last good file and its pending finish, and the
    /// banner offers Try Again and Discard Edit.
    private func fail(_ clipID: UUID, _ error: Error) {
        jobs[clipID] = nil
        previews[clipID] = nil
        previewTokens[clipID] = nil
        if case .masterMissing? = error as? FinishError { unreadableMasters.insert(clipID) }
        let message = Self.message(for: error)
        states[clipID] = .failed(message)
        ReviewPrompt.shared.wentWrong()
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    private static func message(for error: Error) -> String {
        if let error = error as? FinishError, let description = error.errorDescription { return description }
        return "Couldn't save your edit (\(error.localizedDescription))."
    }

    // MARK: - Card preview

    /// §8.2 step 5: the composition a pending card plays, at preview size (at most 1080×1920),
    /// built off the main thread from the job's own snapshot.
    private func buildPreview(for job: Job) {
        let clipID = job.clipID, token = UUID(), render = job.render
        previewTokens[clipID] = token
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let info = try? await MasterInfo.load(AVURLAsset(url: render.master)) else { return }
            let renderer = render.renderer(for: info, renderSize: FinishComposition.previewRenderSize(for: info))
            await self?.previewBuilt(clipID, token: token, master: render.master, info: info, renderer: renderer)
        }
    }

    private func previewBuilt(_ clipID: UUID, token: UUID, master: URL, info: MasterInfo, renderer: FinishRenderer) {
        guard previewTokens[clipID] == token, jobs[clipID] != nil else { return }
        // A card still holding the previous box draws the new finish too, from its next frame.
        previews[clipID]?.box.renderer = renderer
        previews[clipID] = Preview(master: master, box: FinishRendererBox(renderer), info: info)
    }

    // MARK: - Rendering (off the main actor)

    /// The job's files in `tmp/`: the finished video (none when the master is the video) and
    /// the thumbnail. Partial files are deleted when it fails or is cancelled.
    nonisolated private static func render(
        _ job: FinishJob,
        targetIsMaster: Bool,
        clipID: UUID,
        token: UUID,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> Rendered {
        // `partial-render-<clip id>-<token>`: unique per job, swept at launch if left behind.
        let stem = "\(clipID.uuidString)-\(token.uuidString.prefix(8).lowercased())"
        let files = Rendered(video: targetIsMaster ? nil : ClipStorage.temporaryURL(for: stem + ".mp4"),
                             thumbnail: ClipStorage.temporaryURL(for: stem + ".jpg"))
        do {
            if let video = files.video {
                try await FinishExporter.exportVideo(job, to: video) { progress(0.95 * $0) }
            }
            try Task.checkCancellation()
            try await FinishExporter.writeThumbnail(job, to: files.thumbnail)
            try Task.checkCancellation()
            return files
        } catch {
            files.removeAll()
            throw error
        }
    }

    // MARK: - Types

    private static func isAlive(_ clip: Clip) -> Bool {
        // Reading a deleted model's attributes would crash; after delete + save `isDeleted`
        // reads false again but `modelContext` is nil.
        !clip.isDeleted && clip.modelContext != nil
    }

    /// One clip's job: what it renders, snapshotted when it is queued.
    private struct Job {
        let clipID: UUID
        let clip: Clip
        let context: ModelContext
        /// The `pendingFinishData` bytes this job renders. Anything else there by the time it
        /// lands means it was superseded.
        let pendingData: Data
        let finish: ClipFinish
        let render: FinishJob
        /// Identity with no watermark: the master is the video, so only a thumbnail is made.
        var targetIsMaster: Bool { finish.isIdentity && !render.drawsWatermark }
    }

    private struct Running {
        let clipID: UUID
        /// Tells this run's result from a cancelled run's.
        let token: UUID
        let task: Task<Void, Never>
    }

    private struct Preview {
        let master: URL
        let box: FinishRendererBox
        let info: MasterInfo
    }

    /// A finished job's files in `tmp/`.
    private struct Rendered: Sendable {
        let video: URL?
        let thumbnail: URL

        func removeAll() {
            for url in [video, thumbnail].compactMap({ $0 }) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    /// The attributes a swap changes, to put back if its save fails.
    private struct ClipFields {
        let videoFileName: String
        let thumbnailFileName: String
        let masterFileName: String?
        let masterHasWatermark: Bool?
        let finishData: Data?
        let pendingFinishData: Data?
        let hasWatermark: Bool

        init(_ clip: Clip) {
            videoFileName = clip.videoFileName
            thumbnailFileName = clip.thumbnailFileName
            masterFileName = clip.masterFileName
            masterHasWatermark = clip.masterHasWatermark
            finishData = clip.finishData
            pendingFinishData = clip.pendingFinishData
            hasWatermark = clip.hasWatermark
        }

        func restore(_ clip: Clip) {
            clip.videoFileName = videoFileName
            clip.thumbnailFileName = thumbnailFileName
            clip.masterFileName = masterFileName
            clip.masterHasWatermark = masterHasWatermark
            clip.finishData = finishData
            clip.pendingFinishData = pendingFinishData
            clip.hasWatermark = hasWatermark
        }
    }
}

/// Notification observer tokens, removed when their owner goes away.
private final class NotificationObservers {
    private var tokens: [NSObjectProtocol] = []

    func add(_ token: NSObjectProtocol) {
        tokens.append(token)
    }

    deinit {
        tokens.forEach { NotificationCenter.default.removeObserver($0) }
    }
}
