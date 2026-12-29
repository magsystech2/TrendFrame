import SwiftUI
import UIKit

/// The Compare sheet: the whole photo, Before on the left of a draggable line and After on the
/// right, with pinch zoom to 4× (addendum §D.1, ux.md §2.4 and §10).
///
/// - It is about the photo, not the video: the whole photo (not the 9:16 crop), no motion, no look.
/// - It always shows the dark side of the app, because photos are judged on black.
/// - **Gestures:** one finger anywhere moves the line; two fingers pan; pinch zooms to 4×;
///   double-tap toggles 2.5× and fit. The line stays in screen space while the photos zoom.
/// - **VoiceOver:** the canvas is one adjustable slider ("Before and after", "40 percent
///   before") with "Show Before" and "Show After" actions.
/// - **The same toggles** as the card sit under the canvas, bound to the same session, so the
///   user can switch Colorize on while looking. While a fix runs the After pill says
///   "Restoring…" or "Colorizing…" and the canvas keeps the last good result.
///
/// ```swift
/// .sheet(isPresented: $showCompare) { PhotoCompareView(session: session, look: look) }
/// ```
struct PhotoCompareView: View {
    let session: PhotoSession
    /// The template screen's look, for the note that B&W and Old photo remove color.
    var look: LookID = .original

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The first time ever, the line nudges once to show that it moves.
    @AppStorage("tf.hint.compareNudged") private var hasNudged = false

    @State private var split: CGFloat = 0.5
    @State private var pictures = Pictures()

    /// The two photos, made ready for display off the main thread.
    private struct Pictures {
        var before: CGImage?
        var after: CGImage?
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                canvas
                panel
            }
            .background(Color.black)
            .navigationTitle("Compare")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
        .task(id: session.imageRevision) { await loadPictures() }
        .task(id: pictures.before != nil) { await nudgeOnce() }
    }

    // MARK: Canvas

    private var canvas: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack {
                ZoomableCompareCanvas(before: pictures.before, after: pictures.after, split: $split)
                // The line and its handle, in screen space.
                Rectangle()
                    .fill(.white)
                    .frame(width: 2)
                    .shadow(color: .black.opacity(0.4), radius: 2)
                    .position(x: split * width, y: proxy.size.height / 2)
                    .frame(height: proxy.size.height)
                    .allowsHitTesting(false)
                Image(systemName: "arrow.left.and.right")
                    .font(.body.weight(.bold)).dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .foregroundStyle(.black)
                    .frame(width: 44, height: 44)
                    .background(.white, in: Circle())
                    .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                    .position(x: split * width, y: proxy.size.height / 2)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .topLeading) {
                pill("Before")
                    .opacity(split > 0.22 ? 1 : 0)
                    .padding(12)
            }
            .overlay(alignment: .topTrailing) {
                pill(afterTitle)
                    .opacity(split < 0.78 ? 1 : 0)
                    .padding(12)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: split > 0.22)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: split < 0.78)
            .clipped()
            // One adjustable slider for VoiceOver and Switch Control, with a jump to each end.
            .accessibilityRepresentation {
                Slider(value: $split, in: 0...1, step: 0.1) { Text("Before and after") }
                    .accessibilityLabel("Before and after")
                    .accessibilityValue("\(Int((split * 100).rounded())) percent before")
                    .accessibilityAction(named: "Show Before") { split = 1 }
                    .accessibilityAction(named: "Show After") { split = 0 }
            }
        }
    }

    /// "After", or what is running: the canvas keeps the last good result meanwhile.
    private var afterTitle: String {
        switch session.activity?.fix {
        case .restore?: "Restoring…"
        case .colorize?: "Colorizing…"
        case nil: "After"
        }
    }

    private func pill(_ title: String) -> some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.black.opacity(0.6), in: Capsule())
            // A thin rim, so the pill reads against the black beside a narrow photo.
            .overlay(Capsule().strokeBorder(.white.opacity(0.25), lineWidth: 1))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    // MARK: Panel

    private var panel: some View {
        let content = VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { toggles(fillsWidth: false); Spacer(minLength: 0) }
                VStack(spacing: 8) { toggles(fillsWidth: true) }
            }
            if let status {
                Label(status, systemImage: "info.circle")
                    .font(.footnote.weight(.semibold))
            }
            Text("Drag the line to compare. Pinch to zoom.")
                .font(.footnote)
                .foregroundStyle(Color.muted)
            if let note {
                Label(note, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(Color.muted)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, alignment: .leading)

        return Group {
            if typeSize.isAccessibilitySize {
                // The canvas keeps its room; the panel scrolls.
                ScrollView { content }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: 280)
            } else {
                content
            }
        }
        .background(Color(.systemBackground).opacity(0.001)) // keeps the panel's taps off the canvas
    }

    @ViewBuilder
    private func toggles(fillsWidth: Bool) -> some View {
        PhotoFixToggles.restore(session, fillsWidth: fillsWidth)
        if session.canColorize || session.fixes.colorize {
            PhotoFixToggles.colorize(session, fillsWidth: fillsWidth)
        }
    }

    /// A failure or "already clean" while the sheet is open.
    private var status: String? {
        if let failure = session.failure { return failure.header }
        if session.showsAlreadyClean { return "This photo already looks clean." }
        return nil
    }

    private var note: String? {
        if (session.fixes.colorize || session.appliedFixes.colorize), look.removesColor {
            return "\(look.title) removes color, so Colorize won't show."
        }
        if session.appliedFixes.colorize { return "Colors are an AI guess and may not be accurate." }
        return nil
    }

    // MARK: Loading and the hint

    /// The photo as picked and the current result, decoded for display off the main thread. With
    /// no fix applied, both sides are the same photo.
    private func loadPictures() async {
        let before = session.sourceImage
        let after = session.outputImage ?? before
        let made = await Task.detached(priority: .userInitiated) {
            Pictures(before: before.map(Self.decoded), after: after.map(Self.decoded))
        }.value
        guard !Task.isCancelled else { return }
        // The same bitmap for both sides when nothing is applied: one decode, one picture.
        pictures = made
    }

    nonisolated private static func decoded(_ image: CGImage) -> CGImage {
        UIImage(cgImage: image).preparingForDisplay()?.cgImage ?? image
    }

    /// 0.5 → 0.42 → 0.5 over 0.6 s, once ever, never under Reduce Motion.
    private func nudgeOnce() async {
        guard pictures.before != nil, !hasNudged, !reduceMotion else { return }
        hasNudged = true
        let steps = 12
        for leg in [(0.5, 0.42), (0.42, 0.5)] {
            for i in 1...steps {
                try? await Task.sleep(for: .milliseconds(25))
                guard !Task.isCancelled else { return }
                split = leg.0 + (leg.1 - leg.0) * CGFloat(i) / CGFloat(steps)
            }
        }
    }
}

