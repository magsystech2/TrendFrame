import SwiftData
import SwiftUI
import UIKit

/// Finished clip: looping vertical player with safe-zone guides, an Edit row (text and look),
/// one-tap sharing, save to Photos, and a watermark upsell.
///
/// What the card plays follows §3.3: the finished file, or, while an edit renders, the master
/// through that edit (`FinishCoordinator.previewSource`). Share and Save wait for the new file
/// ("Preparing… 62%"), a failed edit shows Try Again and Discard Edit, and a Pro user whose clip
/// still has the watermark re-finishes it in place at 1080p (§2.3, §9.5).
struct ResultView: View {
    let clip: Clip
    let cardNamespace: Namespace.ID
    let onDone: () -> Void
    /// Renders the same photo again with the current plan (no watermark once Pro), keeping the
    /// clip's finish. Used for 4K, and for a master that has the watermark baked in.
    var onExportAgain: (() -> Void)?

    @Environment(AppModel.self) private var app
    @Environment(FinishCoordinator.self) private var coordinator
    @Environment(\.modelContext) private var modelContext
    @AppStorage("tf.showSafeZones") private var showSafeZones = true
    @State private var showPaywall = false
    @State private var appeared = false
    @State private var editLaunch: ClipEditLaunch?
    /// The height of the controls under the card, measured, so the card takes the rest.
    @State private var controlsHeight: CGFloat = 330

    var body: some View {
        VStack(spacing: 16) {
            header

            // The card fills the height the controls leave, but never less than `minCardHeight`:
            // on a small phone, at large text sizes or with the failure banner up, the screen
            // scrolls instead of squeezing the video.
            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: 16) {
                        ClipPlayerCard(clip: clip, source: coordinator.previewSource(for: clip), showSafeZones: showSafeZones)
                            .matchedGeometryEffect(id: "card", in: cardNamespace)
                            .frame(height: max(Self.minCardHeight, proxy.size.height - controlsHeight - 16 - 8))
                            .padding(.horizontal, 24)

                        controls
                            .background(
                                GeometryReader { controlsProxy in
                                    let height = controlsProxy.size.height
                                    Color.clear
                                        .onAppear { controlsHeight = height }
                                        .onChange(of: height) { _, new in controlsHeight = new }
                                }
                            )
                            .opacity(appeared ? 1 : 0)
                            .offset(y: appeared ? 0 : 24)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                // The card's shadow reaches past the scroll view's edge.
                .scrollClipDisabled()
            }
        }
        .padding(.bottom, 8)
        .background(Color(.systemBackground).ignoresSafeArea())
        .onAppear {
            withAnimation(.spring(response: 0.6, dampingFraction: 0.85).delay(0.15)) { appeared = true }
        }
        .sheet(isPresented: $showPaywall) {
            PaywallView().environment(app)
        }
        .clipEditor(for: clip, launch: $editLaunch)
    }

    private static let minCardHeight: CGFloat = 200

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Ready to post")
                    .font(.title2.weight(.heavy))
                    .fontWidth(.expanded)
                Text("\(clip.templateName) · \(clip.resolutionLabel) · 9:16 · \(clip.durationLabel)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Done", action: onDone)
                .font(.body.weight(.semibold))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    private var controls: some View {
        ClipControls(clip: clip, showSafeZones: $showSafeZones, onEdit: { editLaunch = ClipEditLaunch(tab: $0) }) {
            upsell
        }
        .padding(.horizontal, 20)
    }

    /// The watermark upsell (§2.3). Free: the paywall. Pro: at 4K a new generation that keeps the
    /// clip's finish; at 1080p with a clean master an instant re-finish, no generation; a master
    /// with the watermark baked in (a clip from before finishing existed) still needs a new
    /// generation.
    @ViewBuilder
    private var upsell: some View {
        if clip.hasWatermark {
            if !app.isPro {
                ClipUpsellButton(title: "Remove watermark & export in 4K with Pro", systemImage: "crown.fill") {
                    showPaywall = true
                }
            } else if app.effectiveQuality == .uhd4K || clip.masterIsWatermarked {
                if let onExportAgain {
                    ClipUpsellButton(
                        title: app.effectiveQuality == .uhd4K ? "Export again in 4K, no watermark" : "Export again without watermark",
                        systemImage: "arrow.clockwise",
                        action: onExportAgain
                    )
                }
            } else if coordinator.shownProgress(for: clip) == nil {
                ClipUpsellButton(title: "Export again without watermark", systemImage: "arrow.clockwise") {
                    coordinator.removeWatermark(from: clip, isPro: app.isPro, context: modelContext)
                }
            }
        }
    }
}
