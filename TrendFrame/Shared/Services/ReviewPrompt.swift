import StoreKit
import SwiftUI
import UIKit

/// Keeps `ReviewAsk` in UserDefaults and says when a quiet moment for the request has come.
@MainActor
@Observable
final class ReviewPrompt {
    static let shared = ReviewPrompt()

    /// Goes up each time the request is due and a finished page has just closed.
    private(set) var moment = 0

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var justSaved = false
    @ObservationIgnored private var ask: ReviewAsk {
        didSet { defaults.set(try? JSONEncoder().encode(ask), forKey: Self.key) }
    }

    private static let key = "tf.reviewAsk"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        ask = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(ReviewAsk.self, from: $0) } ?? ReviewAsk()
    }

    var isDue: Bool { ask.isDue() }

    /// A clip is now in Photos.
    func savedWell(_ clipID: UUID) {
        ask.savedWell(clipID)
        justSaved = true
    }

    /// Making, editing or saving a video failed.
    func wentWrong() {
        ask.wentWrong()
        justSaved = false
    }

    func didAsk() { ask.didAsk() }

    /// The page about a finished video has closed.
    func finishedPageClosed() {
        if justSaved, isDue { moment += 1 }
        justSaved = false
    }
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
            guard !Task.isCancelled, ReviewPrompt.shared.isDue, !isBusy(), Self.isQuiet else { return }
            ReviewPrompt.shared.didAsk()
            requestReview()
        }
    }

    /// In the foreground with no sheet, cover, alert or dialog on screen.
    @MainActor private static var isQuiet: Bool {
        UIApplication.shared.applicationState == .active
            && UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }
                .allSatisfy { $0.presentedViewController == nil }
    }
}
