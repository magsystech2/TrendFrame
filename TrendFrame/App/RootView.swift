import Combine
import SwiftData
import SwiftUI
import UIKit

enum AppTab: Hashable {
    case create, ai, history, settings
}

/// Tab shell + first-launch onboarding.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(FinishCoordinator.self) private var finishCoordinator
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
            switch phase {
            case .active:
                app.refreshDailyUsage()
                // Edits stopped in the background start over, with the plan as it is now.
                finishCoordinator.resumePending(isPro: app.isPro, context: modelContext)
            case .background:
                // iOS refuses GPU work in the background: stop the edit's render now. It stays
                // pending and resumes on return.
                finishCoordinator.suspendAll()
                // Old photo's cached layers and the Colorize model rebuild or reload on demand;
                // free them before iOS reclaims background memory (addendum A.4, C).
                OldPhotoLook.purge()
                ColorizeModelStore.release()
            default:
                break
            }
        }
        // A memory warning frees the same two caches.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            OldPhotoLook.purge()
            ColorizeModelStore.release()
        }
        // Midnight (and clock or time-zone changes) resets the free quota while the app is open.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            app.refreshDailyUsage()
        }
        .task {
            removeOrphanedFiles()
            // Edits committed before the app was last closed render now. After the sweep, which
            // deletes every partial render in tmp, a resumed job's included.
            finishCoordinator.resumePending(isPro: app.isPro, context: modelContext)
        }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            TemplateGalleryView()
                .tabItem { Label("Create", systemImage: "sparkles.rectangle.stack") }
                .tag(AppTab.create)

            Group {
                if AIStudioAvailability.isLive {
                    AIStudioView()
                } else {
                    AIComingSoonView(onCreate: { tab = .create })
                }
            }
            .tabItem { Label("AI", systemImage: "wand.and.stars") }
            .tag(AppTab.ai)

            HistoryView(onCreate: { tab = .create })
                .tabItem { Label("History", systemImage: "play.square.stack") }
                .tag(AppTab.history)

            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(AppTab.settings)
        }
        .asksForReview(isBusy: { finishCoordinator.isRendering })
    }

    /// Once per launch, delete video files that no clip refers to, e.g. from a render
    /// that was cut short when the app was killed. Every file a clip owns is kept: its video,
    /// its thumbnail and its master (`allFileNames`). Keeping only the first two would delete
    /// every master, so no clip could be edited again. An edit's files that moved into the
    /// library just before a kill, before the clip was saved, are no clip's yet, so they go
    /// too; the edit is still pending and renders again.
    @MainActor
    private func removeOrphanedFiles() {
        guard !Self.didRemoveOrphans else { return }
        Self.didRemoveOrphans = true
        guard let clips = try? modelContext.fetch(FetchDescriptor<Clip>()) else { return }
        ClipStorage.removeOrphans(keeping: Set(clips.flatMap(\.allFileNames)))
    }

    @MainActor private static var didRemoveOrphans = false
}

#Preview {
    RootView()
        .environment(AppModel())
        .environment(FinishCoordinator())
        .modelContainer(for: Clip.self, inMemory: true)
}
