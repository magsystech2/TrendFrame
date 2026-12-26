import AVFoundation
import CoreMedia
import Foundation
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif

// MARK: - What a card plays

/// What a clip's player card plays (§3.3, §9.3).
///
/// Outside the editor a clip plays **the finished file** that Share and Save use, so what is on
/// screen is always what gets shared. The one exception is a clip whose finish is rendering right
/// now: its card plays the master through the pending finish's live composition, drawn by the
/// same `ClipFinish`, flags and code as the export in flight, and swaps to the file once the job
/// has saved it. `FinishCoordinator.previewSource(for:)` hands out the composed source.
enum PlaybackSource: Equatable, Sendable {
    /// The finished file: `clip.videoURL`.
    case file(URL)
    /// The clip's master drawn through `box`'s renderer. The box holds the job's preview
    /// renderer, built at `FinishComposition.previewRenderSize(for: info)`; `info` describes the
    /// master.
    case composed(master: URL, box: FinishRendererBox, info: MasterInfo)

    /// The file the player opens: the finished file, or the master.
    var url: URL {
        switch self {
        case .file(let url): url
        case .composed(let master, _, _): master
        }
    }

    /// Whether the card draws the finish live (a pending finish).
    var isComposed: Bool {
        if case .composed = self { return true }
        return false
    }

    /// What a composed source draws now: its box's renderer, by identity and by what it draws
    /// (an address can be reused once a renderer is gone); nil for a file. When it changes,
    /// frames drawn from then on show the new finish, and a paused frame needs a refresh
    /// (`LoopingPlayerView.refreshToken`).
    var drawing: AnyHashable? {
        guard case .composed(_, let box, _) = self else { return nil }
        let renderer = box.renderer
        return AnyHashable([AnyHashable(ObjectIdentifier(renderer)), AnyHashable(renderer.finish),
                            AnyHashable(renderer.drawsWatermark)])
    }

    /// The live composition a `.composed` source plays through, at the preview render size:
    /// `FinishComposition.make` with a handler that reads `box` on every frame, so a renderer
    /// swapped into the box draws the next frame. nil for a file, which plays as it is.
    func makeComposition() async throws -> AVVideoComposition? {
        guard case let .composed(master, box, info) = self else { return nil }
        return try await FinishComposition.make(
            asset: AVURLAsset(url: master), master: info,
            renderSize: FinishComposition.previewRenderSize(for: info),
            renderer: { box.renderer })
    }

    /// The video's frame grid: the master's for a composed source; read from the file for a
    /// file. A finished file has its master's frame count and timing.
    func videoInfo() async throws -> MasterInfo {
        switch self {
        case .file(let url): try await MasterInfo.load(AVURLAsset(url: url))
        case .composed(_, _, let info): info
        }
    }

    /// Two sources are the same when they play the same file the same way: the same file, or
    /// the same master through the same box (compared by identity: the box's renderer changes
    /// over time, the box does not).
    static func == (lhs: PlaybackSource, rhs: PlaybackSource) -> Bool {
        switch (lhs, rhs) {
        case let (.file(a), .file(b)):
            return a == b
        case let (.composed(masterA, boxA, infoA), .composed(masterB, boxB, infoB)):
            return masterA == masterB && boxA === boxB
                && infoA.naturalSize == infoB.naturalSize && infoA.frameCount == infoB.frameCount
                && CMTimeCompare(infoA.frameDuration, infoB.frameDuration) == 0 && infoA.hasAudio == infoB.hasAudio
        default:
            return false
        }
    }
}

// MARK: - The rest frame

/// Where a paused card rests (§9.3 `pausedPosterTime`, device check S4): the frame the clip's
/// thumbnail shows, never frame 0.
///
/// That is `FinishExporter.restSeconds`: the template's thumbnail moment, but never before the
/// text has settled nor inside the loop's out-fade, over the video's own length N / fps, at
/// frame round(t × fps). The length comes from the video's track, not from `Clip.duration`
/// (the template's 5.16 s is a 155-frame, 5.167 s master), which is why this is a rule and not
/// a number: `time(for:info:)` resolves it once the video's frame grid is known.
struct PlaybackRest: Equatable, Sendable {
    /// The finish the clip's file shows. A composed source rests on its pending finish's rest
    /// frame instead, the one the thumbnail will show once it lands.
    var finish: ClipFinish
    /// The template's thumbnail moment, normalized (`MotionEngine.thumbnailTime(for:)`); 0.5 for
    /// a template no longer in the catalog.
    var thumbnailTime: Double

    init(finish: ClipFinish, thumbnailTime: Double) {
        self.finish = finish
        self.thumbnailTime = thumbnailTime
    }

    /// The rest frame of `clip`'s file.
    init(clip: Clip) {
        self.init(finish: clip.finish, thumbnailTime: Self.thumbnailTime(templateID: clip.templateID))
    }

    /// The template's thumbnail moment, as the finish jobs snapshot it.
    static func thumbnailTime(templateID: String) -> Double {
        TemplateCatalog.template(id: templateID).map { MotionEngine.thumbnailTime(for: $0.modelConfig) } ?? PhotoSet.steadyTime(templateID: templateID)
    }

    /// `FinishExporter.restSeconds`: the rest time of `finish` over a video `clipSeconds` long.
    static func seconds(finish: ClipFinish, clipSeconds: Double, thumbnailTime: Double) -> Double {
        let graphemes = finish.text.map { $0.content.count } ?? 0
        let settle = finish.text.map { TextAnimation.settleSeconds($0.animation, graphemes: graphemes) } ?? 0
        return TextAnimation.restSeconds(clipSeconds: clipSeconds, thumbnailTime: thumbnailTime, settle: settle)
    }

