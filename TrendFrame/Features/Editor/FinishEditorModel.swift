import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import Observation
import SwiftData
import UIKit

/// The state behind the full-screen editor (`FinishEditorView`): the draft finish, the text rules,
/// the live preview's renderer, the look cards and the readability check (spec §9.1-§9.3, §7).
///
/// **The draft.** `draft` is a `ClipFinish`: the look plus optional text. Text is typed into
/// `CaptionTextView`, which calls `setText(_:)` with committed text only (never while an IME has
/// marked text) and asks `shouldAccept(_:)` / `acceptablePrefix(of:replacing:in:)` before it lets
/// an edit in. The rules are `TextLimits` (80 graphemes, 3 lines, ...) plus `TextLayout.fit`, which
/// depends on the style. Nothing is ever truncated or rewritten: text that ends up over a limit
/// (an IME commit, dictation, stored text after an OS font change) puts the editor in the
/// *over-limit state* instead. Done is disabled, the counter turns red, and the preview keeps the
/// last valid text.
///
/// **The live preview.** `box` holds the `FinishRenderer` the editor's composition draws with. Any
/// change to the draft builds a new immutable renderer off the main thread (typing waits 80 ms
/// first; a tap on a style, color, position, animation or look builds at once), swaps it into the
/// box, and bumps `refreshToken`, which makes the player redraw the frame on screen, paused or
/// playing (`LoopingPlayerView.refreshToken`). The composition is made once and never replaced.
///
/// **Readability (§7).** Whenever the text, style, color, position or look changes, a background
/// check (`FinishExporter.decideBackdrop`, debounced 150 ms) decides whether the text needs the
/// scrim, and the answer is stored in the draft's `TextOverlay.backdrop`. Decisions are cached per
/// (look, text) so the look cards, which show the draft in every look, share them. Done awaits a
/// check that is still running.
///
/// **Look cards.** The Look tab's three cards are the master's rest frame through the whole
/// current draft, text included, in each look, so the user judges the text's readability per
/// look. They are rendered with `FinishExporter.still`, the thumbnails' own code.
@MainActor
@Observable
final class FinishEditorModel {
    enum Tab: Hashable, Sendable { case text, look }

    /// How the typed text stands against the limits.
    enum FitState: Equatable {
        /// No text.
        case empty
        /// The text fits the current style at this scale (1 = full size; at least the style's floor).
        case fits(scale: Double)
        /// The committed text is over a limit; the message says what to do. Done is off.
        case overLimit(String)
    }

    // MARK: State

    var tab: Tab

    /// What the field holds, as last committed (never marked IME text). Counted by the counter.
    private(set) var textDraft: String
    private(set) var look: LookID
    /// LineCut's film grain and warm light. A design for several photos has its own, under its words.
    private(set) var grain: Bool
    private(set) var light: Bool
    private(set) var style: TextStyleID
    private(set) var color: HexColor
    private(set) var position: TextPosition
    private(set) var animation: TextAnimationID
    /// Where the user dragged the text to (its center, fractions of the frame); nil uses `position`.
    private(set) var anchor: TextAnchor?
    /// How much the user pinched the text larger or smaller than the style fitted it.
    private(set) var sizeScale: Double

    private(set) var fitState: FitState = .empty
    /// Whether each style fits the current text. A style that doesn't is dimmed and disabled.
    private(set) var tileFits: [TextStyleID: Bool] = [:]
    /// A line under the field, such as "That's all that fits in this style", for a few seconds.
    private(set) var hint: String?

    /// The master's frame grid, once read; nil until `load()` has run.
    private(set) var info: MasterInfo?
    /// The one composition the preview plays through (made once: a different object would
    /// reload the player). It draws with `box`.
    private(set) var composition: AVVideoComposition?
    /// Why the editor can't open: the master is gone or unreadable.
    private(set) var loadError: String?
    /// Bumped after every renderer swap: the player redraws the frame on screen.
    private(set) var refreshToken = 0
    /// The rest frame, where the paused preview shows the text fully in (`FinishExporter.restSeconds`).
    private(set) var restTime: CMTime = .zero
    /// The Look tab's cards, by look. A card keeps its last picture while a new one renders.
    private(set) var lookCards: [LookID: CGImage] = [:]
    /// Counts every pick (style, color, position, animation, look); the view's haptic trigger.
    private(set) var selectionTick = 0
    /// Done was tapped and the commit is under way.
    private(set) var isCommitting = false

