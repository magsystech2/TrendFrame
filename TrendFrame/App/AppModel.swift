import Foundation
import Observation

/// App-wide state: the plan (Pro or free), daily free quota and export preferences.
/// Persisted in UserDefaults. Inject with `.environment(appModel)`.
///
/// Pro comes from the App Store: `PurchaseStore` reads StoreKit's entitlements and reports them
/// through `setSubscription(active:)`.
@Observable
final class AppModel {
    static let freeDailyLimit = 3

    @ObservationIgnored private let defaults: UserDefaults

    /// True while a TrendFrame Pro subscription is active, as the App Store last reported it. It is
    /// kept between launches so a start without a connection opens in the right plan until StoreKit
    /// answers (that happens within moments of launch and on every return to the app).
    private(set) var hasSubscription: Bool {
        didSet { defaults.set(hasSubscription, forKey: Keys.subscription) }
    }

    #if DEBUG
    /// Debug builds only: act as Pro without buying, to try both plans in the Simulator.
    var simulatesPro: Bool {
        didSet { defaults.set(simulatesPro, forKey: Keys.simulatesPro) }
    }
    #endif

    /// Pro is on: unlimited videos, 4K, no watermark, every template.
    var isPro: Bool {
        #if DEBUG
        hasSubscription || simulatesPro
        #else
        hasSubscription
        #endif
    }

    /// Called by `PurchaseStore` with what the App Store says the person owns right now.
    func setSubscription(active: Bool) {
        guard hasSubscription != active else { return }
        hasSubscription = active
        // Pro pays for 4K, however it was bought: make it the default export (changeable in Settings).
        if active { exportQuality = .uhd4K }
    }

    /// Preferred export resolution. 4K only takes effect for Pro (see `effectiveQuality`).
    var exportQuality: ExportQuality {
        didSet { defaults.set(exportQuality.rawValue, forKey: Keys.quality) }
    }

    var hapticsEnabled: Bool {
        didSet { defaults.set(hapticsEnabled, forKey: Keys.haptics) }
    }

    private(set) var generationsToday: Int

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hasSubscription = defaults.bool(forKey: Keys.subscription)
        #if DEBUG
        simulatesPro = defaults.bool(forKey: Keys.simulatesPro)
        #endif
        exportQuality = ExportQuality(rawValue: defaults.string(forKey: Keys.quality) ?? "") ?? .fullHD
        hapticsEnabled = defaults.object(forKey: Keys.haptics) as? Bool ?? true
        generationsToday = defaults.string(forKey: Keys.usageDay) == Self.dayKey(.now)
            ? defaults.integer(forKey: Keys.usageCount)
            : 0
    }

    // MARK: Quota

    var remainingFreeGenerations: Int {
        max(0, Self.freeDailyLimit - generationsToday)
    }

    var canGenerate: Bool {
        isPro || remainingFreeGenerations > 0
    }

    var effectiveQuality: ExportQuality {
        isPro ? exportQuality : .fullHD
    }

    /// Call after a clip is successfully generated.
    func recordGeneration() {
        refreshDailyUsage()
        generationsToday += 1
        defaults.set(generationsToday, forKey: Keys.usageCount)
        defaults.set(Self.dayKey(.now), forKey: Keys.usageDay)
    }

    /// Resets the counter when the day rolls over (called on launch / foreground).
    func refreshDailyUsage() {
        if defaults.string(forKey: Keys.usageDay) != Self.dayKey(.now), generationsToday != 0 {
            generationsToday = 0
            defaults.set(0, forKey: Keys.usageCount)
        }
    }

    #if DEBUG
    func resetDailyUsage() {
        generationsToday = 0
        defaults.set(0, forKey: Keys.usageCount)
    }
    #endif

    private static func dayKey(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }

    private enum Keys {
        static let subscription = "tf.hasSubscription"
        static let simulatesPro = "tf.debugSimulatesPro"
        static let quality = "tf.exportQuality"
        static let haptics = "tf.haptics"
        static let usageDay = "tf.usageDay"
        static let usageCount = "tf.usageCount"
    }
}
