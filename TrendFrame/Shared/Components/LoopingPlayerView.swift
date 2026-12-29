import AVFoundation
import CoreMedia
import Foundation
#if canImport(UIKit)
import SwiftUI
import UIKit
#endif

#if canImport(UIKit)

// MARK: - The view

/// An endlessly looping, aspect-fill video player with no chrome, muted unless told otherwise.
/// It plays only while `isPlaying` is true and the view is on screen.
///
/// - **Finish composition** (§3.2, §9.3). With a `videoComposition`, every frame is drawn
///   through it: the editor preview and a card whose finish is rendering play the master this
///   way. It goes on the template item and on every item `AVPlayerLooper` plays. Keep passing
///   the same object while the same `FinishRendererBox` draws the finish: a different object,
///   like a different `url`, loads a new player.
/// - **Edits.** The composition's handler reads its box on every frame, so a renderer swapped
///   into the box draws the frames after it. To show it on the frame on screen too, paused or
///   playing, change `refreshToken` after the swap, or call `controller?.refresh()`.
/// - **Poster.** A player that loads paused (Reduce Motion, autoplay off) opens on
///   `pausedPosterTime`, the rest frame, instead of frame 0, and nothing shows until it is
///   there. A player paused later stays where it is.
/// - **Swaps.** On a new `url` or composition the old picture stays up until the new player
///   has a frame at the same moment, then dissolves into it (0.3 s, 0.2 s under Reduce
///   Motion). That is how a pending card turns into the finished file without a flash.
struct LoopingPlayerView: UIViewRepresentable {
    let url: URL
    var isPlaying = true
    var videoComposition: AVVideoComposition? = nil
    var pausedPosterTime: CMTime? = nil
    var refreshToken: AnyHashable? = nil
    var controller: LoopingPlayerController? = nil
    var isMuted = true

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.isMuted = isMuted
        view.wantsPlayback = isPlaying
        view.posterTime = pausedPosterTime
        view.refreshToken = refreshToken
        view.load(url, composition: videoComposition)
        controller?.view = view
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        view.posterTime = pausedPosterTime
        view.isMuted = isMuted
        view.wantsPlayback = isPlaying
        if view.currentURL != url || view.currentComposition !== videoComposition {
            view.refreshToken = refreshToken
            view.load(url, composition: videoComposition)
        } else if view.refreshToken != refreshToken {
            view.refreshToken = refreshToken
            view.refresh()
        }
        controller?.view = view
    }

    static func dismantleUIView(_ view: PlayerView, coordinator: ()) {
        view.stop()
    }

    final class PlayerView: UIView {
        private(set) var currentURL: URL?
        private(set) var currentComposition: AVVideoComposition?
        /// Where a player that loads paused opens.
        var posterTime: CMTime?
        /// The last `refreshToken` seen; a new one redraws the frame on screen.
        var refreshToken: AnyHashable?

        var wantsPlayback = true {
            didSet { if wantsPlayback != oldValue { updatePlayback() } }
        }

        var isMuted = true {
            didSet { if isMuted != oldValue { updatePlayback() } }
        }

        /// The newest player.
        private var current: Slot?
        /// The picture on screen until `current` has its first frame (a swap).
        private var outgoing: Slot?
        /// Old pictures dissolving over the new one.
        private var fading: [Slot] = []
        /// Black over a first player that opens on its poster, until the poster is there: an
        /// item shows frame 0 if it gets drawn before the poster seek lands.
        private let curtain = UIView()

        override init(frame: CGRect) {
            super.init(frame: frame)
            clipsToBounds = true
            curtain.backgroundColor = .black
            curtain.isHidden = true
            curtain.isUserInteractionEnabled = false
            curtain.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(curtain)
            // iOS pauses video when the app goes to the background; pick up again on return.
            NotificationCenter.default.addObserver(
                self, selector: #selector(willEnterForeground),
                name: UIApplication.willEnterForegroundNotification, object: nil
            )
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        /// Plays `url`, through `composition` when there is one. On a swap the picture on screen
        /// stays until the new player has a frame at the same moment.
        func load(_ url: URL, composition: AVVideoComposition?) {
            currentURL = url
            currentComposition = composition
            // The picture on screen: the current player once shown, else the one it was
            // replacing. A player that never got on screen is dropped.
            if let current, current.isShown {
                outgoing?.retire()
                outgoing = current
            } else {
                current?.retire()
            }
            // A swap starts at the moment on screen, so the dissolve shows one moment. A first
            // load starts at 0, or on the poster when it loads paused.
            let start = outgoing?.playback.currentTime ?? (wantsPlayback ? nil : posterTime)
            let slot = Slot(playback: LoopingPlayback(url: url, videoComposition: composition, startTime: start))
            slot.view.frame = bounds
            slot.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            // Under the old picture, which dissolves once the new one is ready; or under the
            // curtain, which lifts once the poster is there.
            insertSubview(slot.view, belowSubview: outgoing?.view ?? curtain)
            current = slot

            if outgoing != nil {
                // Revealed once it has drawn a frame at the start moment.
                slot.whenReady(needsFrame: true) { [weak self, weak slot] in
                    guard let self, let slot else { return }
                    self.reveal(slot)
                }
            } else if start != nil {
                // Revealed once the poster seek has landed: whatever it draws from then on is
                // the poster.
                curtain.frame = bounds
                curtain.isHidden = false
                bringSubviewToFront(curtain)
                slot.whenReady(needsFrame: false) { [weak self, weak slot] in
                    guard let self, let slot else { return }
                    self.reveal(slot)
                }
            } else {
                // Nothing to cover and nothing to wait for: it shows its first frame as soon as
                // it has one.
                curtain.isHidden = true
                slot.isShown = true
                updatePlayback()
                return
            }
            // A file that never gets ready mustn't hold the old picture or the curtain for good.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak slot] in
                guard let self, let slot, !slot.isShown else { return }
                self.reveal(slot)
            }
        }

        /// Draws the frame on screen again, after a new renderer went into the composition's box.
        func refresh() {
            for slot in liveSlots { slot.playback.refresh() }
        }

        /// Shows `time` (zero tolerance), keeping the play state.
        func seek(to time: CMTime) {
            for slot in [outgoing, current].compactMap({ $0 }) { slot.playback.seek(to: time) }
        }

        /// Where the picture on screen is.
        var currentTime: CMTime? {
            let shown = current?.isShown == true ? current : (outgoing ?? current)
            return shown?.playback.currentTime
        }

        func stop() {
            for slot in liveSlots { slot.retire() }
            fading = []
            outgoing = nil
            current = nil
            curtain.isHidden = true
        }

        private var liveSlots: [Slot] { fading + [outgoing, current].compactMap { $0 } }

        /// The new player is ready: bring it in sync with the old picture, start it if it should
        /// play, and dissolve the old picture (or lift the curtain) over it.
        private func reveal(_ slot: Slot) {
            guard current === slot, !slot.isShown else { return }
            slot.isShown = true
            guard let old = outgoing else {
                curtain.isHidden = true
                updatePlayback()
                return
            }
            outgoing = nil
            fading.append(old)
            let dissolve: @MainActor @Sendable () -> Void = { [weak self] in
                guard let self else { return old.retire() }
                self.updatePlayback()
                UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0.2 : 0.3, delay: 0,
                               options: [.curveEaseInOut, .allowUserInteraction]) {
                    old.view.alpha = 0
                } completion: { [weak self] _ in
                    old.retire()
                    self?.fading.removeAll { $0 === old }
                }
            }
            if wantsPlayback, window != nil {
                // The old picture kept playing while the new one loaded: catch up first.
                slot.playback.seek(to: old.playback.currentTime, completion: dissolve)
            } else {
                dissolve()
            }
        }

        /// Pause while off screen (e.g. another tab is showing), resume when shown again.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            updatePlayback()
        }

        @objc private func willEnterForeground() {
            updatePlayback()
            // A paused composed frame may have been dropped while in the background.
            if !wantsPlayback { refresh() }
        }

        private func updatePlayback() {
            let play = wantsPlayback && window != nil
            for slot in liveSlots {
                // Only the picture on screen is heard, never one that is loading or dissolving.
                slot.playback.player.isMuted = isMuted || slot !== current || !slot.isShown
                // A player still loading under the old picture starts once it is revealed; the
                // old one plays on until it has dissolved.
                if play, slot.isShown || slot !== current {
                    slot.playback.play()
                } else {
                    slot.playback.pause()
                }
            }
        }
    }

    /// One player and its picture.
    @MainActor
    private final class Slot {
        let playback: LoopingPlayback
        let view = PlayerLayerView()
        /// On screen: revealed, or a first player with nothing to wait for.
        var isShown = false
        private var ready: (() -> Void)?
        private var needsFrame = false
        private var readyObservation: NSKeyValueObservation?

        init(playback: LoopingPlayback) {
            self.playback = playback
            view.playerLayer.player = playback.player
            view.playerLayer.videoGravity = .resizeAspectFill
        }

        /// Calls `action` once the start seek has landed and, with `needsFrame`, the picture
        /// has a frame to show.
        func whenReady(needsFrame: Bool, _ action: @escaping () -> Void) {
            ready = action
            self.needsFrame = needsFrame
            playback.onSettled = { [weak self] in self?.checkReady() }
            if needsFrame {
                readyObservation = view.playerLayer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] _, _ in
                    Task { @MainActor in self?.checkReady() }
                }
            }
            checkReady()
        }

        private func checkReady() {
            guard let ready, playback.isSettled, !needsFrame || view.playerLayer.isReadyForDisplay else { return }
            self.ready = nil
            readyObservation = nil
            ready()
        }

        func retire() {
            ready = nil
            readyObservation = nil
            playback.stop()
            view.playerLayer.player = nil
            view.removeFromSuperview()
        }
    }

    /// One player's picture: a view whose layer is the `AVPlayerLayer`, so it resizes with the
    /// card, as in the Result screen's card morph.
    final class PlayerLayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

