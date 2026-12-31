import SwiftData
import SwiftUI

/// Keeps `OfferAsk` in UserDefaults and says when a good moment for Pro's first-month offer has come:
/// the page of a video that was just saved or shared has closed.
@MainActor
@Observable
final class OfferPrompt {
    static let shared = OfferPrompt()

    /// Goes up each time the offer is due at such a moment.
    private(set) var moment = 0
    /// The video that was saved or shared.
    private(set) var clipID: UUID?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var ask: OfferAsk {
        didSet { defaults.set(try? JSONEncoder().encode(ask), forKey: Self.key) }
    }

    private static let key = "tf.offerAsk"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        ask = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(OfferAsk.self, from: $0) } ?? OfferAsk()
    }

    var isDue: Bool { ask.isDue() }

    func goodMoment(with clipID: UUID) {
        guard isDue else { return }
        self.clipID = clipID
        moment += 1
    }

    /// Not now: something went wrong, or the app has just asked for a review.
    func wait() { ask.wait() }

    func didShow() {
        ask.didShow()
        ReviewPrompt.shared.wait()
    }

    #if DEBUG
    /// Settings, Developer: starts over and shows it right away.
    func showNow() {
        ask = OfferAsk()
        moment += 1
    }
    #endif
}

extension View {
    /// Pro's first month for less, as a small page that is as easy to close as to accept. Only while nothing
    /// else is going on, and only when the App Store has the offer for this Apple Account.
    func offersFirstMonth(isBusy: @escaping @MainActor () -> Bool) -> some View {
        modifier(FirstMonthOffer(isBusy: isBusy))
    }
}

private struct FirstMonthOffer: ViewModifier {
    let isBusy: @MainActor () -> Bool
    @Environment(AppModel.self) private var app
    @Environment(\.modelContext) private var modelContext
    @State private var offer: Offer?

    private struct Offer: Identifiable {
        let id = UUID()
        let month: FirstMonth
        let picture: UIImage?
    }

    func body(content: Content) -> some View {
        content
            .task(id: OfferPrompt.shared.moment) { await show() }
            .sheet(item: $offer) { OfferView(month: $0.month, picture: $0.picture).environment(app) }
    }

    private func show() async {
        let prompt = OfferPrompt.shared, store = PurchaseStore.shared
        guard prompt.moment > 0, !app.isPro else { return }
        let closed = ContinuousClock.now
        if store.loadState == .failed { await store.loadProducts() }
        let picture = await picture(of: prompt.clipID)
        // Let the page finish closing first. When the App Store answers too late, the next moment will do:
        // nothing comes up once someone has moved on.
        try? await Task.sleep(until: closed + .seconds(1))
        guard !Task.isCancelled, closed.duration(to: .now) < .seconds(3), !app.isPro, prompt.isDue, !isBusy(), UIApplication.shared.isQuiet, let month = store.firstMonth(of: .monthly) else { return }
        prompt.didShow()
        offer = Offer(month: month, picture: picture)
    }

    private func picture(of id: UUID?) async -> UIImage? {
        guard let id, let clip = try? modelContext.fetch(FetchDescriptor<Clip>(predicate: #Predicate { $0.id == id })).first else { return nil }
        let path = clip.thumbnailURL.path
        return await Task.detached(priority: .utility) { UIImage(contentsOfFile: path) }.value
    }
}
