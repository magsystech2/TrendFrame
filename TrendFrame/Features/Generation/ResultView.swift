import SwiftUI
import UIKit

/// Finished clip: looping vertical player with safe-zone guides, one-tap sharing,
/// save to Photos, and a watermark upsell for free users.
struct ResultView: View {
    let clip: Clip
    let cardNamespace: Namespace.ID
    let onDone: () -> Void
    /// Renders the same photo again with the current plan (no watermark once Pro).
    var onExportAgain: (() -> Void)?

    @Environment(AppModel.self) private var app
    @AppStorage("tf.showSafeZones") private var showSafeZones = true
    @State private var showPaywall = false
    @State private var appeared = false

    var body: some View {
        VStack(spacing: 16) {
            header

            ClipPlayerCard(clip: clip, showSafeZones: showSafeZones)
                .matchedGeometryEffect(id: "card", in: cardNamespace)
                .frame(maxHeight: .infinity)
                .padding(.horizontal, 24)

            controls
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared ? 0 : 24)
        }
        .padding(.bottom, 8)
        .background(Color(.systemBackground).ignoresSafeArea())
        .onAppear {
            withAnimation(.spring(response: 0.6, dampingFraction: 0.85).delay(0.15)) { appeared = true }
        }
        .sheet(isPresented: $showPaywall) {
            PaywallView().environment(app)
        }
    }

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
        VStack(spacing: 14) {
            Toggle(isOn: $showSafeZones.animation(.easeInOut)) {
                Label("Safe-zone guides", systemImage: "rectangle.dashed")
                    .font(.subheadline.weight(.medium))
            }
            .tint(.accentColor)

            ShareRow(url: clip.videoURL, title: "\(clip.templateName) · TrendFrame", thumbnailURL: clip.thumbnailURL)

            SaveToPhotosButton(url: clip.videoURL)

            if clip.hasWatermark {
                if app.isPro, let onExportAgain {
                    upsellButton(
                        app.effectiveQuality == .uhd4K ? "Export again in 4K, no watermark" : "Export again without watermark",
                        systemImage: "arrow.clockwise",
                        action: onExportAgain
                    )
                } else if !app.isPro {
                    upsellButton("Remove watermark & export in 4K with Pro", systemImage: "crown.fill") {
                        showPaywall = true
                    }
                }
            }
        }
        .padding(.horizontal, 20)
    }

    private func upsellButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.footnote.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
    }
}

/// Rounded 9:16 looping player + optional safe-zone overlay. Shared with History.
/// Tap to pause or play. It starts paused when Reduce Motion or "Auto-Play Video
/// Previews" is off, since several templates spin, zoom or flash.
struct ClipPlayerCard: View {
    let clip: Clip
    var showSafeZones: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// nil until the user taps; then their choice wins over the autoplay default.
    @State private var userWantsPlayback: Bool?

    private var isPlaying: Bool {
        userWantsPlayback ?? (!reduceMotion && UIAccessibility.isVideoAutoplayEnabled)
    }

    var body: some View {
        LoopingPlayerView(url: clip.videoURL, isPlaying: isPlaying)
            .background(Color.black)
            .overlay {
                if showSafeZones {
                    SafeZoneOverlay().transition(.opacity)
                }
            }
            .overlay {
                if !isPlaying {
                    Image(systemName: "play.fill")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 64, height: 64)
                        .background(.black.opacity(0.45), in: Circle())
                        .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            .aspectRatio(9 / 16, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .onTapGesture(perform: togglePlayback)
            .shadow(color: .black.opacity(0.25), radius: 24, y: 14)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(clip.templateName) video preview")
            .accessibilityValue(isPlaying ? "Playing" : "Paused")
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(isPlaying ? "Double-tap to pause" : "Double-tap to play")
            .accessibilityAction(.default, togglePlayback)
    }

    private func togglePlayback() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { userWantsPlayback = !isPlaying }
    }
}