/// Commands for a `LoopingPlayerView` that aren't state: draw the frame on screen again, or
/// show a moment. Keep one per player in the screen's state or model and pass it to the view;
/// commands sent before the view exists do nothing.
///
/// The editor (§9.1, §9.3): after swapping a renderer into its box, `refresh()` (or change the
/// view's `refreshToken`); when typing starts, pause and `seek(to:)` the rest frame; when the
/// keyboard closes, `seek(to: .zero)` and play.
@MainActor
final class LoopingPlayerController {
    fileprivate weak var view: LoopingPlayerView.PlayerView?

    init() {}

    /// Draws the frame on screen again through the composition (§9.3), paused or playing.
    func refresh() {
        view?.refresh()
    }

    /// Shows `time` with zero tolerance; a playing player plays on from there.
    func seek(to time: CMTime) {
        view?.seek(to: time)
    }

    /// Where the picture on screen is; nil before the view exists.
    var currentTime: CMTime? { view?.currentTime }
}

#endif

// MARK: - The player

/// One file looping in a muted `AVQueuePlayer`, every frame optionally drawn through a video
/// composition: the player behind `LoopingPlayerView`. It has no UIKit, so the macOS test
/// program (`finish-tests/players`) plays it.
///
/// - **The composition** goes on the template item and, once `AVPlayerLooper` has made them, on
///   every item it plays (risk §14.2). The looper makes its items a few milliseconds after it
///   is created, once the file is open, so nothing that needs an item happens before that: the
///   composition, `prepareItem`, and the seek to the start time all wait for it. (A seek sent
///   earlier finds no item: it fails at once and the player opens on frame 0.) An item that
///   ever turns up without the composition gets it back when it becomes current.
/// - **`refresh()`** draws the frame on screen again after a renderer swap (§9.3): it gives the
///   current item a copy of its composition, which drops the frames it has already drawn, then
///   seeks to the same time with zero tolerance. Measured on macOS: a seek alone keeps the old
///   frame; the copy alone redraws a paused frame, but while playing in the last ~0.6 s of a
///   loop it leaves the rest of that loop and the next loop's first ~0.2 s with the old
///   finish; copying onto the queued items instead stalls the next loop. Copy plus seek
///   redraws in 10-45 ms, paused or playing.
/// - **Device check S2** (`AVPlayerLooper` copies keep the composition over 3 loops) has a
///   fallback: `LoopMode.seekToStart`, one item that seeks back to 0 at its end.
@MainActor
final class LoopingPlayback {
    enum LoopMode: Sendable {
        /// `AVPlayerLooper`: gapless. The default.
        case looper
        /// One item that seeks back to 0 at its end, with a short hitch there: the fallback of
        /// device check S2, should a device ever play a looped copy without its composition.
        case seekToStart
    }

