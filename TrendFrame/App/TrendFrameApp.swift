import AVFoundation
import SwiftData
import SwiftUI

@main
struct TrendFrameApp: App {
    @State private var appModel = AppModel()

    init() {
        // Previews are muted; `.ambient` makes sure they never stop the user's music.
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(appModel)
        }
        // History is stored with SwiftData; video files live in Documents/Clips.
        .modelContainer(for: Clip.self)
    }
}
