import SwiftData
import SwiftUI
import UIKit

/// The full-screen editor for a clip's text and look (spec §9.1). Present it as a
/// `fullScreenCover` from Result and History:
///
///     .fullScreenCover(item: $editing) { FinishEditorView(clip: $0, tab: .text) }
///
/// It reads the plan (`AppModel`), the `FinishCoordinator` and the `ModelContext` from the
/// environment, and dismisses itself on Cancel (after "Discard changes?" when something
/// changed) and on Done, which commits the draft to the coordinator and returns at once; the
/// coordinator renders it in the background and announces "Saving your video".
///
/// The screen is always dark, like the generation flow:
///
///     Cancel        [ Aa Text │ ◐ Look ]        Done
///              ┌──────────────────────┐   ⧉  guides
///              │  9:16 live preview   │   ▶  play / pause
///              │  master + finish     │
///              └──────────────────────┘
///     ── panel (Text or Look tab), above the keyboard ──
///
/// The preview is the master played through the finish composition (`FinishEditorModel`
/// swaps renderers into it), so an edit shows on the next frame. While the text field has focus
/// the preview pauses on the rest frame, where the whole text is in, and restarts at frame 0 when
/// the keyboard closes. Under Reduce Motion it opens paused on the rest frame, and picking an
/// animation doesn't start playback.
struct FinishEditorView: View {
    let clip: Clip
    let tab: FinishEditorModel.Tab

    @Environment(AppModel.self) private var app

    init(clip: Clip, tab: FinishEditorModel.Tab = .text) {
        self.clip = clip
        self.tab = tab
    }

    var body: some View {
        // The model needs the plan, which only the environment has: a thin outer view reads it
        // and the inner view owns the model for the editor's lifetime.
        FinishEditorContent(clip: clip, isPro: app.isPro, tab: tab)
    }
}

private struct FinishEditorContent: View {
    @State private var model: FinishEditorModel
    @State private var controller = LoopingPlayerController()
    @State private var isTyping = false
    @State private var isPlaying = !UIAccessibility.isReduceMotionEnabled && UIAccessibility.isVideoAutoplayEnabled
    /// The guides toggle: on in the Text tab, off in the Look tab.
    @State private var guidesOn: Bool
    /// The guides show for a moment after a position pick.
    @State private var guidesFlash = false
    /// A finger is dragging or pinching the text.
    @State private var isPlacing = false
    @State private var flashTask: Task<Void, Never>?
    @State private var confirmsDiscard = false
    @State private var panelContentHeight: CGFloat = 330

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(AppModel.self) private var app
    @Environment(FinishCoordinator.self) private var coordinator

    init(clip: Clip, isPro: Bool, tab: FinishEditorModel.Tab) {
        _model = State(initialValue: FinishEditorModel(clip: clip, isPro: isPro, tab: tab))
        _guidesOn = State(initialValue: tab == .text)
    }

    private var isAccessibilitySize: Bool { dynamicTypeSize.isAccessibilitySize }
    /// The preview never gets smaller than this (§9.1): 220 pt, 200 at accessibility sizes.
    private var minPreviewHeight: CGFloat { isAccessibilitySize ? 200 : 220 }
    private var topBarHeight: CGFloat { 52 }

