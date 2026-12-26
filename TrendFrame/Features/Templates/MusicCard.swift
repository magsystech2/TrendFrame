import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// A song someone chose from Files, copied so it stays while it is needed.
struct Song: Equatable, Sendable {
    let file: SetClipFile
    let name: String

    static func == (a: Song, b: Song) -> Bool { a.file === b.file }

    /// Nil when it can't be played, such as a protected song.
    static func copy(_ url: URL) async -> Song? {
        await Task.detached(priority: .userInitiated) {
            let isOpen = url.startAccessingSecurityScopedResource()
            defer { if isOpen { url.stopAccessingSecurityScopedResource() } }
            let end = url.pathExtension
            let place = ClipStorage.temporaryURL(for: "song-\(UUID().uuidString).\(end.isEmpty ? "m4a" : end)")
            let file = SetClipFile(place)
            guard (try? FileManager.default.copyItem(at: url, to: place)) != nil else { return nil }
            let asset = AVURLAsset(url: place)
            guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
                  let length = try? await track.load(.timeRange).duration, length.isNumeric, length.seconds > 0.2,
                  (try? await asset.load(.hasProtectedContent)) == false else { return nil }
            return Song(file: file, name: url.deletingPathExtension().lastPathComponent)
        }.value
    }
}

/// Adds the user's own music to a video.
struct MusicCard: View {
    @Binding var song: Song?
    @State private var isChoosing = false
    /// True while a song is being added, so nobody makes the video without it.
    @Binding var isCopying: Bool
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let song {
                HStack(spacing: 10) {
                    Image(systemName: "music.note").foregroundStyle(Color.brass).accessibilityHidden(true)
                    Text(song.name).font(.subheadline.weight(.semibold)).lineLimit(2).accessibilityLabel("Music: \(song.name)")
                    Spacer(minLength: 0)
                    Button { self.song = nil } label: {
                        Image(systemName: "xmark").font(.footnote.weight(.bold)).frame(width: 44, height: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityLabel("Remove music")
                }
            } else {
                Button { isChoosing = true } label: {
                    Label(isCopying ? "Adding…" : "Add your own music", systemImage: "music.note")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color.lift, in: .rect(cornerRadius: Radius.control))
                        .contentShape(.rect(cornerRadius: Radius.control))
                }
                .buttonStyle(PressableButtonStyle()).disabled(isCopying)
            }
            Text("From Files. Use music you have the right to share.").font(.footnote).foregroundStyle(Color.muted)
        }
        .cardSurface()
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.audio]) { result in
            guard case .success(let url) = result else { return }
            isCopying = true
            Task {
                if let made = await Song.copy(url) { song = made } else { failed = true }
                isCopying = false
            }
        }
        .popup { $0.alert("Couldn't add that song", isPresented: $failed) { Button("OK", role: .cancel) {}.keyboardShortcut(.defaultAction) } message: {
            Text("It may be protected or damaged. Try another file.")
        } }
    }
}
