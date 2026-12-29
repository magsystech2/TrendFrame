import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// A song someone chose, copied so it stays while it is needed.
struct Song: Equatable, Sendable {
    let file: SetClipFile
    let name: String
    /// Set for the tunes that come with TrendFrame.
    var tune: Tune?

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

/// Puts music under a video: one of TrendFrame's tunes, or the user's own.
struct MusicCard: View {
    @Binding var song: Song?
    /// Whether the preview is heard. A tune plays by itself, so the preview goes quiet for it.
    var isHeard: Binding<Bool> = .constant(false)
    /// Said under the heading, when a tune does more than play.
    var note: String?
    @State private var isChoosing = false
    /// True while a song is being added, so nobody makes the video without it.
    @Binding var isCopying: Bool
    @State private var failed = false
    @State private var player = TunePlayer.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Music").font(.display(.title3)).accessibilityAddTraits(.isHeader)
                if let note { Text(note).font(.footnote).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true) }
            }
            row(Tune.everyday)
            Text("South Indian").font(.subheadline.weight(.semibold)).foregroundStyle(Color.muted).accessibilityAddTraits(.isHeader)
            row(Tune.southIndian)
            if let song, song.tune == nil {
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
            Text("The tunes were made for TrendFrame, so you can share videos with them. From Files, use music you have the right to share.")
                .font(.footnote).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
        }
        .cardSurface()
        .onChange(of: scenePhase) { _, now in if now != .active { player.stop() } }
        .onDisappear { player.stop() }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.audio]) { result in
            guard case .success(let url) = result else { return }
            isCopying = true
            player.stop()
            Task {
                if let made = await Song.copy(url) { song = made } else { failed = true }
                isCopying = false
            }
        }
        .popup { $0.alert("Couldn't add that song", isPresented: $failed) { Button("OK", role: .cancel) {}.keyboardShortcut(.defaultAction) } message: {
            Text("It may be protected or damaged. Try another file.")
        } }
    }

    /// A row to slide through. With very large text, a list.
    @ViewBuilder private func row(_ tunes: [Tune]) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: 10) { ForEach(tunes) { pill($0, wide: true) } }
        } else {
            ScrollViewReader { view in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) { ForEach(tunes) { pill($0) } }
                }
                .contentMargins(.horizontal, 16, for: .scrollContent)
                .padding(.horizontal, -16)
                // The chosen one is never left half behind the edge.
                .onChange(of: song?.tune, initial: true) { _, now in
                    guard let now, tunes.contains(now) else { return }
                    withAnimation(reduceMotion ? nil : .snappy) { view.scrollTo(now, anchor: .center) }
                }
            }
        }
    }

    private func pill(_ tune: Tune, wide: Bool = false) -> some View {
        let isOn = song?.tune == tune
        return Button {
            if isOn { song = nil; player.stop(); return }
            guard let made = tune.song() else { failed = true; return }
            isHeard.wrappedValue = false
            song = made
            player.play(tune)
        } label: {
            Label {
                Text(tune.name)
            } icon: {
                Image(systemName: isOn ? (player.playing == tune ? "speaker.wave.2.fill" : "checkmark") : tune.symbol)
                    .symbolEffect(.variableColor.iterative, isActive: player.playing == tune && !reduceMotion)
                    .frame(minWidth: 20)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(isOn ? Color.onBrand : Color.ink)
            .padding(.horizontal, 14)
            .frame(maxWidth: wide ? .infinity : nil, minHeight: 44, alignment: .leading)
            .background(isOn ? Color.brandFill : Color.lift, in: .rect(cornerRadius: Radius.control))
            .contentShape(.rect(cornerRadius: Radius.control))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(isCopying)
        .accessibilityLabel(tune.name)
        .accessibilityValue(tune.mood)
        .accessibilityHint(isOn ? "Takes it off" : "Adds it and plays the start")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