    // MARK: Fixed inputs

    let isPro: Bool
    let hasFilm: Bool
    /// `!isPro && !clip.masterIsWatermarked`: the preview and the look cards draw the badge as
    /// the export will.
    let drawsWatermark: Bool
    /// The renderer the composition draws with.
    @ObservationIgnored let box = FinishRendererBox()

    @ObservationIgnored private let clip: Clip
    /// The clean master the preview plays and every finish starts from.
    @ObservationIgnored let masterURL: URL
    @ObservationIgnored private let tuning: LookTuning
    @ObservationIgnored private let thumbnailTime: Double
    @ObservationIgnored private let motionConfig: ModelConfig?
    /// The photo's faces and print seed (`clip.photoInfo.print`): where Old photo's marks go.
    @ObservationIgnored private let printContext: PrintContext
    /// The finish the editor opened on: the clip's pending finish, else the one its file shows.
    @ObservationIgnored private let initial: ClipFinish

    /// The layout of `validContent` in the current style: what the drag and pinch measure.
    @ObservationIgnored private var layout: TextLayout?
    /// The finger gesture in progress: where the text's center and size stood when it began.
    @ObservationIgnored private var placementStart: (center: CGPoint, scale: Double)?
    /// Whether the center line's snap is engaged, so the haptic fires once per snap.
    @ObservationIgnored private var isSnapped = false

    /// The text the preview and Done use: the last that fit. While over the limit it is the
    /// last valid one.
    private var validContent: String?
    /// The scrim decision for `validContent` in the current look.
    private(set) var backdrop: TextBackdrop

    /// The color follows the look (Paper on Old photo) until the user picks one, and never when
    /// the editor opened on existing text.
    @ObservationIgnored private var followsLook: Bool

    // Work in flight.
    @ObservationIgnored private var renderSize = CGSize(width: 1080, height: 1920)
    @ObservationIgnored private var buildGeneration = 0
    @ObservationIgnored private var rebuildTask: Task<Void, Never>?
    @ObservationIgnored private var readabilityTask: Task<Void, Never>?
    @ObservationIgnored private var cardsTask: Task<Void, Never>?
    @ObservationIgnored private var hintTask: Task<Void, Never>?
    @ObservationIgnored private var decided: [ReadabilityKey: TextBackdrop] = [:]
    @ObservationIgnored private var deciding: [ReadabilityKey: Task<TextBackdrop, Never>] = [:]
    @ObservationIgnored private var cardsKey: CardsKey?
    @ObservationIgnored private var tileImages: [TileKey: CGImage] = [:]

    /// Test seam for the Catalyst harness (checks C4 and C10): called with the model when its
    /// editor opens. nil in the app.
    @ObservationIgnored static var didLoad: ((FinishEditorModel) -> Void)?

    // MARK: Init

    /// The editor for `clip`, on its pending finish if it has one, else the finish its file shows.
    /// `isPro` is the plan now: it decides whether the preview draws the watermark.
    init(clip: Clip, isPro: Bool, tab: Tab = .text) {
        let start = clip.pendingFinish ?? clip.finish
        self.clip = clip
        self.isPro = isPro
        self.tab = tab
        initial = start
        hasFilm = !clip.templateID.hasPrefix("set-")
        grain = start.grain
        light = start.light
        masterURL = clip.masterURL
        drawsWatermark = !isPro && !clip.masterIsWatermarked
        tuning = LookTuning(templateID: clip.templateID)
        motionConfig = clip.template?.modelConfig
        printContext = clip.photoInfo.print
        thumbnailTime = motionConfig.map { MotionEngine.thumbnailTime(for: $0) } ?? PhotoSet.steadyTime(templateID: clip.templateID)

        look = start.look
        if let text = start.text {
            textDraft = text.content
            style = text.style
            color = text.color
            position = text.position
            animation = text.animation
            anchor = text.anchor
            sizeScale = text.sizeScale
            backdrop = text.backdrop
            validContent = text.content
            followsLook = false
        } else {
            textDraft = ""
            style = .clean
            color = Swatch.defaultSwatch(for: start.look).hex
            position = .bottom
            animation = .fade
            anchor = nil
            sizeScale = 1
            backdrop = .none
            validContent = nil
            followsLook = true
        }
        evaluate()
    }

