import Combine
import SwiftData
import SwiftUI
import UIKit

enum AppTab: Hashable {
    case create, history, settings
}

/// Tab shell + first-launch onboarding.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var modelContext
    @AppStorage("tf.hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @State private var tab: AppTab = .create

    var body: some View {
        // Branch at the root instead of covering the tabs, so a first launch opens straight
        // into onboarding with no flash of the gallery sliding away behind it.
        Group {
            if hasCompletedOnboarding {
                tabs
                    .transition(.opacity)
            } else {
                OnboardingView { hasCompletedOnboarding = true }
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.4), value: hasCompletedOnboarding)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { app.refreshDailyUsage() }
        }
        // Midnight (and clock or time-zone changes) resets the free quota while the app is open.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            app.refreshDailyUsage()
        }
        .task { removeOrphanedFiles() }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            TemplateGalleryView()
                .tabItem { Label("Create", systemImage: "sparkles.rectangle.stack") }
                .tag(AppTab.create)

            HistoryView(onCreate: { tab = .create })
                .tabItem { Label("History", systemImage: "play.square.stack") }
                .tag(AppTab.history)

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(AppTab.settings)
        }
    }

    /// Once per launch, delete video files that no clip refers to, e.g. from a render
    /// that was cut short when the app was killed.
    @MainActor
    private func removeOrphanedFiles() {
        guard !Self.didRemoveOrphans else { return }
        Self.didRemoveOrphans = true
        guard let clips = try? modelContext.fetch(FetchDescriptor<Clip>()) else { return }
        ClipStorage.removeOrphans(keeping: Set(clips.flatMap { [$0.videoFileName, $0.thumbnailFileName] }))
    }

    @MainActor private static var didRemoveOrphans = false
}

#Preview {
    RootView()
        .environment(AppModel())
        .modelContainer(for: Clip.self, inMemory: true)
}
