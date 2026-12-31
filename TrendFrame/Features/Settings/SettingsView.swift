import StoreKit
import SwiftData
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(FinishCoordinator.self) private var finishCoordinator
    @Environment(\.modelContext) private var modelContext
    @AppStorage("tf.hasCompletedOnboarding") private var hasCompletedOnboarding = true
    @AppStorage("tf.showSafeZones") private var showSafeZones = true

    @State private var showPaywall = false
    @State private var confirmClear = false
    @State private var showManage = false
    @State private var isRestoring = false
    @State private var restoreMessage: String?

    var body: some View {
        @Bindable var app = app

        NavigationStack {
            Form {
                Group {
                Section {
                    membershipRow
                    if app.isPro {
                        Button("Manage Subscription") { showManage = true }
                    } else {
                        Button(isRestoring ? "Restoring…" : "Restore Purchases") { Task { await restore() } }
                            .disabled(isRestoring)
                    }
                }

                Section {
                    Picker("Resolution", selection: qualityBinding) {
                        ForEach(ExportQuality.allCases) { quality in
                            HStack {
                                Text(quality.label)
                                if quality.requiresPro && !app.isPro {
                                    Image(systemName: "lock.fill").foregroundStyle(Color.muted)
                                }
                            }
                            .tag(quality)
                        }
                    }
                    LabeledContent("Aspect ratio") { Text("9:16, some also 16:9").foregroundStyle(Color.muted) }
                    LabeledContent("Watermark") { Text(app.isPro ? "Off" : "On (free plan)").foregroundStyle(Color.muted) }
                    Toggle("Show safe-zone guides", isOn: $showSafeZones)
                } header: {
                    Text("Export")
                } footer: {
                    Text("Safe-zone guides show where TikTok and Reels buttons and captions cover your video.").foregroundStyle(Color.muted)
                }

                Section("Appearance") {
                    AppearancePicker()
                        .listRowInsets(EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8))
                }

                Section("Preferences") {
                    Toggle("Haptics", isOn: $app.hapticsEnabled)
                    Button("Replay Intro") { hasCompletedOnboarding = false }
                }

                Section {
                    Button("Clear History", role: .destructive) { confirmClear = true }
                } footer: {
                    Text("Removes clips from TrendFrame. Videos you saved to Photos stay.").foregroundStyle(Color.muted)
                }

                Section("About") {
                    LabeledContent("Version") { Text(Self.versionString).foregroundStyle(Color.muted) }
                    Link("Help and Contact", destination: AppLinks.support)
                    Link("Terms of Use", destination: AppLinks.terms)
                    Link("Privacy Policy", destination: AppLinks.privacy)
                    NavigationLink("Acknowledgements") { AcknowledgementsView() }
                }

                #if DEBUG
                Section {
                    Toggle("Simulate Pro", isOn: $app.simulatesPro)
                    Button("Reset today's free videos") { app.resetDailyUsage() }
                    Button("Show the first-month offer") { OfferPrompt.shared.showNow() }.disabled(app.isPro)
                } header: {
                    Text("Developer")
                } footer: {
                    Text("Debug builds only. Use these to test both plans in the Simulator.").foregroundStyle(Color.muted)
                }
                #endif
                }
                .listRowBackground(Color.surface)
            }
            .scrollContentBackground(.hidden)
            .background(Color.paper)
            .navigationTitle("Settings")
            .sheet(isPresented: $showPaywall) {
                PaywallView().environment(app)
            }
            .manageSubscriptionsSheet(isPresented: $showManage)
            .popup { $0.alert("Restore Purchases", isPresented: Binding(
                get: { restoreMessage != nil },
                set: { if !$0 { restoreMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}.keyboardShortcut(.defaultAction)
            } message: {
                Text(restoreMessage ?? "")
            } }
            .popup { $0.alert("Clear all clips?", isPresented: $confirmClear) {
                Button("Clear History", role: .destructive, action: clearHistory)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This can't be undone.")
            } }
        }
    }

    /// Left out at the largest text sizes, where the words need the whole row.
    @ViewBuilder
    private var crown: some View {
        if !textSize.isAccessibilitySize {
            // A list hands its rows a font that has already grown, so the size is set here before it is limited.
            Image(systemName: "crown.fill").font(.body).dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .foregroundStyle(Color.onBrand)
                .frame(width: 40, height: 40)
                .background(Color.brandFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var membershipRow: some View {
        if app.isPro {
            HStack(spacing: 14) {
                crown
                VStack(alignment: .leading) {
                    Text("TrendFrame Pro").font(.headline)
                    Text("Unlimited · 4K · No watermark").font(.subheadline).foregroundStyle(Color.muted)
                }
            }
            .padding(.vertical, 4)
        } else {
            Button {
                showPaywall = true
            } label: {
                HStack(spacing: 14) {
                    crown
                    // Concrete colors: inside a Form button, hierarchical styles like
                    // `.secondary` are derived from the tint and turn pale accent.
                    VStack(alignment: .leading) {
                        Text("Upgrade to Pro").font(.headline).foregroundStyle(Color.primary)
                        Text("\(app.remainingFreeGenerations) of \(AppModel.freeDailyLimit) free videos left today")
                            .font(.subheadline)
                            .foregroundStyle(Color.muted)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color(.tertiaryLabel))
                }
                .padding(.vertical, 4)
            }
        }
    }

    /// Choosing 4K on the free plan opens the paywall. The choice is kept, so it takes
    /// effect as soon as Pro is active; until then the picker shows 1080p.
    private var qualityBinding: Binding<ExportQuality> {
        Binding(
            get: { app.effectiveQuality },
            set: { newValue in
                app.exportQuality = newValue
                if newValue.requiresPro && !app.isPro { showPaywall = true }
            }
        )
    }

    private func restore() async {
        guard !isRestoring else { return }
        isRestoring = true
        defer { isRestoring = false }
        do {
            guard let isPro = try await PurchaseStore.shared.restore() else { return }
            restoreMessage = isPro ? "TrendFrame Pro is back on." : "No previous TrendFrame Pro purchase was found for this Apple Account."
        } catch {
            restoreMessage = PurchaseStore.message(for: error)
        }
    }

    private func clearHistory() {
        // Stop every edit's render first, so none lands a file or touches a clip after this.
        finishCoordinator.cancelAll()
        // Row-by-row delete (not the batch `delete(model:)`), so `@Query` and any
        // live `Clip` objects are notified on iOS 17.
        let clips = (try? modelContext.fetch(FetchDescriptor<Clip>())) ?? []
        for clip in clips {
            modelContext.delete(clip)
        }
        try? modelContext.save()
        // The whole library folder: every clip's `allFileNames`, masters included.
        ClipStorage.removeAll()
    }

    private static var versionString: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}

#Preview {
    SettingsView()
        .environment(AppModel())
        .environment(FinishCoordinator())
        .modelContainer(for: Clip.self, inMemory: true)
}