    // MARK: - Reading

    /// The finish the preview shows and Done saves.
    var draft: ClipFinish {
        ClipFinish(look: look, text: validContent.map {
            TextOverlay(content: $0, style: style, color: color, position: position, animation: animation,
                        backdrop: backdrop, anchor: anchor, sizeScale: sizeScale)
        }, grain: grain, light: light)
    }

    /// Whether anything the user can pick differs from what the editor opened on (the scrim
    /// decision and the finish's version are ours, not the user's).
    var hasChanges: Bool { Signature(draft) != Signature(initial) }

    var isOverLimit: Bool {
        if case .overLimit = fitState { return true }
        return false
    }

    /// Done is on: something changed, the text isn't over a limit, and the master is loaded.
    var canCommit: Bool { hasChanges && !isOverLimit && info != nil && loadError == nil && !isCommitting }

    /// The character count the counter shows: graphemes in the field.
    var characterCount: Int { textDraft.count }

    /// The over-limit message, when there is one.
    var overLimitMessage: String? {
        if case .overLimit(let message) = fitState { return message }
        return nil
    }

    /// VoiceOver's value for the preview, without the play state: "Text: Summer 1987. Classic,
    /// Paper, bottom, typewriter. Look: Old photo".
    var previewDescription: String {
        var parts: [String] = []
        if let content = validContent {
            let preset = TextStylePreset.preset(style)
            parts.append("Text: \(content). \(preset.name), \(Swatch.name(for: color)), "
                         + "\(position.title.lowercased()), \(animation.title.lowercased())")
        } else {
            parts.append("No text")
        }
        parts.append("Look: \(look.spokenName)")
        return parts.joined(separator: ". ")
    }

    /// Whether `id` is the selected style, comparing what renders (an unknown stored style is Clean).
    func isSelected(style id: TextStyleID) -> Bool { style.resolved == id }
    func isSelected(animation id: TextAnimationID) -> Bool { animation.resolved == id }
    func isSelected(look id: LookID) -> Bool { look.resolved == id }

    /// Whether the style tile for `id` can be picked.
    func canSelect(style id: TextStyleID) -> Bool { tileFits[id] ?? true }

    /// The swatches the color row shows: the table, plus the clip's own color first when it
    /// isn't in the table (it renders as stored, and VoiceOver names it "Custom color").
    var swatchColors: [(hex: HexColor, name: String)] {
        var all = Swatch.all.map { (hex: $0.hex, name: $0.name) }
        if !Swatch.all.contains(where: { $0.hex == color }) { all.insert((color, Swatch.name(for: color)), at: 0) }
        return all
    }

    /// The "Aa" of a style tile in the current color, drawn by `TextLayerRenderer` so it is
    /// exact. Cached by style, color and size.
    func tileImage(for id: TextStyleID, side: CGFloat, scale: CGFloat) -> CGImage? {
        let pixels = (side * scale).rounded()
        let key = TileKey(style: id, color: color, pixels: Int(pixels))
        if let cached = tileImages[key] { return cached }
        guard let image = TextLayerRenderer.styleTile(TextStylePreset.preset(id), color: color,
                                                      pixelSize: CGSize(width: pixels, height: pixels)) else { return nil }
        tileImages[key] = image
        return image
    }

    // MARK: - Loading

    /// Reads the master, builds the first renderer and the composition, and starts the
    /// readability check and the look cards. Call once, when the editor appears.
    func load() async {
        guard info == nil, loadError == nil else { return }
        let asset = AVURLAsset(url: masterURL)
        do {
            guard FileManager.default.fileExists(atPath: masterURL.path) else { throw FinishError.masterMissing }
            let info = try await MasterInfo.load(asset)
            let size = FinishComposition.previewRenderSize(for: info)
            let renderer = await Self.makeRenderer(finish: draft, drawsWatermark: drawsWatermark, info: info,
                                                   renderSize: size, tuning: tuning, motion: motionConfig,
                                                   print: printContext)
            box.renderer = renderer
            let box = self.box
            composition = try await FinishComposition.make(asset: asset, master: info, renderSize: size,
                                                           renderer: { box.renderer })
            renderSize = size
            self.info = info
            updateRest()
        } catch {
            loadError = (error as? FinishError)?.errorDescription ?? FinishError.masterMissing.errorDescription
            return
        }
        Self.didLoad?(self)
        // The stored scrim decision may be stale (a font change, another look): decide again.
        scheduleReadability(debounce: .zero)
        scheduleCards(debounce: tab == .look ? .zero : .milliseconds(700))
    }

