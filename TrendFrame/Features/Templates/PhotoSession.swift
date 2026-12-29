import CoreGraphics
import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

/// The user's photo on the template screen, and the Restore and Colorize fixes applied to it
/// (addendum §D.6, ux.md §8.1, amendment P.5). It replaces `TemplateGalleryView`'s `@State photo`,
/// so the fixed photo carries from one template to the next like the photo does today.
///
/// **What the screen reads**
/// - `photo`: the photo to preview and generate with: the fixed one once it is ready, else the
///   photo as picked. `printContext` belongs to it (the Old photo print's faces and seed).
/// - `fixes` is what the user asked for and `appliedFixes` is what `photo` has; they differ
///   while a fix runs, after a failure and after "already clean".
/// - `activity` (the step running), `failure`, `showsAlreadyClean` and `event` drive the Photo
///   card; `isPreparing` keeps Generate on "Preparing photo…".
///
/// **The pipeline.** Restore runs first, then Colorize on its result. One driver works toward
/// `fixes`, reading it again after every step, so taps made while a step runs need no restart:
/// - turning a fix off cancels it if it is the step running (and a Colorize that no longer
///   matches what the user wants, such as one on the unrestored photo after Restore was turned
///   on), and the other fix goes on;
/// - results are cached, so turning a fix off and on again, or switching between Restored and
///   Restored and colorized, is instant and runs no model;
/// - a fix that fails goes back to off with a `failure` (Try Again: `retry()`); a Restore that
///   finds the photo clean goes back to off with `showsAlreadyClean`;
/// - a photo change, `suspend()` and a stale result (an older `generation`) never leave anything
///   behind: stale work is cancelled, and whatever it returns is dropped.
///
/// **Memory.** The photo as picked (≤ 3840 px, about 39 MB), the restored photo and the last
/// colorized photo are the only full-size images kept (`output` is one of them, not a copy).
/// `dropCaches()`, on a memory warning, keeps only the one being shown.
///
/// **The app's lifecycle.** The gallery calls `suspend()` on `scenePhase == .background` (never
/// on `.inactive`: Notification Center triggers that) and `resume()` on `.active`. GPU work is
/// refused in the background, so the session cancels quietly and runs the fixes again on return;
/// the GPU's "not permitted in background" error is never shown as a failure.
///
/// The session is plain Foundation and CoreGraphics apart from the `UIImage` conveniences
/// (`setPhoto(_: UIImage?)`, `original`, `photo`, `output`), so the macOS test program
/// compiles it with a stub `PhotoFixing`.
@MainActor @Observable
final class PhotoSession {
    // MARK: Types

    enum Fix: Sendable, Equatable {
        case restore, colorize
    }

    /// The step running, for the Photo card's header.
    enum Activity: Equatable, Sendable {
        case restoring
        /// Loading the Colorize model. `firstTime` until it has loaded once on this device.
        case preparingColorize(firstTime: Bool)
        case colorizing

        var fix: Fix {
            switch self {
            case .restoring: .restore
            case .preparingColorize, .colorizing: .colorize
            }
        }

        /// The card's header (ux.md §9).
        var header: String {
            switch self {
            case .restoring: "Restoring photo…"
            case .preparingColorize: "Getting Colorize ready…"
            case .colorizing: "Colorizing photo…"
            }
        }

        /// What VoiceOver reads as the chip's value while it works.
        var spokenValue: String {
            switch self {
            case .restoring: "Restoring"
            case .preparingColorize: "Getting ready"
            case .colorizing: "Colorizing"
            }
        }
    }

    /// A fix that failed. The fix is back to off; the last good photo stays.
    struct Failure: Equatable, Sendable {
        let fix: Fix
        let error: PhotoFixError

        /// The card's header (ux.md §5, without the download cases).
        var header: String {
            switch error {
            case .restoreFailed: "Couldn't restore this photo."
            case .colorizeFailed: "Couldn't colorize this photo."
            case .modelUnavailable: "Colorize isn't available right now."
            case .outOfMemory: "Couldn't finish this photo."
            }
        }