    private var uiAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.4, dampingFraction: 0.85)
    }

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                topBar
                previewArea
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                panel(maxHeight: max(160, proxy.size.height - topBarHeight - minPreviewHeight - 8))
            }
        }
        .background(Color.paper.ignoresSafeArea())
        .interactiveDismissDisabled(model.hasChanges)
        .task { await model.load() }
        .popup { $0.alert("Discard changes?", isPresented: $confirmsDiscard) {
            Button("Discard Changes", role: .destructive) { dismiss() }
            Button("Keep Editing", role: .cancel) {}
        } message: { Text("The clip goes back to how it was before you opened the editor.") } }
        .sensoryFeedback(.selection, trigger: model.selectionTick) { _, _ in app.hapticsEnabled }
        .onChange(of: isTyping) { _, typing in typingChanged(typing) }
        .onChange(of: model.restTime) { _, rest in
            // The text's length or animation moved the rest frame: a paused preview follows it.
            if isTyping { controller.seek(to: rest) }
        }
        .onChange(of: model.tab) { _, tab in
            isTyping = false
            guidesOn = tab == .text
            if tab == .look { model.lookTabAppeared() }
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        // Bars don't grow much with the text size, as in the system's own, and only as far as nothing is cut off.
        ViewThatFits(in: .horizontal) {
            topBarRow.dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            topBarRow.dynamicTypeSize(...DynamicTypeSize.xLarge)
            topBarRow.dynamicTypeSize(...DynamicTypeSize.large)
        }
        .padding(.horizontal, 16)
        .frame(height: topBarHeight)
    }

    private var topBarRow: some View {
        HStack(spacing: 8) {
            Button {
                if model.hasChanges { confirmsDiscard = true } else { dismiss() }
            } label: {
                Text("Cancel")
                    .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .font(.body)

            Spacer(minLength: 0)
            tabSwitch
            Spacer(minLength: 0)

            Button {
                Task {
                    guard model.canCommit else { return }
                    await model.commit(coordinator: coordinator, context: modelContext)
                    dismiss()
                }
            } label: {
                // The 44 pt target is the button's own, not a frame around it.
                Text("Done").font(.body.weight(.semibold)).foregroundStyle(model.canCommit ? Color.onBrand : Color.muted).frame(minWidth: 44, minHeight: 44 - 14)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.roundedRectangle(radius: Radius.control))
            .tint(.brandFill)
            .disabled(!model.canCommit)
            .accessibilityLabel("Done")
            .accessibilityHint("Saves your edit and closes the editor")
        }
    }

    /// Text and Look, as one two-segment control with 44 pt segments.
    private var tabSwitch: some View {
        HStack(spacing: 2) {
            tabButton("Text", glyph: "textformat", for: .text)
            tabButton("Look", glyph: "circle.lefthalf.filled", for: .look)
        }
        .padding(2)
        .background(Color.lift, in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .contain)
    }

    private func tabButton(_ title: String, glyph: String, for tab: FinishEditorModel.Tab) -> some View {
        let isSelected = model.tab == tab
        return Button {
            withAnimation(uiAnimation) { model.tab = tab }
        } label: {
            Label(title, systemImage: glyph)
                .labelStyle(.titleAndIcon)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .frame(minWidth: 44, minHeight: 44)
                .foregroundStyle(isSelected ? Color.onBrand : Color.ink)
                .background(isSelected ? Color.brandFill : Color.clear, in: .rect(cornerRadius: Radius.control))
                .contentShape(.rect(cornerRadius: Radius.control))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tab == .text ? "Text" : "Look")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: Preview

    /// The 9:16 preview, as large as the free height allows, with the guides toggle and the
    /// play button beside it.
    private var previewArea: some View {
        GeometryReader { geo in
            let side: CGFloat = 44, gap: CGFloat = 8
            let room = geo.size.width - 2 * (side + gap) - 16
            let height = model.isWide ? min(geo.size.height - 12, room * 9 / 16) : max(minPreviewHeight, min(geo.size.height - 12, room * 16 / 9))
            HStack(alignment: .center, spacing: gap) {
                Color.clear.frame(width: side, height: side)
                previewCard
                    .frame(width: model.isWide ? height * 16 / 9 : height * 9 / 16, height: height)
                VStack(spacing: 8) {
                    // The guides are of what covers a 9:16 video.
                    if !model.isWide { roundButton(guidesVisible ? "rectangle.dashed.badge.record" : "rectangle.dashed",
                                label: guidesOn ? "Hide guides" : "Show guides", isOn: guidesOn) {
                        withAnimation(uiAnimation) { guidesOn.toggle() }
                    } }
                    roundButton(isPlaying ? "pause.fill" : "play.fill", label: isPlaying ? "Pause" : "Play", isOn: false) {
                        togglePlayback()
                    }
                }
                .frame(width: side)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(minHeight: minPreviewHeight + 12)
    }

    private var guidesVisible: Bool { guidesOn || guidesFlash || isTyping || isPlacing }

    private var previewCard: some View {
        ZStack {
            Color.black
            if let composition = model.composition {
                LoopingPlayerView(url: model.masterURL, isPlaying: isPlaying, videoComposition: composition,
                                  pausedPosterTime: model.restTime, refreshToken: AnyHashable(model.refreshToken),
                                  controller: controller)
                    .accessibilityHidden(true)
            } else if let error = model.loadError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.8))
                    .multilineTextAlignment(.center)
                    .padding(16)
            } else {
                ProgressView().tint(.white)
            }
            if guidesVisible, !model.isWide {
                EditorGuides(isPro: model.isPro).transition(.opacity)
            }
            if model.tab == .text, let box = model.selectionRect {
                selectionOutline(box)
            }
            // Drag anywhere on the picture to move the text, pinch to resize it. A plain tap still
            // plays or pauses: the drag needs 3 pt of travel to start.
            GeometryReader { geo in
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(placementGesture(in: geo.size), including: model.canPlaceText && model.tab == .text ? .all : .none)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .onTapGesture {
            // A tap on the picture closes the keyboard, else it plays or pauses.
            if isTyping { isTyping = false } else { togglePlayback() }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Video preview")
        .accessibilityValue(model.loadError ?? "\(model.previewDescription). \(isPlaying ? "Playing" : "Paused")")
        .accessibilityAddTraits(.isImage)
        .accessibilityAction(named: "Play") { setPlaying(true) }
        .accessibilityAction(named: "Pause") { setPlaying(false) }
        .accessibilityAction(named: "Move text up") { model.nudgePlacement(dy: -0.08) }
        .accessibilityAction(named: "Move text down") { model.nudgePlacement(dy: 0.08) }
        .accessibilityAction(named: "Move text left") { model.nudgePlacement(dx: -0.08) }
        .accessibilityAction(named: "Move text right") { model.nudgePlacement(dx: 0.08) }
        .accessibilityAction(named: "Make text larger") { model.nudgePlacement(scale: 1.2) }
        .accessibilityAction(named: "Make text smaller") { model.nudgePlacement(scale: 1 / 1.2) }
    }

    /// The dashed box around the text the fingers move: the glyph block, with a little air.
    private func selectionOutline(_ box: CGRect) -> some View {
        GeometryReader { geo in
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.white.opacity(isPlacing ? 0.95 : 0.6), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                .frame(width: box.width * geo.size.width + 12, height: box.height * geo.size.height + 8)
                .position(x: box.midX * geo.size.width, y: box.midY * geo.size.height)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// One finger drags the text, two pinch it; both can happen at once. The preview shows each
    /// change as it happens, and lifting the fingers settles the rest.
    private func placementGesture(in size: CGSize) -> some Gesture {
        SimultaneousGesture(DragGesture(minimumDistance: 3), MagnifyGesture())
            .onChanged { value in
                if !isPlacing {
                    if isTyping { isTyping = false }
                    isPlacing = true
                }
                guard size.width > 0, size.height > 0 else { return }
                let travel = value.first?.translation ?? .zero
                model.updatePlacement(translation: CGSize(width: travel.width / size.width, height: travel.height / size.height),
                                      magnification: Double(value.second?.magnification ?? 1))
            }
            .onEnded { _ in
                model.endPlacement()
                isPlacing = false
                flashGuides()
            }
    }

    private func roundButton(_ symbol: String, label: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold)).dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .foregroundStyle(isOn ? Color.onBrand : Color.ink)
                .frame(width: 44, height: 44)
                .background(isOn ? Color.brandFill : Color.lift, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // MARK: Panel

    /// The tab's panel, above the keyboard. It is as tall as its content, up to `maxHeight`,
    /// and scrolls beyond that (accessibility sizes), so the preview keeps its minimum.
    private func panel(maxHeight: CGFloat) -> some View {
        ScrollView {
            Group {
                switch model.tab {
                case .text:
                    TextPanel(model: model, isTyping: $isTyping,
                              onPositionPicked: flashGuides,
                              onAnimationPicked: replay)
                case .look:
                    LookPanel(model: model)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)
            .background(GeometryReader { Color.clear.preference(key: PanelHeightKey.self, value: $0.size.height) })
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .frame(height: min(panelContentHeight, maxHeight))
        .onPreferenceChange(PanelHeightKey.self) { panelContentHeight = $0 }
        .background {
            // Reaches under the home indicator.
            Rectangle().fill(Color.surface).ignoresSafeArea(edges: .bottom)
        }
    }

    // MARK: Playback

    private var canAutoPlay: Bool { !reduceMotion && UIAccessibility.isVideoAutoplayEnabled }

    private func togglePlayback() { setPlaying(!isPlaying) }

    private func setPlaying(_ playing: Bool) {
        withAnimation(.easeInOut(duration: 0.2)) { isPlaying = playing }
    }

    /// Typing shows the text fully in, so the preview rests on the rest frame; when the keyboard
    /// closes, playback restarts at frame 0: edit on a still, review in motion.
    private func typingChanged(_ typing: Bool) {
        if typing {
            isPlaying = false
            controller.seek(to: model.restTime)
        } else {
            controller.seek(to: .zero)
            isPlaying = canAutoPlay
        }
    }

    /// Tapping an animation plays it from frame 0, so the user sees it (not under Reduce Motion).
    private func replay() {
        guard canAutoPlay else { return }
        controller.seek(to: .zero)
        isPlaying = true
    }

    /// The guides show for a couple of seconds after a position pick.
    private func flashGuides() {
        withAnimation(uiAnimation) { guidesFlash = true }
        flashTask?.cancel()
        flashTask = Task {
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            withAnimation(uiAnimation) { guidesFlash = false }
        }
    }
}

private struct PanelHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

// MARK: - Guides

/// The safe-zone guides over the preview: the platforms' covered areas and the safe area
/// (`SafeZoneOverlay`), plus the band the text may never enter, y 0.69 to 0.76 (`SafeZone.keepOutBand`),
/// hatched and labeled "WATERMARK AREA" on the free plan and "KEEP CLEAR" on Pro.
struct EditorGuides: View {
    let isPro: Bool

    var body: some View {
        ZStack {
            SafeZoneOverlay()
            GeometryReader { geo in
                let band = SafeZone.keepOutBand
                let rect = CGRect(x: band.minX * geo.size.width, y: band.minY * geo.size.height,
                                  width: band.width * geo.size.width, height: band.height * geo.size.height)
                ZStack {
                    Canvas { context, size in
                        // Diagonal hatching, clipped to the band.
                        var hatch = Path()
                        var x = -size.height
                        while x < size.width {
                            hatch.move(to: CGPoint(x: x, y: size.height))
                            hatch.addLine(to: CGPoint(x: x + size.height, y: 0))
                            x += 7
                        }
                        context.stroke(hatch, with: .color(.yellow.opacity(0.55)), lineWidth: 1)
                    }
                    Text(isPro ? "KEEP CLEAR" : "WATERMARK AREA")
                        .font(.system(size: 9, weight: .heavy))
                        .tracking(0.6)
                        // The preview is small on an iPhone SE: a little smaller, but whole.
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.6), in: Capsule())
                }
                .frame(width: rect.width, height: rect.height)
                .background(Color.yellow.opacity(0.12))
                .overlay(Rectangle().strokeBorder(Color.yellow.opacity(0.8), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                .clipped()
                .position(x: rect.midX, y: rect.midY)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