    // MARK: - Text

    /// The field's committed text changed (never while an IME has marked text).
    func setText(_ raw: String) {
        guard raw != textDraft else { return }
        textDraft = raw
        evaluate()
        draftChanged(debounce: .milliseconds(80))
    }

    /// Whether the field may take `proposed`, the text it would hold after a single-grapheme
    /// edit: within the caps and fits the current style. Always true when it is empty.
    func shouldAccept(_ proposed: String) -> Bool {
        guard TextLimits.passesCaps(proposed) else { return false }
        guard let committed = TextLimits.committed(proposed) else { return true }
        return TextLayout.accepts(committed, preset: TextStylePreset.preset(style))
    }

    /// The longest grapheme prefix of `inserted` the field can take in place of `range` of
    /// `current` (a paste or an autocorrect replacement): found by binary search, at most 7
    /// fits for 80 graphemes. Empty when none of it fits.
    func acceptablePrefix(of inserted: String, replacing range: NSRange, in current: String) -> String {
        let base = current as NSString
        guard range.location != NSNotFound, NSMaxRange(range) <= base.length else { return "" }
        func accepts(_ prefix: String) -> Bool { shouldAccept(base.replacingCharacters(in: range, with: prefix)) }
        if accepts(inserted) { return inserted }
        let graphemes = Array(inserted)
        var low = 0, high = graphemes.count - 1   // the whole string already failed
        while low < high {
            let mid = (low + high + 1) / 2
            if accepts(String(graphemes[..<mid])) { low = mid } else { high = mid - 1 }
        }
        return String(graphemes[..<low])
    }