// MARK: - The zoomable canvas

/// Both photos in one zoomable scroll view; the Before photo is masked to the left of the line,
/// which is kept in screen space as the content zooms and pans.
private struct ZoomableCompareCanvas: UIViewRepresentable {
    let before: CGImage?
    let after: CGImage?
    @Binding var split: CGFloat

    func makeUIView(context: Context) -> CompareScrollView {
        let view = CompareScrollView()
        view.onSplit = { value in
            DispatchQueue.main.async { split = value }
        }
        return view
    }

    func updateUIView(_ view: CompareScrollView, context: Context) {
        view.set(before: before, after: after)
        view.split = split
    }
}

private final class CompareScrollView: UIScrollView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private let content = UIView()
    private let afterView = UIImageView()
    private let beforeView = UIImageView()
    private let maskLayer = CALayer()
    private var imageSize = CGSize.zero
    private var beforeImage: CGImage?
    private var afterImage: CGImage?
    private var laidOutSize = CGSize.zero

    var onSplit: ((CGFloat) -> Void)?
    var split: CGFloat = 0.5 {
        didSet { if split != oldValue { updateMask() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        backgroundColor = .black
        minimumZoomScale = 1
        maximumZoomScale = 4
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        bouncesZoom = true
        // One finger moves the line (below); two fingers pan.
        panGestureRecognizer.minimumNumberOfTouches = 2

        for view in [afterView, beforeView] {
            view.contentMode = .scaleAspectFit
            view.isAccessibilityElement = false
            content.addSubview(view)
        }
        maskLayer.backgroundColor = UIColor.black.cgColor
        beforeView.layer.mask = maskLayer
        addSubview(content)

        let scrub = UILongPressGestureRecognizer(target: self, action: #selector(scrubbed(_:)))
        scrub.minimumPressDuration = 0
        scrub.allowableMovement = .greatestFiniteMagnitude
        scrub.numberOfTouchesRequired = 1
        scrub.delegate = self
        addGestureRecognizer(scrub)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = self
        addGestureRecognizer(doubleTap)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func set(before: CGImage?, after: CGImage?) {
        guard before !== beforeImage || after !== afterImage else { return }
        beforeImage = before
        afterImage = after
        beforeView.image = before.map { UIImage(cgImage: $0) }
        afterView.image = after.map { UIImage(cgImage: $0) }
        let reference = after ?? before
        let size = reference.map { CGSize(width: $0.width, height: $0.height) } ?? .zero
        if size != imageSize {
            imageSize = size
            zoomScale = 1
            laidOutSize = .zero
            setNeedsLayout()
        }
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        if laidOutSize != bounds.size, imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 {
            laidOutSize = bounds.size
            // The photo fits the canvas at zoom 1: the content's own (untransformed) size.
            let fit = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
            let size = CGSize(width: imageSize.width * fit, height: imageSize.height * fit)
            zoomScale = 1
            content.transform = .identity
            content.frame = CGRect(origin: .zero, size: size)
            afterView.frame = content.bounds
            beforeView.frame = content.bounds
            contentSize = size
        }
        centerContent()
        updateMask()
    }

    /// Keeps the photo centered while it is smaller than the canvas.
    private func centerContent() {
        let scaled = CGSize(width: content.frame.width, height: content.frame.height)
        let insetX = max(0, (bounds.width - scaled.width) / 2)
        let insetY = max(0, (bounds.height - scaled.height) / 2)
        let inset = UIEdgeInsets(top: insetY, left: insetX, bottom: insetY, right: insetX)
        if contentInset != inset {
            contentInset = inset
            if zoomScale <= minimumZoomScale + 0.001 { contentOffset = CGPoint(x: -insetX, y: -insetY) }
        }
    }

    /// The mask's right edge in the content's own coordinates: the line is at `split` of the
    /// canvas width in screen space.
    private func updateMask() {
        guard content.bounds.width > 0 else { return }
        let x = (contentOffset.x + split * bounds.width) / max(zoomScale, 0.01)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        maskLayer.frame = CGRect(x: 0, y: 0, width: min(max(x, 0), content.bounds.width), height: content.bounds.height)
        CATransaction.commit()
    }

    // MARK: UIScrollViewDelegate

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { content }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerContent(); updateMask() }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { updateMask() }

    // MARK: Gestures

    @objc private func scrubbed(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began || gesture.state == .changed, bounds.width > 0 else { return }
        // Location in the scroll view's content space, minus the offset: screen space.
        let x = gesture.location(in: self).x - bounds.origin.x
        let value = min(max(x / bounds.width, 0), 1)
        split = value
        onSplit?(value)
    }

    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
        if zoomScale > minimumZoomScale + 0.01 {
            setZoomScale(minimumZoomScale, animated: true)
        } else {
            let target: CGFloat = 2.5
            let point = gesture.location(in: content)
            let size = CGSize(width: bounds.width / target, height: bounds.height / target)
            zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}

// MARK: - Previews

#if DEBUG
@MainActor
private struct ComparePreview: View {
    @State private var session: PhotoSession

    init() {
        _session = State(initialValue: PhotoSession(fixer: PreviewPhotoFixer(.succeed), printMaker: { _ in .none }))
    }

    var body: some View {
        Color.black
            .sheet(isPresented: .constant(true)) {
                PhotoCompareView(session: session)
            }
            .environment(AppModel())
            .task {
                session.setPhoto(cgImage: PreviewPhotos.make(.faded, width: 900, height: 1200))
                await session.waitUntilSettled()
                session.setRestore(true)
                session.setColorize(true)
            }
    }
}

#Preview("Compare") { ComparePreview() }
#Preview("Compare · accessibility size") { ComparePreview().dynamicTypeSize(.accessibility3) }
#endif
