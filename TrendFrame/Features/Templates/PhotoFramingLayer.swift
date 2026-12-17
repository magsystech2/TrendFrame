import SwiftUI

/// Drag to move and pinch to zoom the photo inside the 9:16 preview, before generating.
///
/// It sits over the preview and is invisible until a finger touches it. While fingers are down it
/// shows the photo itself, still, with a thirds grid and the zoom, and follows them at once (it
/// draws the photo with the framing's window, which is a rect on the GPU: nothing is cropped or
/// re-rendered per touch). Lifting the fingers hands the new framing to `onCommit`, which crops
/// the photo and restarts the motion preview. The still photo stays until the parent says the
/// preview shows the result (`settled` changes) and no finger is down, so the picture never
/// flashes. The framing in flight lives here, so a touch redraws this layer and not the screen.
///
/// A tap passes through to nothing here (the layer has no tap), and a vertical drag that starts on
/// the preview moves the photo, so the page scrolls from everywhere else.
struct PhotoFramingLayer: View {
    /// The whole upright photo the fingers move around. Nil: nothing to frame yet.
    let photo: CGImage?
    /// The framing the preview shows now.
    let framing: PhotoFraming
    /// Off for the Sample photo, while a photo loads and while the generation flow covers the screen.
    let isEnabled: Bool
    /// Changes each time the preview shows the committed framing: the still photo can go.
    let settled: Int
    /// True while fingers are down and while the still photo is up; it changes only when that
    /// flips, not on every touch. The parent pauses the motion preview meanwhile.
    @Binding var isLive: Bool
    let onCommit: (PhotoFraming) -> Void

    /// The framing while fingers are down, and until the preview shows it.
    @State private var live: PhotoFraming?
    @GestureState private var isTouching = false
    /// The framing when this gesture began, so every change is worked out from it.
    @State private var start: PhotoFraming?
    /// The last pinch seen: when one finger lifts, the drag goes on and the zoom stays.
    @State private var lastPinch: (scale: Double, anchor: CGPoint)?

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let live, let photo {
                    LiveFramingCanvas(photo: photo, framing: live, size: proxy.size)
                        .transition(.opacity)
                }
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(gesture(size: proxy.size), including: isEnabled && photo != nil ? .all : .none)
            }
            .animation(.easeOut(duration: 0.2), value: live != nil)
        }
        // Fingers up, a cancelled gesture, or the layer turned off mid-gesture (the gesture goes
        // with it): all end here, once.
        .onChange(of: isTouching) { was, now in
            if was, !now { finish() }
        }
        .onChange(of: live != nil) { _, now in isLive = now }
        // SwiftUI rebuilds this layer (and its state) when the cropped photo replaces the preview.
        // A fresh layer has nothing in flight, so the screen must not keep waiting for the old one.
        .onAppear { isLive = live != nil }
        .onDisappear { isLive = false }
        .onChange(of: settled) { _, _ in
            // The preview shows the committed framing: the still photo goes, unless fingers are
            // already moving it again.
            guard start == nil, let live, Self.isSame(live, framing) else { return }
            self.live = nil
        }
    }

    private func gesture(size: CGSize) -> some Gesture {
        SimultaneousGesture(DragGesture(minimumDistance: 2), MagnifyGesture())
            .updating($isTouching) { _, touching, _ in touching = true }
            .onChanged { value in
                guard let photo, size.width > 0, size.height > 0 else { return }
                let from = start ?? framing
                if start == nil { start = from }
                if let pinch = value.second {
                    lastPinch = (Double(pinch.magnification), CGPoint(x: pinch.startAnchor.x, y: pinch.startAnchor.y))
                }
                let drag = value.first?.translation ?? .zero
                let pinch = lastPinch
                live = from.adjusted(photoSize: CGSize(width: photo.width, height: photo.height),
                                     drag: CGSize(width: drag.width / size.width, height: drag.height / size.height),
                                     magnification: pinch?.scale ?? 1,
                                     anchor: pinch?.anchor ?? CGPoint(x: 0.5, y: 0.5))
            }
    }

    /// Fingers are up (or the gesture was cancelled): keep what was framed.
    private func finish() {
        guard start != nil else { return } // nothing in flight: already settled
        defer { start = nil; lastPinch = nil }
        guard let result = live else { return }
        if Self.isSame(result, framing) || (result.isIdentity && framing.isIdentity) {
            live = nil // nothing changed, so the preview won't change either: nothing to wait for
            return
        }
        onCommit(result)
        // The preview replaces itself when the new crop is ready. If it somehow does not, the
        // still photo must not stay up: after a moment it goes, unless fingers are down again.
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            if start == nil, live == result { live = nil }
        }
    }

    private static func isSame(_ a: PhotoFraming, _ b: PhotoFraming) -> Bool {
        abs(a.zoom - b.zoom) < 0.001 && abs(a.centerX - b.centerX) < 0.0005 && abs(a.centerY - b.centerY) < 0.0005
    }
}

/// The photo drawn so that `framing`'s window fills `size`, over black, with a thirds grid and the zoom.
private struct LiveFramingCanvas: View {
    let photo: CGImage
    let framing: PhotoFraming
    let size: CGSize

    var body: some View {
        let photoSize = CGSize(width: photo.width, height: photo.height)
        let window = framing.window(photoSize: photoSize)
        let zoom = framing.zoom(photoSize: photoSize)

        ZStack(alignment: .bottom) {
            Canvas { context, canvasSize in
                context.fill(Path(CGRect(origin: .zero, size: canvasSize)), with: .color(.black))
                guard window.width > 0 else { return }
                // Each photo pixel covers `scale` points; the window's corner goes to the frame's.
                let scale = canvasSize.width / window.width
                let rect = CGRect(x: -window.minX * scale, y: -window.minY * scale,
                                  width: photoSize.width * scale, height: photoSize.height * scale)
                context.draw(context.resolve(Image(decorative: photo, scale: 1)), in: rect)
                // Rule of thirds.
                var grid = Path()
                for i in 1...2 {
                    let x = canvasSize.width * CGFloat(i) / 3, y = canvasSize.height * CGFloat(i) / 3
                    grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: canvasSize.height))
                    grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: canvasSize.width, y: y))
                }
                context.stroke(grid, with: .color(.white.opacity(0.4)), lineWidth: 0.75)
            }

            Text(zoom.formatted(.number.precision(.fractionLength(1))) + "×")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.black.opacity(0.55), in: Capsule())
                .padding(.bottom, 14)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
