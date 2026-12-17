import AVFoundation
import SwiftData
import SwiftUI

@main
struct TrendFrameApp: App {
    @State private var appModel = AppModel()
    /// Renders edits to saved clips, one at a time for the whole app. RootView drives it from
    /// the scene phase; the editor, Result, History and Settings call it.
    @State private var finishCoordinator = FinishCoordinator()

    init() {
        // Previews are muted; `.ambient` makes sure they never stop the user's music.
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(appModel)
                .environment(finishCoordinator)
        }
        // History is stored with SwiftData; video files live in Documents/Clips.
        .modelContainer(for: Clip.self)
    }
}
