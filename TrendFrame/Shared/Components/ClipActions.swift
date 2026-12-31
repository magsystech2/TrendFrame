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

/// TikTok, Instagram and WhatsApp each open their own app (`ShareTarget`); More opens the share sheet.
struct ShareRow: View {
    let url: URL
    let title: String
    /// The clip the file belongs to, as for `SaveToPhotosButton`.
    let clipID: UUID
    /// Shown at the top of the share sheet; without it iOS shows a generic file icon.
    var thumbnailURL: URL?

    @Environment(\.openURL) private var openURL
    @State private var thumbnail: Image?
    /// The app whose video is being saved.
    @State private var opening: ShareTarget?
    @State private var notice: Notice?

    private enum Notice {
        case steps(ShareTarget), missing(ShareTarget), denied, failed(ShareTarget)

        var title: String {
            switch self {
            case .steps(let target): "Share to \(target.rawValue)"
            case .missing(let target): "\(target.rawValue) isn't on this iPhone"
            case .denied: "TrendFrame can't save to Photos"
            case .failed(let target): "Couldn't share to \(target.rawValue)"
            }
        }
        var message: String {
            switch self {
            case .steps(let target): target.steps
            case .missing: "Install it first, or tap More to share another way."
            case .denied: "Sharing to another app needs your video in Photos. Allow it in Settings, or tap More to share another way."
            case .failed: "Try again, or tap More to share another way."
            }
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            ForEach(ShareTarget.allCases) { target in
                Button { tapped(target) } label: {
                    shareTile(target.rawValue, symbol: target.symbol, isBusy: opening == target)
                }
                .buttonStyle(PressableButtonStyle())
                .disabled(opening != nil)
                .accessibilityLabel("Share to \(target.rawValue)")
                .accessibilityHint("Saves the video to Photos and opens \(target.rawValue)")
            }
            shareLink {
                shareTile("More", symbol: "square.and.arrow.up")
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel("More sharing options")
            .accessibilityHint("Opens the share sheet")
        }
        .popup { $0.alert(notice?.title ?? "", isPresented: Binding { notice != nil } set: { if !$0 { notice = nil } }, presenting: notice) { notice in
            switch notice {
            case .steps(let target):
                Button("Open \(target.rawValue)") {
                    UserDefaults.standard.set(true, forKey: Self.key(target))
                    share(to: target)
                }
                .keyboardShortcut(.defaultAction)
                Button("Cancel", role: .cancel) {}
            case .denied:
                Button("Open Settings") { if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) } }
                    .keyboardShortcut(.defaultAction)
                Button("Cancel", role: .cancel) {}
            case .missing, .failed:
                Button("OK", role: .cancel) {}.keyboardShortcut(.defaultAction)
            }
        } message: { Text($0.message) } }
        .task(id: thumbnailURL) {
            guard let thumbnailURL else { return }
            let loaded = await Task.detached(priority: .utility) { UIImage(contentsOfFile: thumbnailURL.path) }.value
            thumbnail = loaded.map { Image(uiImage: $0) }
        }
    }

    /// Set once the steps for an app have been read; after that its button goes straight there.
    private static func key(_ target: ShareTarget) -> String { "tf.shareSteps.\(target.rawValue)" }

    private func tapped(_ target: ShareTarget) {
        if !target.isInstalled { notice = .missing(target) }
        else if UserDefaults.standard.bool(forKey: Self.key(target)) { share(to: target) }
        else { notice = .steps(target) }
    }

    private func share(to target: ShareTarget) {
        guard opening == nil else { return }
        opening = target
        Task {
            defer { opening = nil }
            do {
                let id = try await PhotoSaver.shared.saveOnce(url)
                if await target.open(assetID: id) { ReviewPrompt.shared.savedWell(clipID) } else { notice = .failed(target) }
            } catch PhotoSaver.Problem.denied, PhotoSaver.Problem.restricted {
                notice = .denied
            } catch {
                notice = .failed(target)
            }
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

    private func shareTile(_ name: String, symbol: String, isBusy: Bool = false) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.primary)
                .opacity(isBusy ? 0 : 1)
                .overlay { if isBusy { ProgressView() } }
                .frame(width: 56, height: 56)
                .background(Color.lift, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            Text(name)
                .font(.caption2.weight(.medium))
                .foregroundStyle(Color.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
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
            guard state != .saved else { return }
            if state == .denied {
                // Once access is denied iOS never asks again: the only fix is in Settings.
                if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
            } else {
                Task { await save() }
            }
        } label: {
            Label(title, systemImage: symbol)
                .font(.headline)
                .foregroundStyle(state == .saved ? Color.white : Color.onBrand)
                .frame(maxWidth: .infinity, minHeight: 40)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.roundedRectangle(radius: Radius.control))
        .tint(state == .saved ? Color.savedFill : Color.brandFill)
        // "Saved" stays enabled so it keeps its green: a disabled filled button turns gray.
        .disabled(state == .saving || state == .restricted)
        .allowsHitTesting(state != .saved)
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
        do {
            try await PhotoSaver.shared.save(url)
            withAnimation(.spring) { state = .saved }
            ReviewPrompt.shared.savedWell(clipID)
        } catch PhotoSaver.Problem.denied {
            state = .denied
            return
        } catch PhotoSaver.Problem.restricted {
            state = .restricted
            return
        } catch {
            state = .failed
            ReviewPrompt.shared.wentWrong()
        }
        // VoiceOver doesn't read a focused button's new label by itself.
        AccessibilityNotification.Announcement(title).post()
    }
}