    /// An edit was refused or trimmed: tell the user, inline and to VoiceOver.
    func announceLimitReached() {
        let message = "That's all that fits in this style"
        hint = message
        UIAccessibility.post(notification: .announcement, argument: message)
        hintTask?.cancel()
        hintTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.hint = nil
        }
    }

    /// ⊗: clears the text at once, no confirmation. The field's own undo brings it back.
    func removeText() {
        guard !textDraft.isEmpty else { return }
        textDraft = ""
        evaluate()
        draftChanged(debounce: .zero)
    }

    // MARK: - Picks

    func select(style id: TextStyleID) {
        guard canSelect(style: id), style.resolved != id else { return }
        style = id
        evaluate()
        picked()
    }

    func select(color hex: HexColor) {
        followsLook = false
        guard color != hex else { return }
        color = hex
        picked()
    }

    func select(position value: TextPosition) {
        guard position != value || anchor != nil else { return }
        position = value
        anchor = nil
        picked()
    }

    func select(animation id: TextAnimationID) {
        selectionTick += 1
        guard animation.resolved != id else { return }
        animation = id
        picked()
    }

    func select(look id: LookID) {
        guard look.resolved != id else { return }
        look = id
        // Paper on Old photo, White elsewhere, until the user picks a color.
        if followsLook { color = Swatch.defaultSwatch(for: id).hex }
        picked()
    }

    func setFilm(grain: Bool? = nil, light: Bool? = nil) {
        self.grain = grain ?? self.grain
        self.light = light ?? self.light
        picked()
    }

    private func picked() {
        selectionTick += 1
        draftChanged(debounce: .zero)
    }

    // MARK: - Moving and resizing the text with fingers

    /// Whether there is text on the video to move and resize.
    var canPlaceText: Bool { layout != nil && validContent != nil }

    /// Whether the text has been dragged or pinched away from its preset.
    var hasFreePlacement: Bool { anchor != nil || sizeScale != 1 }

    /// A 16:9 video, from a design made wide.
    var isWide: Bool { info.map { FinishComposition.isWide($0.naturalSize) } ?? (clip.isWide) }

    /// The text's glyph block on the frame, normalized with y down: the box the editor outlines.
    var selectionRect: CGRect? {
        guard let layout, let text = draft.text else { return nil }
        return layout.glyphBlockRect(for: text, wide: isWide)
    }

    /// Where the layer is on this video's frame.
    private func placed(_ size: CGSize, anchor: TextAnchor?, scale: Double) -> CGRect {
        isWide ? SafeZone.wide(normalizedSize: size, position: position, anchor: anchor, sizeScale: scale).rect
            : SafeZone.layerRect(normalizedSize: size, position: position, anchor: anchor, sizeScale: scale)
    }

    /// One tick of a drag and/or pinch. `translation` is the finger's travel since it began and
    /// `magnification` the pinch's factor since it began (1 for none), both as fractions of the
    /// preview. The first tick records where the text stood, so the gesture is measured from
    /// there and the clamping never makes it drift. Live: only the preview is rebuilt; the
    /// scrim decision and the look cards wait for `endPlacement`.
    func updatePlacement(translation: CGSize, magnification: Double) {
        guard let layout, draft.text != nil else { return }
        let size = layout.normalizedSize
        if placementStart == nil {
            let rect = placed(size, anchor: anchor, scale: sizeScale)
            placementStart = (CGPoint(x: rect.midX, y: rect.midY), SafeZone.effectiveSizeScale(sizeScale, normalizedSize: size))
        }
        guard let start = placementStart else { return }
        let scale = SafeZone.effectiveSizeScale(start.scale * magnification, normalizedSize: size)
        var center = CGPoint(x: start.center.x + translation.width, y: start.center.y + translation.height)
        // The text sticks to the vertical center line for a moment, with a tick.
        let snapped = abs(center.x - SafeZone.centerX) < 0.02
        if snapped { center.x = SafeZone.centerX }
        if snapped != isSnapped {
            isSnapped = snapped
            if snapped { selectionTick += 1 }
        }
        let rect = placed(size, anchor: TextAnchor(x: center.x, y: center.y), scale: scale)
        let next = TextAnchor(x: rect.midX, y: rect.midY)
        guard next != anchor || abs(scale - sizeScale) > 0.0005 else { return }
        anchor = next
        sizeScale = scale
        rebuild(after: .zero)
    }

    /// The fingers lifted: settle the scrim for the new place and refresh the look cards.
    func endPlacement() {
        guard placementStart != nil else { return }
        placementStart = nil
        isSnapped = false
        draftChanged(debounce: .zero)
    }

    /// Back to the preset position and the size the style fitted to.
    func resetPlacement() {
        guard hasFreePlacement else { return }
        anchor = nil
        sizeScale = 1
        picked()
    }

    /// A VoiceOver step: moves the text by a tenth of the frame, or resizes it by a fifth.
    func nudgePlacement(dx: Double = 0, dy: Double = 0, scale factor: Double = 1) {
        updatePlacement(translation: CGSize(width: dx, height: dy), magnification: factor)
        endPlacement()
    }

    // MARK: - Done

    /// Done: waits for the readability check, hands the finish to the coordinator (which saves it
    /// as pending, starts the job and announces "Saving your video") and returns. The view
    /// dismisses afterwards. Does nothing unless `canCommit`.
    func commit(coordinator: FinishCoordinator, context: ModelContext) async {
        guard canCommit else { return }
        isCommitting = true
        await settleReadability()
        coordinator.commit(draft, to: clip, isPro: isPro, context: context)
    }

    /// Lets the view enable Done again if the commit didn't go through.
    func commitFinished() { isCommitting = false }

    // MARK: - Fit

    /// Recomputes the fit state and the style tiles from the text in the field. Valid text
    /// becomes the preview's text; over-limit text leaves the last valid text in place.
    private func evaluate() {
        guard let committed = TextLimits.committed(textDraft) else {
            validContent = nil
            layout = nil
            fitState = .empty
            tileFits = Dictionary(uniqueKeysWithValues: TextStyleID.all.map { ($0, true) })
            return
        }
        let capsOK = TextLimits.passesCaps(textDraft)
        tileFits = Dictionary(uniqueKeysWithValues: TextStylePreset.all.map {
            ($0.id, capsOK && TextLayout.accepts(committed, preset: $0))
        })
        let preset = TextStylePreset.preset(style)
        if capsOK, case .fits(let layout) = TextLayout.fit(committed, preset: preset) {
            validContent = committed
            self.layout = layout
            fitState = .fits(scale: layout.scale)
        } else if !capsOK {
            fitState = .overLimit("Too long. Shorten the text.")
        } else {
            fitState = .overLimit("Too long for \(preset.name). Shorten it or pick another style.")
        }
    }

    // MARK: - Preview

    /// The draft changed: rebuild the renderer, decide the scrim again, refresh the look cards.
    private func draftChanged(debounce: Duration) {
        rebuild(after: debounce)
        scheduleReadability(debounce: .milliseconds(150))
        scheduleCards(debounce: tab == .look ? .zero : .milliseconds(700))
        updateRest()
    }

    /// Where the paused preview rests: the thumbnail's frame, once the text has settled.
    private func updateRest() {
        guard let info else { return }
        let seconds = FinishExporter.restSeconds(makeJob(draft), master: info)
        restTime = info.time(ofFrame: info.frameIndex(at: CMTime(seconds: seconds, preferredTimescale: 90_000)))
    }

    /// Builds a renderer for the current draft off the main thread and swaps it into the box, so
    /// the next frame shows it, then asks the player to redraw the frame on screen. Only the
    /// newest build lands.
    private func rebuild(after delay: Duration) {
        guard let info else { return }
        buildGeneration += 1
        let generation = buildGeneration
        rebuildTask?.cancel()
        rebuildTask = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            guard let self else { return }
            let finish = self.draft
            let renderer = await Self.makeRenderer(finish: finish, drawsWatermark: self.drawsWatermark, info: info,
                                                   renderSize: self.renderSize, tuning: self.tuning,
                                                   motion: self.motionConfig, print: self.printContext)
            guard generation == self.buildGeneration else { return }
            self.box.renderer = renderer
            self.refreshToken &+= 1
        }
    }

    /// The renderer for a draft, built off the main actor: it lays the text out and draws the
    /// resting layer and the badge (§9.3, about 5-15 ms).
    nonisolated private static func makeRenderer(finish: ClipFinish, drawsWatermark: Bool, info: MasterInfo,
                                                 renderSize: CGSize, tuning: LookTuning,
                                                 motion: ModelConfig?, print: PrintContext) async -> FinishRenderer {
        await Task.detached(priority: .userInitiated) {
            // The print moves with the picture (amendment P.3) and keeps off the photo's faces.
            FinishRenderer(finish: finish, drawsWatermark: drawsWatermark, master: info, renderSize: renderSize,
                           tuning: tuning, motion: PictureMotion(config: motion, frameCount: info.frameCount),
                           print: print)
        }.value
    }

    private func makeJob(_ finish: ClipFinish) -> FinishJob {
        FinishJob(master: masterURL, finish: finish, drawsWatermark: drawsWatermark, tuning: tuning,
                  thumbnailTime: thumbnailTime, motionConfig: motionConfig, print: printContext)
    }

    // MARK: - Readability

    /// What the scrim decision depends on: the look and the text, with everything that doesn't
    /// matter to it (the animation, the stored decision) left out.
    private struct ReadabilityKey: Hashable {
        let look: LookID
        let text: TextOverlay
        let grain: Bool, light: Bool
    }

    private func readabilityKey(look: LookID) -> ReadabilityKey? {
        guard var text = draft.text else { return nil }
        text.backdrop = .none
        text.animation = .none
        return ReadabilityKey(look: look.resolved, text: text, grain: grain, light: light)
    }

    /// The scrim decision for `key`: cached, or shared with a check already running, or made now
    /// on a background task (so cancelling the caller never cancels the check).
    private func backdrop(for key: ReadabilityKey) async -> TextBackdrop {
        if let cached = decided[key] { return cached }
        if let running = deciding[key] { return await running.value }
        let job = makeJob(ClipFinish(look: key.look, text: key.text, grain: key.grain, light: key.light))
        let task = Task.detached(priority: .utility) { await FinishExporter.decideBackdrop(job) }
        deciding[key] = task
        let result = await task.value
        deciding[key] = nil
        decided[key] = result
        return result
    }

    /// Decides the scrim for the draft's text and look (debounced 150 ms) and, if it changed,
    /// puts it in the draft and rebuilds the preview.
    private func scheduleReadability(debounce: Duration) {
        readabilityTask?.cancel()
        guard let key = readabilityKey(look: look) else {
            backdrop = .none
            return
        }
        // Outline and Label carry their own contrast and are never checked.
        if let cached = decided[key] {
            applyBackdrop(cached, for: key)
            return
        }
        readabilityTask = Task { [weak self] in
            if debounce > .zero {
                try? await Task.sleep(for: debounce)
                guard !Task.isCancelled else { return }
            }
            guard let self else { return }
            let result = await self.backdrop(for: key)
            guard !Task.isCancelled else { return }
            self.applyBackdrop(result, for: key)
        }
    }

    private func applyBackdrop(_ result: TextBackdrop, for key: ReadabilityKey) {
        // A decision for text or a look the user has already left is cached, not applied.
        guard readabilityKey(look: look) == key, backdrop != result else { return }
        backdrop = result
        rebuild(after: .zero)
    }

    /// Done waits for the check that is still running (it takes at most about 100 ms) so the
    /// stored `backdrop` matches the text being saved.
    private func settleReadability() async {
        readabilityTask?.cancel()
        guard let key = readabilityKey(look: look) else { return }
        let result = await backdrop(for: key)
        if backdrop != result { backdrop = result }
    }

    // MARK: - Look cards

    /// What the cards show, so an unchanged draft doesn't render them again.
    private struct CardsKey: Hashable {
        let text: TextOverlay?
        let grain: Bool, light: Bool
    }

    private func scheduleCards(debounce: Duration) {
        guard info != nil else { return }
        var text = draft.text
        text?.backdrop = .none
        let key = CardsKey(text: text, grain: grain, light: light)
        if key == cardsKey, LookID.all.allSatisfy({ lookCards[$0] != nil }) { return }
        cardsTask?.cancel()
        cardsTask = Task { [weak self] in
            if debounce > .zero {
                try? await Task.sleep(for: debounce)
                guard !Task.isCancelled else { return }
            }
            await self?.renderCards(key: key)
        }
    }

    /// The Look tab was opened: show up-to-date cards without waiting for the idle delay.
    func lookTabAppeared() {
        scheduleCards(debounce: .zero)
    }

    /// Renders the three cards in parallel at 324×576 (3× the 108×192 card): the rest frame
    /// of the whole draft in each look, with that look's own scrim decision.
    private func renderCards(key: CardsKey) async {
        guard let info else { return }
        let size = FinishExporter.stillSize(for: info, short: 324)
        let text = draft.text
        await withTaskGroup(of: (LookID, CGImage?).self) { group in
            for look in LookID.all {
                group.addTask { [self] in
                    var overlay = text
                    if let current = overlay {
                        var normalized = current
                        normalized.backdrop = .none
                        normalized.animation = .none
                        overlay?.backdrop = await self.backdrop(for: ReadabilityKey(look: look, text: normalized, grain: key.grain, light: key.light))
                    }
                    let job = await self.makeJob(ClipFinish(look: look, text: overlay, grain: key.grain, light: key.light))
                    let seconds = FinishExporter.restSeconds(job, master: info)
                    return (look, try? await FinishExporter.still(job, atSeconds: seconds, size: size))
                }
            }
            for await (look, image) in group {
                guard !Task.isCancelled else { return }
                if let image { lookCards[look] = image }
            }
        }
        if !Task.isCancelled { cardsKey = key }
    }

    // MARK: - Types

    /// What the user can change, for `hasChanges`: not the version, not the scrim decision.
    private struct Signature: Hashable {
        let look: LookID
        let content: String?
        let style: TextStyleID?
        let color: HexColor?
        let position: TextPosition?
        let animation: TextAnimationID?
        let anchor: TextAnchor?
        let sizeScale: Double?
        let grain: Bool, light: Bool

        init(_ finish: ClipFinish) {
            look = finish.look
            content = finish.text?.content
            style = finish.text?.style
            color = finish.text?.color
            position = finish.text?.position
            animation = finish.text?.animation
            anchor = finish.text?.anchor
            sizeScale = finish.text?.sizeScale
            grain = finish.grain
            light = finish.light
        }
    }

    private struct TileKey: Hashable {
        let style: TextStyleID
        let color: HexColor
        let pixels: Int
    }
}