    /// How new players loop.
    static var loopMode = LoopMode.looper

    let url: URL
    /// Without the system's own choice of captions, which it can draw over a muted video.
    let player: AVQueuePlayer = {
        let player = AVQueuePlayer()
        player.appliesMediaSelectionCriteriaAutomatically = false
        return player
    }()
    let videoComposition: AVVideoComposition?
    private(set) var looper: AVPlayerLooper?
    /// The fallback's one item.
    private var singleItem: AVPlayerItem?

    /// Whether the items are in: the looper has made them (at once for the fallback).
    private(set) var hasItems = false
    /// Whether the items are in and the seek to the start time has landed (at once without
    /// one): from then on the player draws the start frame, never frame 0 first.
    private(set) var isSettled = false
    /// Called once, when `isSettled` turns true.
    var onSettled: (() -> Void)?

    /// Called with each item before it plays or seeks.
    private var prepareItem: ((AVPlayerItem) -> Void)?
    /// Where to start once the items are in: the start time, or the latest seek asked for
    /// before then, and that seek's completions.
    private var pendingStart: CMTime?
    private var pendingCompletions: [@MainActor @Sendable () -> Void] = []
    /// The latest seek's target until it lands, so a refresh during a seek keeps it.
    private var seekTarget: CMTime?
    private var seekCount = 0
    private var statusObservation: NSKeyValueObservation?
    private var currentItemObservation: NSKeyValueObservation?
    private var endObserver: PlaybackEndObserver?