    /// The poster of `source`, whose video has the frame grid `info`: the start of the rest
    /// frame, the very frame the thumbnail renders.
    func time(for source: PlaybackSource, info: MasterInfo) -> CMTime {
        var shownFinish = finish
        if case .composed(_, let box, _) = source { shownFinish = box.renderer.finish }
        let seconds = Self.seconds(finish: shownFinish, clipSeconds: info.seconds, thumbnailTime: thumbnailTime)
        return info.time(ofFrame: info.frameIndex(at: CMTime(seconds: seconds, preferredTimescale: 90_000)))
    }
}

#if canImport(UIKit)

// MARK: - The card

/// Rounded 9:16 looping player + optional safe-zone overlay, on Result and in History.
/// Tap to pause or play. It starts paused when Reduce Motion or "Auto-Play Video Previews" is
/// off, since several templates spin, zoom or flash, and then rests on the rest frame (the
/// frame the thumbnail shows) rather than frame 0.
///
/// It plays a `PlaybackSource` (§3.3, §9.3): the clip's finished file, or while the clip's
/// finish renders, its master through the pending finish (`FinishCoordinator.previewSource`).
/// A composed source shows once its composition is built, so the picture before it stays up
/// until then and the bare master never flashes. When the source changes (file → pending →
/// file) the player dissolves into the new one at the same moment of the loop.
struct ClipPlayerCard: View {
    let source: PlaybackSource
    /// Where a paused card rests; nil rests on frame 0.
    var restTime: PlaybackRest?
    var showSafeZones: Bool
    /// Names the video to VoiceOver: "<title> video preview".
    var title: String
    private var isWide = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// nil until the user taps; then their choice wins over the autoplay default.
    @State private var userWantsPlayback: Bool?
    /// What the player shows. A new source takes its place once it is ready to load.
    @State private var shown: Shown?
    @State private var hasSound = false
    @State private var isHeard = false

    /// A source, its composition (nil for a file) and its poster.
    private struct Shown {
        let source: PlaybackSource
        let composition: AVVideoComposition?
        let poster: CMTime?
    }

    init(source: PlaybackSource, restTime: PlaybackRest?, showSafeZones: Bool, title: String) {
        self.source = source
        self.restTime = restTime
        self.showSafeZones = showSafeZones
        self.title = title
    }

    /// The card for `clip`: `source` while its finish renders (pass
    /// `coordinator.previewSource(for: clip)`), else its finished file, resting on the frame
    /// its thumbnail shows. Everything is read from the clip here, so the card never touches
    /// the model again.
    init(clip: Clip, source: PlaybackSource? = nil, showSafeZones: Bool) {
        self.init(source: source ?? .file(clip.videoURL), restTime: PlaybackRest(clip: clip),
                  showSafeZones: showSafeZones, title: clip.name)
        isWide = clip.isWide
    }

    private var isPlaying: Bool {
        userWantsPlayback ?? (!reduceMotion && UIAccessibility.isVideoAutoplayEnabled)
    }

    var body: some View {
        ZStack {
            Color.black
            if let shown {
                // A new renderer in the same box redraws the frame on screen, paused or playing.
                // (The coordinator gives each pending finish its own box, so that is a new
                // source and a new player; this keeps a reused box correct too.)
                LoopingPlayerView(url: shown.source.url, isPlaying: isPlaying,
                                  videoComposition: shown.composition, pausedPosterTime: shown.poster,
                                  refreshToken: shown.source.drawing, isMuted: !isHeard)
            }
        }
        .task(id: source) { await show(source) }
        .task(id: source.url) { hasSound = (try? await AVURLAsset(url: source.url).loadTracks(withMediaType: .audio))?.isEmpty == false }
        .overlay {
            if showSafeZones, !isWide {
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
        .aspectRatio(isWide ? 16 / 9 : 9 / 16, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .onTapGesture(perform: togglePlayback)
        .shadow(color: .black.opacity(0.25), radius: 24, y: 14)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) video preview")
        .accessibilityValue(isPlaying ? "Playing" : "Paused")
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(isPlaying ? "Double-tap to pause" : "Double-tap to play")
        .accessibilityAction(.default, togglePlayback)
        // After the card's own label, so VoiceOver still finds it.
        .overlay(alignment: .topTrailing) { if hasSound { SoundButton(isOn: $isHeard).padding(8) } }
    }

    /// Puts `source` on screen. A playing file goes up at once. A composed source first builds
    /// its composition (a few milliseconds), and a paused one first reads its video's frame
    /// grid for the poster. A master that can't be read keeps the picture there is.
    private func show(_ source: PlaybackSource) async {
        guard shown?.source != source else { return }
        if case .file = source, isPlaying || restTime == nil {
            shown = Shown(source: source, composition: nil, poster: nil)
            return
        }
        do {
            let composition = try await source.makeComposition()
            var poster: CMTime?
            if let restTime {
                poster = restTime.time(for: source, info: try await source.videoInfo())
            }
            guard !Task.isCancelled else { return }
            shown = Shown(source: source, composition: composition, poster: poster)
        } catch {
            // An unreadable file still goes up (it shows nothing, as before); an unreadable
            // master keeps the file on screen.
            guard !Task.isCancelled, case .file = source else { return }
            shown = Shown(source: source, composition: nil, poster: nil)
        }
    }

    private func togglePlayback() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { userWantsPlayback = !isPlaying }
    }
}

#endif