        /// The one line under the header, when there is one.
        var note: String? {
            error == .outOfMemory ? "Close other apps, then try again." : nil
        }
    }

    /// What just happened, for the card's announcements and haptics. `id` is new each time, so
    /// two identical outcomes in a row are still two events. Never emitted for progress.
    struct Event: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            /// The photo now has these fixes (never empty).
            case applied(PhotoFixes)
            case alreadyClean
            case failed(Failure)
        }

        let id: Int
        let kind: Kind

        /// What VoiceOver announces (ux.md §9).
        var announcement: String {
            switch kind {
            case .applied(let fixes):
                switch (fixes.restore, fixes.colorize) {
                case (true, true): "Photo restored and colorized."
                case (true, false): "Photo restored."
                default: "Photo colorized."
                }
            case .alreadyClean: "This photo already looks clean."
            case .failed(let failure): failure.header
            }
        }
    }

    /// An image with the `PrintContext` measured on it (amendment P.5): the pair is made, cached
    /// and swapped in together, so `printContext` always belongs to `photo`.
    private struct Stage {
        let image: CGImage
        let print: PrintContext
    }

    private enum RestoreOutcome {
        case restored(Stage)
        case clean
    }

    /// How a step ended.
    private enum StepEnd {
        case done(Stage?)
        /// Cancelled by a toggle, `suspend()` or a new photo: nothing to show.
        case cancelled
        /// A newer photo replaced this one: touch nothing.
        case abandoned
        case failed(PhotoFixError)
    }

    private struct Step {
        let id: Int
        let fix: Fix
        /// Colorize only: whether its input is the restored photo.
        let afterRestore: Bool
        let task: Task<Stage?, Error>
    }

    // MARK: State the screen reads

    /// A photo is chosen (it may still be loading).
    private(set) var hasPhoto = false
    /// Nil while it is analyzed (tens of milliseconds) and after a new photo.
    private(set) var analysis: PhotoAnalysis?
    /// What the user asked for.
    private(set) var fixes = PhotoFixes()
    /// What `photo` has.
    private(set) var appliedFixes = PhotoFixes()
    /// The step running, nil when idle.
    private(set) var activity: Activity?
    private(set) var failure: Failure?
    /// Restore found nothing to fix: "This photo already looks clean." for a few seconds, then
    /// it clears itself. Restore is back to off and the photo is unchanged.
    private(set) var showsAlreadyClean = false
    /// The latest outcome, for announcements and haptics.
    private(set) var event: Event?
    /// Changes whenever `photo` is replaced by another image, so the screen can crossfade and
    /// `PhotoCompareView` can reload.
    private(set) var imageRevision = 0
    /// The photo as picked, upright, at most 3840 px: Compare's "Before". Nil until it is made.
    private(set) var sourceImage: CGImage?
    /// How the user framed the photo for the 9:16 video (drag and pinch on the template screen).
    /// It belongs to the photo: a new photo starts at `.identity`, and it carries from one
    /// template to the next. It is kept in the photo's own proportions, so Restore and Colorize
    /// (which return a same-size photo) leave it as it is.
    var framing = PhotoFraming.identity
    /// The fixed photo (at most 3840 px, same size as `sourceImage`), nil when no fix is applied.
    var outputImage: CGImage? { shown?.image }

    /// The print context of the photo being shown: its faces and seed (amendment P.5). It is
    /// `.none` until `isPrintReady`, and it never changes for the same `photo`.
    var printContext: PrintContext { shown?.print ?? sourcePrint ?? .none }
    /// `printContext` has been measured for `photo` (a few tens of milliseconds after a photo
    /// is chosen, and after each fix lands). Until then Old photo would draw the wrong marks.
    var isPrintReady: Bool { shown != nil || sourcePrint != nil || sourceFailed }

    /// A fix is running.
    var isWorking: Bool { activity != nil }
    /// Generate waits on "Preparing photo…": a fix is running, or the photo isn't ready to
    /// animate yet. A free video is never spent on a result the user hasn't seen.
    var isPreparing: Bool { hasPhoto && (isWorking || !isPrintReady) }
    /// The photo is black-and-white or toned, and this build has the Colorize model.
    var canColorize: Bool { fixer.colorizerIsAvailable && analysis?.offersColorize == true }
    /// Restore can be offered: a photo is chosen and it is big enough to analyze.
    var canRestore: Bool { hasPhoto && !sourceFailed && analysis?.isTooSmall != true }
    /// The Photo card shows by itself for a photo Colorize works on, and whenever something is
    /// on, running, failed or just reported clean.
    var showsCard: Bool {
        hasPhoto && (canColorize || !fixes.isEmpty || activity != nil || failure != nil || showsAlreadyClean)
    }

    // MARK: Inputs

    @ObservationIgnored private let fixer: any PhotoFixing
    @ObservationIgnored private let printMaker: @Sendable (CGImage) -> PrintContext
    @ObservationIgnored private let noticeDuration: Duration

    // MARK: Internals

    /// Longest side of the photo the fixes work on and Generate gets (`ImageLoader.renderable`).
    nonisolated static let maxSide: CGFloat = 3840

    /// Counts photos: a result for an older one is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var sourceTask: Task<CGImage?, Never>?
    @ObservationIgnored private var analysisTask: Task<PhotoAnalysis?, Never>?
    @ObservationIgnored private var printTask: Task<Void, Never>?
    /// The picked photo couldn't be turned into a bitmap: no fix can run, and nothing waits on it.
    private var sourceFailed = false
    /// The print context of the photo as picked, once measured.
    private var sourcePrint: PrintContext?
    @ObservationIgnored private var restoreResult: RestoreOutcome?
    /// The last Colorize result and whether its input was the restored photo.
    @ObservationIgnored private var colorized: (afterRestore: Bool, stage: Stage)?
    /// What `photo` shows. Nil for the photo as picked.
    private var shown: Stage?
    @ObservationIgnored private var driver: Task<Void, Never>?
    @ObservationIgnored private var driverID = 0
    @ObservationIgnored private var step: Step?
    @ObservationIgnored private var stepCounter = 0
    /// The rank of the newest status Colorize reported, so a late "preparing" never replaces "running".
    @ObservationIgnored private var statusRank = 0
    @ObservationIgnored private var isSuspended = false
    /// The analysis couldn't render (the GPU was busy or refused): redo it on `resume()`.
    @ObservationIgnored private var analysisNeedsRetry = false
    @ObservationIgnored private var eventCounter = 0
    @ObservationIgnored private var noticeTask: Task<Void, Never>?

    #if canImport(UIKit)
    /// The photo as picked (Library or Camera); nil for no photo.
    private(set) var original: UIImage?
    @ObservationIgnored private var outputUIImage: (cg: CGImage, ui: UIImage)?
    @ObservationIgnored private var memoryObserver: MemoryWarningObserver?
    #endif

    /// - Parameters:
    ///   - fixer: the analysis, Restore and Colorize (`PhotoFixer.shared`; tests pass a stub).
    ///   - printMaker: measures a photo's `PrintContext` off the main thread, once per photo and
    ///     once per fixed result (`PrintContext.make(photo:)`).
    ///   - noticeDuration: how long "already clean" stays.
    init(fixer: any PhotoFixing = PhotoFixer.shared,
         printMaker: @escaping @Sendable (CGImage) -> PrintContext = { PrintContext.make(photo: $0) },
         noticeDuration: Duration = .seconds(4)) {
        self.fixer = fixer
        self.printMaker = printMaker
        self.noticeDuration = noticeDuration
        #if canImport(UIKit)
        memoryObserver = MemoryWarningObserver { [weak self] in
            MainActor.assumeIsolated { self?.dropCaches() }
        }
        #endif
    }

    // MARK: - A new photo

    #if canImport(UIKit)
    /// The photo picked from the Library or the Camera, or nil to clear it. Everything from the
    /// last photo (work, fixes, results, failure, caches) is cancelled and dropped. The photo
    /// shows at once as picked; `ImageLoader.renderable` makes the ≤ 3840 px bitmap the fixes
    /// work on off the main thread.
    func setPhoto(_ image: UIImage?) {
        original = image
        outputUIImage = nil
        begin(image.map { image in
            Task.detached(priority: .userInitiated) { ImageLoader.renderable(image, maxDimension: Self.maxSide) }
        })
    }
    #endif

    /// The same for a photo that is already a bitmap (upright, ≤ 3840 px): tests and previews.
    func setPhoto(cgImage: CGImage?) {
        #if canImport(UIKit)
        original = cgImage.map { UIImage(cgImage: $0, scale: 1, orientation: .up) }
        outputUIImage = nil
        #endif
        begin(cgImage.map { image in Task { image } })
    }

    private func begin(_ source: Task<CGImage?, Never>?) {
        generation += 1
        let gen = generation
        cancelStep()
        driver = nil
        noticeTask?.cancel()
        noticeTask = nil
        statusRank = 0

        sourceTask = source
        analysisTask = nil
        printTask = nil
        sourceFailed = false
        sourcePrint = nil
        restoreResult = nil
        colorized = nil
        shown = nil
        analysisNeedsRetry = false
        hasPhoto = source != nil
        analysis = nil
        fixes = PhotoFixes()
        appliedFixes = PhotoFixes()
        activity = nil
        failure = nil
        showsAlreadyClean = false
        sourceImage = nil
        framing = .identity
        imageRevision += 1
        guard let source else { return }

        // Once the bitmap is ready: the analysis (the card, Restore's gate) and the print
        // context (Old photo's marks) are measured side by side, off the main thread.
        let fixer = self.fixer, maker = self.printMaker
        analysisTask = Task { [weak self] in
            guard let image = await source.value else {
                if let self, gen == self.generation { self.sourceFailed = true }
                return nil
            }
            guard let self, gen == self.generation else { return nil }
            self.sourceImage = image
            self.measurePrint(of: image, gen: gen, maker: maker)
            let measured = await fixer.analyze(image)
            guard gen == self.generation else { return nil }
            self.analysisArrived(measured)
            return measured
        }
    }

    private func analysisArrived(_ measured: PhotoAnalysis) {
        analysis = measured
        // A render the GPU refused: measure again when the app is active.
        analysisNeedsRetry = !measured.isMeasured && !measured.isTooSmall
        let fixer = self.fixer
        // §C.3: load the model ahead of the first tap for a photo that offers Colorize, and
        // free it for a color photo. Both at low priority, after the preview is up.
        if measured.offersColorize && fixer.colorizerIsAvailable {
            Task.detached(priority: .utility) { await fixer.prewarmColorizer() }
        } else if measured.isMeasured {
            Task.detached(priority: .utility) { await fixer.releaseColorizer() }
        }
    }

    /// Measures the print context of the source photo, off the main thread, once.
    private func measurePrint(of image: CGImage, gen: Int, maker: @escaping @Sendable (CGImage) -> PrintContext) {
        printTask = Task { [weak self] in
            let made = await Task.detached(priority: .userInitiated) { maker(image) }.value
            guard let self, gen == self.generation else { return }
            self.sourcePrint = made
        }
    }

    // MARK: - Turning fixes on and off

    func setRestore(_ on: Bool) {
        guard hasPhoto, !sourceFailed, fixes.restore != on else { return }
        userActed()
        fixes.restore = on
        fixesChanged()
    }

    func setColorize(_ on: Bool) {
        guard hasPhoto, !sourceFailed, fixes.colorize != on, !on || canColorize else { return }
        userActed()
        fixes.colorize = on
        fixesChanged()
    }

    /// Try Again: turns the failed fix back on and runs it again.
    func retry() {
        guard let failed = failure else { return }
        switch failed.fix {
        case .restore: setRestore(true)
        case .colorize: setColorize(true)
        }
    }

    /// Any change the user makes clears the last failure and the "already clean" note.
    private func userActed() {
        failure = nil
        clearNotice()
    }

    private func clearNotice() {
        noticeTask?.cancel()
        noticeTask = nil
        showsAlreadyClean = false
    }

    private func fixesChanged() {
        cancelStaleStep()
        reconcile()
    }

    // MARK: - The app's lifecycle

    /// The app went to the background: cancel the work quietly (GPU work is refused there) and
    /// keep `fixes`. `resume()` runs it again.
    func suspend() {
        guard !isSuspended else { return }
        isSuspended = true
        cancelStep()
        if driver == nil { activity = nil }
    }

    /// The app is active again: measure a photo whose analysis failed, and run the fixes that
    /// were interrupted.
    func resume() {
        guard isSuspended else { return }
        isSuspended = false
        if analysisNeedsRetry, let image = sourceImage {
            analysisNeedsRetry = false
            let gen = generation, fixer = self.fixer
            let previous = analysisTask
            analysisTask = Task { [weak self] in
                _ = await previous?.value
                let measured = await fixer.analyze(image)
                guard let self, gen == self.generation else { return nil }
                self.analysisArrived(measured)
                return measured
            }
        }
        reconcile()
    }

    /// A memory warning: keep only the image being shown, and drop the other cached results (a
    /// later toggle runs the step again). The picked photo's bitmap stays: it is the "Before"
    /// and Generate's input when no fix is on.
    func dropCaches() {
        if case .restored(let stage)? = restoreResult, shown.map({ $0.image !== stage.image }) ?? true {
            restoreResult = nil
        }
        if let kept = colorized, shown.map({ $0.image !== kept.stage.image }) ?? true {
            colorized = nil
        }
        #if canImport(UIKit)
        if outputUIImage?.cg !== shown?.image { outputUIImage = nil }
        #endif
    }

    // MARK: - Working toward `fixes`

    /// The step the pipeline needs next for the current `fixes`, nil when everything is cached.
    private var pendingActivity: Activity? {
        if fixes.restore, restoreResult == nil { return .restoring }
        if fixes.colorize, !colorizeIsCurrent { return .colorizing }
        return nil
    }

    /// Whether `colorized` was made from the photo Colorize should work on now: the restored
    /// photo when Restore is on and changed it, else the photo as picked.
    private var colorizeIsCurrent: Bool {
        guard let colorized else { return false }
        return colorized.afterRestore == colorizesRestored
    }

    private var colorizesRestored: Bool {
        guard fixes.restore, case .restored? = restoreResult else { return false }
        return true
    }

    /// After any change to `fixes`, on resume: shows what is cached at once, and starts the
    /// driver when a step still has to run.
    private func reconcile() {
        guard hasPhoto, !isSuspended else { return }
        // Restore was already answered "clean" for this photo: say so again, no work.
        if fixes.restore, case .clean? = restoreResult { restoreCameBackClean() }
        let pending = pendingActivity
        guard let pending else {
            // Everything asked for is cached (turning a fix off, or on again): at once.
            publish()
            activity = nil
            return
        }
        // The header changes at once, before the driver gets to its first step.
        if activity?.fix != pending.fix { activity = pending }
        if driver == nil { startDriver() }
    }

    private func startDriver() {
        let gen = generation
        driverID += 1
        let id = driverID
        driver = Task { [weak self] in await self?.drive(gen: gen, id: id) }
    }

    /// Runs steps until `fixes` is met: restore, then colorize, rereading `fixes` after each one.
    private func drive(gen: Int, id: Int) async {
        var completed = false
        let source = await sourceTask?.value
        guard gen == generation else { return }
        guard let source else {
            failAll()
            finishDriver(id: id, completed: false)
            return
        }

        while gen == generation, !isSuspended {
            if fixes.restore, restoreResult == nil {
                activity = .restoring
                switch await runStep(.restore, afterRestore: false, input: source, gen: gen) {
                case .abandoned: return
                case .cancelled: break
                case .failed(let error): fail(.restore, error)
                case .done(let stage):
                    if let stage {
                        restoreResult = .restored(stage)
                        completed = true
                    } else {
                        restoreResult = .clean
                        restoreCameBackClean()
                    }
                }
                continue
            }
            if fixes.colorize, !colorizeIsCurrent {
                activity = .colorizing
                let afterRestore = colorizesRestored
                var input = source
                if afterRestore, case .restored(let stage)? = restoreResult { input = stage.image }
                switch await runStep(.colorize, afterRestore: afterRestore, input: input, gen: gen) {
                case .abandoned: return
                case .cancelled: break
                case .failed(let error): fail(.colorize, error)
                case .done(let stage):
                    if let stage {
                        colorized = (afterRestore, stage)
                        completed = true
                    }
                }
                continue
            }
            break
        }
        finishDriver(id: id, completed: completed)
    }

    /// The end of a driver run: show what is cached, and say what happened when a step landed
    /// (a step the user cancelled says nothing).
    private func finishDriver(id: Int, completed: Bool) {
        guard id == driverID else { return }
        driver = nil
        if isSuspended {
            activity = nil
            return
        }
        activity = nil
        publish()
        if completed, failure == nil, !appliedFixes.isEmpty { emit(.applied(appliedFixes)) }
    }

    private func runStep(_ fix: Fix, afterRestore: Bool, input: CGImage, gen: Int) async -> StepEnd {
        let fixer = self.fixer, maker = self.printMaker
        stepCounter += 1
        let id = stepCounter
        statusRank = 0
        let task: Task<Stage?, Error>
        switch fix {
        case .restore:
            // Restore re-measures a photo whose analysis wasn't measured.
            let measured = await analysisTask?.value ?? nil
            guard gen == generation else { return .abandoned }
            let analysis = measured ?? PhotoAnalysis(unmeasuredWidth: input.width, height: input.height)
            task = Task {
                switch try await fixer.restore(input, analysis: analysis) {
                case .alreadyClean:
                    return nil
                case .restored(let image):
                    return Stage(image: image, print: await Task.detached(priority: .userInitiated) { maker(image) }.value)
                }
            }
        case .colorize:
            task = Task { [weak self] in
                let image = try await fixer.colorize(input) { status in
                    Task { @MainActor in self?.colorizeStatus(status, step: id) }
                }
                return Stage(image: image, print: await Task.detached(priority: .userInitiated) { maker(image) }.value)
            }
        }
        step = Step(id: id, fix: fix, afterRestore: afterRestore, task: task)
        // A toggle, suspend() or a new photo that came in while the step was being set up.
        if isSuspended || gen != generation { task.cancel() }
        defer { if step?.id == id { step = nil } }
        do {
            let stage = try await task.value
            guard gen == generation else { return .abandoned }
            return .done(stage)
        } catch {
            guard gen == generation else { return .abandoned }
            // Cancelled by us: quiet. The GPU's background refusal is quiet too: the work runs
            // again on resume().
            if task.isCancelled { return .cancelled }
            if PhotoRestore.isBackgroundRefusal(error) {
                isSuspended = true
                return .cancelled
            }
            if let known = error as? PhotoFixError { return .failed(known) }
            return .failed(fix == .restore ? .restoreFailed : .colorizeFailed)
        }
    }

    /// Colorize's progress, in order: "preparing" never replaces "running".
    private func colorizeStatus(_ status: ColorizeStatus, step id: Int) {
        guard step?.id == id, case .colorize? = step?.fix else { return }
        switch status {
        case .preparing(let firstTime):
            guard statusRank < 1 else { return }
            statusRank = 1
            activity = .preparingColorize(firstTime: firstTime)
        case .running:
            statusRank = 2
            activity = .colorizing
        }
    }

    private func cancelStep() {
        step?.task.cancel()
    }

    /// Cancels the running step when `fixes` no longer wants it, or when its input is wrong now.
    private func cancelStaleStep() {
        guard let step else { return }
        switch step.fix {
        case .restore:
            if !fixes.restore { step.task.cancel() }
        case .colorize:
            // Off; or Restore went on and hasn't run, so this one works on the wrong photo; or
            // Restore went off, and this one works on the restored photo.
            let restorePending = fixes.restore && restoreResult == nil
            if !fixes.colorize || restorePending || (step.afterRestore && !fixes.restore) { step.task.cancel() }
        }
    }

    // MARK: - Results

    /// Shows what `fixes` asks for, from the cache: the restored photo, the colorized one, or the
    /// photo as picked. A fix that isn't in the cache isn't shown.
    private func publish() {
        var applied = PhotoFixes()
        var stage: Stage?
        if fixes.restore, case .restored(let restored)? = restoreResult {
            applied.restore = true
            stage = restored
        }
        if fixes.colorize, let colorized, colorized.afterRestore == applied.restore {
            applied.colorize = true
            stage = colorized.stage
        }
        if appliedFixes != applied { appliedFixes = applied }
        if shown?.image !== stage?.image {
            shown = stage
            imageRevision += 1
        }
    }

    private func fail(_ fix: Fix, _ error: PhotoFixError) {
        switch fix {
        case .restore: fixes.restore = false
        case .colorize: fixes.colorize = false
        }
        let failed = Failure(fix: fix, error: error)
        failure = failed
        emit(.failed(failed))
    }

    /// The photo couldn't be read at all: every fix that was asked for fails.
    private func failAll() {
        if fixes.restore { fail(.restore, .restoreFailed) }
        if fixes.colorize { fail(.colorize, .colorizeFailed) }
    }

    /// Restore says the photo is clean: it goes back to off and the photo is unchanged.
    private func restoreCameBackClean() {
        fixes.restore = false
        showsAlreadyClean = true
        emit(.alreadyClean)
        noticeTask?.cancel()
        let gen = generation, duration = noticeDuration
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self, gen == self.generation else { return }
            self.showsAlreadyClean = false
        }
    }

    private func emit(_ kind: Event.Kind) {
        eventCounter += 1
        event = Event(id: eventCounter, kind: kind)
    }

    // MARK: - Waiting (tests, and the generation gate)

    /// Returns once the photo is prepared and no step is running. Tests use it.
    func waitUntilSettled() async {
        _ = await analysisTask?.value
        await printTask?.value
        while let current = driver {
            await current.value
            if driver == current { driver = nil } // a driver that ended without clearing itself
        }
    }

    // MARK: - UIKit conveniences

    #if canImport(UIKit)
    /// The photo to preview and generate with: the fixed one when a fix is applied, else the
    /// photo as picked. The same object until something changes, so the screen can compare it
    /// by identity.
    var photo: UIImage? {
        guard let shown else { return original }
        return uiImage(for: shown.image)
    }

    /// The fixed photo, nil when no fix is applied.
    var output: UIImage? { shown.map { uiImage(for: $0.image) } }

    private func uiImage(for image: CGImage) -> UIImage {
        if let cached = outputUIImage, cached.cg === image { return cached.ui }
        let made = UIImage(cgImage: image, scale: 1, orientation: .up)
        made.photoDepth = original?.photoDepth // a fix keeps everything where it is
        outputUIImage = (image, made)
        return made
    }
    #endif
}

#if canImport(UIKit)
/// Calls `handler` on every memory warning, and stops when it goes away.
private final class MemoryWarningObserver: @unchecked Sendable {
    private var token: NSObjectProtocol?

    init(_ handler: @escaping @Sendable () -> Void) {
        token = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { _ in handler() }
    }

    deinit {
        if let token { NotificationCenter.default.removeObserver(token) }
    }
}
#endif