    /// Starts paused, on `startTime` (zero tolerance) or at 0. `loopMode` defaults to the
    /// app-wide `LoopingPlayback.loopMode`. `prepareItem` sees every item the player will play,
    /// before it plays or seeks: the macOS test attaches its video outputs there.
    init(url: URL, videoComposition: AVVideoComposition?, startTime: CMTime? = nil, loopMode: LoopMode? = nil,
         prepareItem: ((AVPlayerItem) -> Void)? = nil) {
        self.url = url
        self.videoComposition = videoComposition
        self.prepareItem = prepareItem
        if let startTime, startTime.isNumeric, startTime > .zero { pendingStart = startTime }
        player.isMuted = true
        // A silent preview loop shouldn't keep the screen awake.
        player.preventsDisplaySleepDuringVideoPlayback = false

        let template = AVPlayerItem(url: url)
        template.videoComposition = videoComposition
        switch loopMode ?? Self.loopMode {
        case .looper:
            let looper = AVPlayerLooper(player: player, templateItem: template)
            self.looper = looper
            if looper.status == .ready {
                itemsArrived()
            } else {
                statusObservation = looper.observe(\.status, options: [.new]) { [weak self] _, _ in
                    Task { @MainActor in self?.looperStatusChanged() }
                }
            }
            currentItemObservation = player.observe(\.currentItem, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.restoreComposition() }
            }
        case .seekToStart:
            player.actionAtItemEnd = .none
            player.insert(template, after: nil)
            singleItem = template
            endObserver = PlaybackEndObserver(item: template) { [weak self] in
                Task { @MainActor in self?.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) }
            }
            itemsArrived()
        }
    }

    /// The items that play: the looper's copies, or the fallback's one item. Empty until the
    /// looper has made them (`hasItems`).
    var items: [AVPlayerItem] {
        looper?.loopingPlayerItems ?? singleItem.map { [$0] } ?? []
    }

    /// Where the player is, or where it is seeking to.
    var currentTime: CMTime {
        guard hasItems else { return pendingStart ?? .zero }
        return seekTarget ?? player.currentTime()
    }

    func play() {
        if player.rate == 0 { player.play() }
    }

    func pause() {
        player.pause()
    }

    /// Shows `time` with zero tolerance; `completion` runs once the latest seek lands. Before
    /// the items are in, it becomes the start time.
    func seek(to time: CMTime, completion: (@MainActor @Sendable () -> Void)? = nil) {
        let target = time.isNumeric && time > .zero ? time : .zero
        guard hasItems else {
            pendingStart = target
            if let completion { pendingCompletions.append(completion) }
            return
        }
        seekCount += 1
        let count = seekCount
        seekTarget = target
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if count == self.seekCount {
                    self.seekTarget = nil
                    self.settle()
                }
                completion?()
            }
        }
    }

    /// Draws the frame on screen again through the composition: a copy of it on the current
    /// item, then a zero-tolerance seek to the same time (see the type's notes). Nothing has
    /// been drawn before the items are in, so there is nothing to redraw then.
    func refresh() {
        guard hasItems, videoComposition != nil, let item = player.currentItem,
              let shown = item.videoComposition ?? videoComposition,
              let copy = shown.mutableCopy() as? AVVideoComposition
        else { return }
        item.videoComposition = copy
        seek(to: currentTime)
    }

    func stop() {
        onSettled = nil
        prepareItem = nil
        pendingCompletions = []
        player.pause()
        looper?.disableLooping()
        statusObservation = nil
        currentItemObservation = nil
        endObserver = nil
        player.removeAllItems()
    }

    private func looperStatusChanged() {
        guard let looper, !hasItems else { return }
        switch looper.status {
        case .ready:
            itemsArrived()
        case .failed:
            // The file can't be played: nothing will ever show, so nothing should wait for it.
            statusObservation = nil
            settle()
        default:
            break
        }
    }

    /// The items are in: give each the composition and to `prepareItem`, then open on the
    /// start frame.
    private func itemsArrived() {
        guard !hasItems else { return }
        hasItems = true
        statusObservation = nil
        for item in items {
            if let videoComposition { item.videoComposition = videoComposition }
            prepareItem?(item)
        }
        prepareItem = nil
        let completions = pendingCompletions
        pendingCompletions = []
        if let start = pendingStart {
            pendingStart = nil
            seek(to: start) { completions.forEach { $0() } }
        } else {
            settle()
            completions.forEach { $0() }
        }
    }

    private func settle() {
        guard !isSettled else { return }
        isSettled = true
        onSettled?()
        onSettled = nil
    }

    /// An item playing without the composition gets it back.
    private func restoreComposition() {
        guard hasItems, let videoComposition else { return }
        for item in items + [player.currentItem].compactMap({ $0 }) where item.videoComposition == nil {
            item.videoComposition = videoComposition
        }
    }
}

/// Watches an item play to its end (the fallback loop); stops watching when released.
private final class PlaybackEndObserver {
    private let token: NSObjectProtocol

    init(item: AVPlayerItem, using block: @escaping @Sendable () -> Void) {
        token = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item,
                                                       queue: .main) { _ in block() }
    }

    deinit {
        NotificationCenter.default.removeObserver(token)
    }
}
