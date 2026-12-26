import Photos
import SwiftUI
import UIKit

/// Loads a clip's JPEG thumbnail from disk off the main thread.
struct ClipThumbnail: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            }
        }
        .task(id: url) {
            let url = url
            let loaded = await Task.detached(priority: .utility) { UIImage(contentsOfFile: url.path) }.value
            withAnimation(.easeOut(duration: 0.2)) { image = loaded }
        }
    }
}

/// TikTok / Instagram / WhatsApp / More share buttons.
///
/// V1 hands the MP4 to the system share sheet, where those apps appear as targets.
/// Direct posting later needs each platform's SDK (TikTok OpenSDK, Instagram Stories
/// pasteboard API, etc.); swap the `ShareLink` per button when you add them.
struct ShareRow: View {
    let url: URL
    let title: String
    /// Shown at the top of the share sheet; without it iOS shows a generic file icon.
    var thumbnailURL: URL?

    @State private var thumbnail: Image?

    private struct Destination: Identifiable {
        let id: String
        let symbol: String
        let colors: [Color]
    }

    private let destinations: [Destination] = [
        Destination(id: "TikTok", symbol: "music.note", colors: [Color(hex: 0x25F4EE), Color(hex: 0xFE2C55)]),
        Destination(id: "Instagram", symbol: "camera", colors: [Color(hex: 0xF58529), Color(hex: 0xDD2A7B), Color(hex: 0x8134AF)]),
        Destination(id: "WhatsApp", symbol: "phone.bubble.fill", colors: [Color(hex: 0x25D366), Color(hex: 0x128C7E)]),
    ]

    var body: some View {
        HStack(spacing: 12) {
            ForEach(destinations) { destination in
                shareLink {
                    shareTile(destination.id, symbol: destination.symbol,
                              background: LinearGradient(colors: destination.colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityLabel("Share to \(destination.id)")
                .accessibilityHint("Opens the share sheet")
            }
            shareLink {
                shareTile("More", symbol: "square.and.arrow.up",
                          background: LinearGradient(colors: [Color(.tertiarySystemFill)], startPoint: .top, endPoint: .bottom),
                          symbolColor: .primary)
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel("More sharing options")
        }
        .task(id: thumbnailURL) {
            guard let thumbnailURL else { return }
            let loaded = await Task.detached(priority: .utility) { UIImage(contentsOfFile: thumbnailURL.path) }.value
            thumbnail = loaded.map { Image(uiImage: $0) }
        }
    }

    /// A share button whose sheet shows the clip's thumbnail once it has loaded.
    @ViewBuilder
    private func shareLink<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        let content = label()
        if let thumbnail {
            ShareLink(item: url, preview: SharePreview(title, image: thumbnail)) { content }
        } else {
            ShareLink(item: url, preview: SharePreview(title)) { content }
        }
    }

    private func shareTile(_ name: String, symbol: String, background: LinearGradient, symbolColor: Color = .white) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(symbolColor)
                .frame(width: 56, height: 56)
                .background(background, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            Text(name)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Saves a video to the photo library (add-only permission).
struct SaveToPhotosButton: View {
    let url: URL
    /// The clip the file belongs to, so the review request counts different videos.
    let clipID: UUID

    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    private enum SaveState { case idle, saving, saved, denied, restricted, failed }
    @State private var state: SaveState = .idle

    var body: some View {
        Button {
            if state == .denied {
                // Once access is denied iOS never asks again: the only fix is in Settings.
                if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
            } else {
                Task { await save() }
            }
        } label: {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 50)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(state == .saved ? Color.green : Color.primary)
        .disabled(state == .saving || state == .saved || state == .restricted)
        .sensoryFeedback(.success, trigger: state == .saved) { _, saved in saved && app.hapticsEnabled }
        .onChange(of: scenePhase) { _, phase in
            // Back from Settings with access granted: offer the save again.
            if phase == .active, state == .denied, Self.hasAccess { state = .idle }
        }
    }

    private static var hasAccess: Bool {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        return status == .authorized || status == .limited
    }

    private var title: String {
        switch state {
        case .idle: "Save to Photos"
        case .saving: "Saving…"
        case .saved: "Saved to Photos"
        case .denied: "Allow Photos Access in Settings"
        case .restricted: "Saving to Photos is restricted"
        case .failed: "Couldn't save. Try again"
        }
    }

    private var symbol: String {
        switch state {
        case .saved: "checkmark.circle.fill"
        case .denied: "gearshape"
        case .restricted, .failed: "exclamationmark.triangle"
        default: "arrow.down.to.line"
        }
    }

    @MainActor
    private func save() async {
        state = .saving
        switch await PHPhotoLibrary.requestAuthorization(for: .addOnly) {
        case .authorized, .limited:
            break
        case .restricted:
            state = .restricted
            return
        default:
            state = .denied
            return
        }
        do {
            let url = url
            try await PHPhotoLibrary.shared().performChanges {
                _ = PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }
            withAnimation(.spring) { state = .saved }
            ReviewPrompt.shared.savedWell(clipID)
        } catch {
            state = .failed
            ReviewPrompt.shared.wentWrong()
        }
        // VoiceOver doesn't read a focused button's new label by itself.
        AccessibilityNotification.Announcement(title).post()
    }
}
