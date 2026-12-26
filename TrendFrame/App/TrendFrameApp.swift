import AVFoundation
import SwiftData
import SwiftUI

@main
struct TrendFrameApp: App {
    @State private var appModel = AppModel()
    /// Renders edits to saved clips, one at a time for the whole app. RootView drives it from
    /// the scene phase; the editor, Result, History and Settings call it.
    @State private var finishCoordinator = FinishCoordinator()
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage(Appearance.key) private var look = Appearance.light

    init() {
        BarStyle.apply()
        // Previews are muted; `.ambient` makes sure they never stop the user's music.
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(appModel)
                .environment(finishCoordinator)
                .foregroundStyle(Color.ink)
                .tint(Color.brass)
                .preferredColorScheme(look.scheme)
                // Load the plans, read what the App Store says is owned, and listen for changes.
                .task { PurchaseStore.shared.start(app: appModel) }
                // Fetch this week's templates (at most once an hour; every failure keeps what we have).
                .task { await CatalogStore.shared.refreshIfDue() }
                // A subscription can lapse or be refunded while the app is in the background, and a
                // new weekly drop may have landed.
                .onChange(of: scenePhase) { _, phase in
                    guard phase == .active else { return }
                    Task { await PurchaseStore.shared.refreshEntitlements() }
                    Task { await CatalogStore.shared.refreshIfDue() }
                }
        }
        // History is stored with SwiftData; video files live in Documents/Clips.
        .modelContainer(for: Clip.self)
    }
}
