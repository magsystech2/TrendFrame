import StoreKit
import SwiftUI
import UIKit

/// Keeps `ReviewAsk` in UserDefaults and says when a quiet moment for the request has come. When it isn't due,
/// that moment goes to `OfferPrompt`, so nobody ever gets both at once.
@MainActor
@Observable
final class ReviewPrompt {
    static let shared = ReviewPrompt()

    /// Goes up each time the request is due and a finished page has just closed.
    private(set) var moment = 0

    @ObservationIgnored private let defaults: UserDefaults
    /// The clip that was saved or shared on the page that is open.
    @ObservationIgnored private var saved: UUID?
    @ObservationIgnored private var ask: ReviewAsk {
        didSet { defaults.set(try? JSONEncoder().encode(ask), forKey: Self.key) }
    }

    private static let key = "tf.reviewAsk"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        ask = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(ReviewAsk.self, from: $0) } ?? ReviewAsk()
    }

    var isDue: Bool { ask.isDue() }

    /// A clip is now in Photos, or in the app it was shared to.
    func savedWell(_ clipID: UUID) {
        ask.savedWell(clipID)
        saved = clipID
    }

    /// Making, editing or saving a video failed.
    func wentWrong() {
        ask.wentWrong()
        saved = nil
        OfferPrompt.shared.wait()
    }

    /// Pro has just been offered. A question about the app right after that would come at a bad time.
    func wait() { ask.wentWrong() }

    func didAsk() {
        ask.didAsk()
        OfferPrompt.shared.wait()
    }

    /// The page about a finished video has closed.
    func finishedPageClosed() {
        if let saved { if isDue { moment += 1 } else { OfferPrompt.shared.goodMoment(with: saved) } }
        saved = nil
    }
}

extension EnvironmentValues {
    /// Set on pages inside a cover. Nothing can come up while that is open, so whoever opened it says when
    /// the page of a finished video has closed.
    @Entry var isInCover = false
}

extension View {
    /// Apple's own review request, after a finished page has closed and only while nothing else is
    /// going on. Apple decides whether it really appears.
    func asksForReview(isBusy: @escaping @MainActor () -> Bool) -> some View {
        modifier(ReviewRequest(isBusy: isBusy))
    }
}

private struct ReviewRequest: ViewModifier {
    let isBusy: @MainActor () -> Bool
    @Environment(\.requestReview) private var requestReview

    func body(content: Content) -> some View {
        content.task(id: ReviewPrompt.shared.moment) {
            guard ReviewPrompt.shared.moment > 0 else { return }
            // Let the page finish closing first.
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, ReviewPrompt.shared.isDue, !isBusy(), UIApplication.shared.isQuiet else { return }
            ReviewPrompt.shared.didAsk()
            requestReview()
        }
    }
}

extension UIApplication {
    /// In the foreground with no sheet, cover, alert or dialog on screen.
    var isQuiet: Bool {
        applicationState == .active && connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }
            .allSatisfy { $0.presentedViewController == nil }
    }
}
