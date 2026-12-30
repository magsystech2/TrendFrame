import SwiftUI

/// Keeps `OfferAsk` in UserDefaults and says when the first-month offer may be shown: a video was
/// saved or sent to another app, its page has closed, and the App Store still has the offer for
/// this person.
@MainActor
@Observable
final class OfferPrompt {
    static let shared = OfferPrompt()

    /// Goes up each time the offer is due and a finished page has just closed.
    private(set) var moment = 0

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var justLiked = false
    /// The moment came while another page was still open (Surprise me): it waits for that to close.
    @ObservationIgnored fileprivate var isWaiting = false
    @ObservationIgnored private var ask: OfferAsk {
        didSet { defaults.set(try? JSONEncoder().encode(ask), forKey: Self.key) }
    }

    private static let key = "tf.offerAsk"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        ask = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(OfferAsk.self, from: $0) } ?? OfferAsk()
    }

    var isDue: Bool { ask.isDue() && PurchaseStore.shared.openOffer != nil }

    /// A video was saved to Photos or opened in another app.
    func liked() { justLiked = true }

    /// Making, editing or saving a video failed: not a moment to sell anything.
    func wentWrong() { (justLiked, isWaiting) = (false, false) }

    func didShow() { ask.didShow() }

    /// The page about a finished video has closed. Returns whether the offer takes this moment.
    func finishedPageClosed() -> Bool {
        defer { justLiked = false }
        guard justLiked, isDue else { return false }
        moment += 1
        return true
    }

    /// A page that finished videos open from has closed too.
    func outerPageClosed() {
        guard isWaiting else { return }
        isWaiting = false
        moment += 1
    }
}

extension View {
    /// The first-month offer, over the whole app, after a finished page has closed and only while
    /// nothing else is going on.
    func showsFirstMonthOffer(isBusy: @escaping @MainActor () -> Bool) -> some View {
        modifier(FirstMonthOfferHost(isBusy: isBusy))
    }
}

private struct FirstMonthOfferHost: ViewModifier {
    let isBusy: @MainActor () -> Bool
    @State private var offer: FirstMonthOffer?

    func body(content: Content) -> some View {
        content
            // The popup is the only thing VoiceOver and a keyboard can reach while it is up.
            .accessibilityHidden(offer != nil)
            .disabled(offer != nil)
            .overlay {
                if let offer {
                    OfferPopup(offer: offer) { self.offer = nil }
                }
            }
            .task(id: OfferPrompt.shared.moment) {
                guard OfferPrompt.shared.moment > 0, offer == nil else { return }
                // Let the page finish closing first.
                try? await Task.sleep(for: .seconds(0.8))
                guard !Task.isCancelled, OfferPrompt.shared.isDue, !isBusy() else { return }
                guard ReviewPrompt.isQuiet else { OfferPrompt.shared.isWaiting = true; return }
                guard let found = PurchaseStore.shared.openOffer else { return }
                OfferPrompt.shared.didShow()
                offer = found
            }
    }
}
