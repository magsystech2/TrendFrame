import AVFoundation
import SwiftUI
import UIKit

/// A muted, endlessly looping, aspect-fill video player with no chrome.
/// It plays only while `isPlaying` is true and the view is on screen.
struct LoopingPlayerView: UIViewRepresentable {
    let url: URL
    var isPlaying = true

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.wantsPlayback = isPlaying
        view.load(url)
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        if view.currentURL != url { view.load(url) }
        view.wantsPlayback = isPlaying
    }

    static func dismantleUIView(_ view: PlayerView, coordinator: ()) {
        view.stop()
    }

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        private var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        private var looper: AVPlayerLooper?
        private(set) var currentURL: URL?

        var wantsPlayback = true {
            didSet { updatePlayback() }
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            // iOS pauses video when the app goes to the background; pick up again on return.
            NotificationCenter.default.addObserver(
                self, selector: #selector(willEnterForeground),
                name: UIApplication.willEnterForegroundNotification, object: nil
            )
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        func load(_ url: URL) {
            currentURL = url
            let player = AVQueuePlayer()
            player.isMuted = true
            // A silent preview loop shouldn't keep the screen awake.
            player.preventsDisplaySleepDuringVideoPlayback = false
            looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
            playerLayer.player = player
            playerLayer.videoGravity = .resizeAspectFill
            updatePlayback()
        }

        func stop() {
            playerLayer.player?.pause()
            looper = nil
            playerLayer.player = nil
        }

        /// Pause while off screen (e.g. another tab is showing), resume when shown again.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            updatePlayback()
        }

        @objc private func willEnterForeground() {
            updatePlayback()
        }

        private func updatePlayback() {
            guard let player = playerLayer.player else { return }
            if wantsPlayback, window != nil {
                player.play()
            } else {
                player.pause()
            }
        }
    }
}
