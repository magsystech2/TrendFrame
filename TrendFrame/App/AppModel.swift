import Foundation
import Observation

/// App-wide state: entitlements (simulated), daily free quota and export preferences.
/// Persisted in UserDefaults. Inject with `.environment(appModel)`.
///
/// To go live, back `isPro` with StoreKit 2 `Transaction.currentEntitlements`
/// (or your server's receipt validation) instead of a stored Bool.
@Observable
final class AppModel {
    static let freeDailyLimit = 3

    @ObservationIgnored private let defaults: UserDefaults

    /// Simulated subscription state.
    var isPro: Bool {
        didSet { defaults.set(isPro, forKey: Keys.isPro) }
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
        isPro = defaults.bool(forKey: Keys.isPro)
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
        static let isPro = "tf.isPro"
        static let quality = "tf.exportQuality"
        static let haptics = "tf.haptics"
        static let usageDay = "tf.usageDay"
        static let usageCount = "tf.usageCount"
    }
}
