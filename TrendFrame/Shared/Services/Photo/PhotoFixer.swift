import CoreGraphics
import Foundation

// MARK: - The fixer interface (addendum §C.4)
//
// The template screen's photo session talks to Restore and Colorize through `PhotoFixing`,
// which `actor PhotoFixer` (below, where Core ML exists) implements. The Colorize model ships inside
// the app and works offline (the lead's decision for addendum §F.1 #1), so the addendum's
// download cases are gone: no download size, no download progress, no `modelDownloadFailed` or
// `notEnoughSpace`.

/// Why a photo fix failed. Cancellation is never one of these: it surfaces as
/// `CancellationError`, and the Photo card stays quiet. Neither is the GPU refusing work while
/// the app is in the background: that error is passed through unchanged
/// (`PhotoRestore.isBackgroundRefusal`), and the work runs again when the app is active.
enum PhotoFixError: Error, Equatable, Sendable {
    /// "Couldn't restore this photo."
    case restoreFailed
    /// The model failed, or returned NaN or infinity: "Couldn't colorize this photo."
    case colorizeFailed
    /// The model is missing, or doesn't load even on the CPU alone.
    case modelUnavailable
    /// A result's memory couldn't be allocated.
    case outOfMemory
}

/// What Colorize is doing, for the Photo card's header (addendum §D.2).
enum ColorizeStatus: Sendable, Equatable {
    /// Loading the model: "Getting Colorize ready…". `firstTime` is true until the model has
    /// loaded once on this device; that first load is the slow one, and the card adds
    /// "First time only."
    case preparing(firstTime: Bool)
    /// Running the model and recombining: "Colorizing photo…".
    case running
}

/// What the photo session needs from the fixer. Every call runs off the main thread, honors
/// task cancellation, and must not run while the app is in the background (iOS refuses GPU
/// work there): cancel on `.background`, run again on `.active`.
protocol PhotoFixing: Sendable {
    /// The photo's `PhotoAnalysis` (addendum §B.2). A photo whose render failed (the GPU
    /// refusing work in the background) comes back with `isMeasured` false and `isTooSmall`
    /// false: analyze it again when the app is active.
    func analyze(_ image: CGImage) async -> PhotoAnalysis
    /// Restore (§B.3): `.restored(image)` at the input's size, or `.alreadyClean`.
    func restore(_ image: CGImage, analysis: PhotoAnalysis) async throws -> RestoreResult
    /// Colorize (§C.1) at the input's size. `status` gets `.preparing(firstTime:)` while the
    /// model loads, then `.running`.
    func colorize(_ image: CGImage, status: @escaping @Sendable (ColorizeStatus) -> Void) async throws -> CGImage
    /// Whether this build can colorize. False when the model isn't in the app: then the UI
    /// hides Colorize (the card's toggle and the menu item).
    var colorizerIsAvailable: Bool { get }
    /// Loads the model before the first tap. Call it at `.utility` priority when a photo that
    /// offers Colorize is shown.
    func prewarmColorizer() async
    /// Frees the model: on a memory warning, in the background, and for a color photo.
    func releaseColorizer() async
}

#if canImport(CoreML)

// MARK: - The fixer (addendum §C.4, E.3 step 3)

/// The app's `PhotoFixing`: analysis, Restore and Colorize for the user's own photo on the
/// template screen, off the main thread. Use `PhotoFixer.shared`.
///
/// - Restore runs `PhotoRestore.restore`; Colorize runs through `ColorizeModelStore.shared`,
///   which loads the bundled model once and shares it. Both run detached at user-initiated
///   priority, and results are at the input's size.
/// - Errors: cancellation surfaces as `CancellationError`, and the GPU refusing work in the
///   background passes through unchanged (`PhotoRestore.isBackgroundRefusal`), so the session
///   runs the work again when the app is active. Anything else becomes a `PhotoFixError`.
actor PhotoFixer: PhotoFixing {
    static let shared = PhotoFixer()

    private let colorizeStore: ColorizeModelStore

    init(colorizeStore: ColorizeModelStore = .shared) {
        self.colorizeStore = colorizeStore
    }

    nonisolated var colorizerIsAvailable: Bool { colorizeStore.isAvailable }

    nonisolated func analyze(_ image: CGImage) async -> PhotoAnalysis {
        await Task.detached(priority: .userInitiated) { PhotoAnalysis.analyze(image) }.value
    }

    nonisolated func restore(_ image: CGImage, analysis: PhotoAnalysis) async throws -> RestoreResult {
        do {
            return try await PhotoRestore.restore(image, analysis: analysis)
        } catch {
            throw Self.fixError(error, otherwise: .restoreFailed)
        }
    }

    nonisolated func colorize(_ image: CGImage, status: @escaping @Sendable (ColorizeStatus) -> Void) async throws -> CGImage {
        let store = colorizeStore
        let work = Task.detached(priority: .userInitiated) { try await store.colorize(image, status: status) }
        do {
            return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        } catch {
            throw Self.fixError(error, otherwise: .colorizeFailed)
        }
    }

    nonisolated func prewarmColorizer() async {
        await colorizeStore.prewarm()
    }

    nonisolated func releaseColorizer() async {
        await colorizeStore.release()
    }

    /// Cancellation and the background refusal unchanged, a `PhotoFixError` as it is, and
    /// anything else as `otherwise`.
    private static func fixError(_ error: Error, otherwise: PhotoFixError) -> Error {
        if error is CancellationError || Task.isCancelled { return CancellationError() }
        if PhotoRestore.isBackgroundRefusal(error) { return error }
        return (error as? PhotoFixError) ?? otherwise
    }
}
#endif
