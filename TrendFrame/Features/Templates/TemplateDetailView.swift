import PhotosUI
import SwiftUI
import UIKit

/// Template detail: live motion preview on the user's own photo, the Look row under it, and a
/// bottom bar with the next step: photo sources (Library / Camera / Sample) until a photo is
/// chosen, then Generate (with quota / early-access gating).
struct TemplateDetailView: View {
    let template: MotionTemplate
    /// The user's photo and the fixes on it (Restore, Colorize), owned by the gallery so they
    /// carry over between templates (addendum §D.6).
    let session: PhotoSession
    /// The look to generate with, owned by the gallery like the photo.
    @Binding var look: LookID
    /// Photos chosen on the full-screen page before this one opened.
    var picked: PhotosPickerItem?
    /// Taken with the camera on the page before this one.
    var shot: Shot?

    @Environment(AppModel.self) private var app
    /// Handed on to the generation flow's Result screen, which edits through it.
    @Environment(FinishCoordinator.self) private var finishCoordinator
    @Environment(\.isInCover) private var isInCover
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// This template's sample photo, when the user taps Sample (not carried over).
    @State private var sample: UIImage?
    /// The chosen photo as the look preview and the look chips draw it, and the photo it was
    /// made from.
    @State private var lookSource: LookSource?
    @State private var pickerItem: PhotosPickerItem?
    @State private var hasLoadedPicked = false
    /// Identifies the newest photo request, so a slow library load can't overwrite a newer choice.
    @State private var photoRequest = UUID()
    @State private var isLoadingPhoto = false
    @State private var report: PickReport?

    @State private var showLibrary = false
    @State private var showCamera = false
    @State private var showPaywall = false
    /// The one-time "Preview free · Generate with Pro" tip: shown on the first locked template
    /// a person opens, then never again.
    @AppStorage("tf.hint.lockedPreview") private var hasSeenLockedHint = false
    @State private var showLockedHint = false
    /// The Compare sheet (before and after of the photo fixes).
    @State private var showCompare = false
    @State private var generationJob: GenerationJob?
    /// The words on the cover or the print, for the scenes that set type; nil until the user
    /// types.
    @State private var headline: String?
    /// `headline` as the preview draws it: it follows once typing pauses.
    @State private var previewHeadline: String?
    @State private var grain = false
    @State private var light = false
    @State private var song: Song?
    @State private var isCopying = false
    /// Fingers are moving the photo in the preview, or the still photo they moved is still up
    /// (`PhotoFramingLayer`): the motion preview pauses.
    @State private var isFramingLive = false
    /// Bumped each time the preview shows the committed framing, so the still photo can go.
    @State private var framingSettled = 0
    /// Makes the framed photo once per photo and framing.
    @State private var framedCache = FramedPhotoCache()
    /// The faces of the framed photo, measured off the main thread after each framing.
    @State private var framedPrint: FramedPrint?

    /// The template with the user's own words in it.
    private func worded(_ words: String?) -> MotionTemplate {
        guard let words else { return template }
        var template = template
        template.modelConfig.headline = words
        return template
    }

    private var headlineText: Binding<String> {
        Binding { headline ?? template.modelConfig.headline ?? "" } set: { headline = $0 }
    }

    private var isScene: Bool { template.modelConfig.knownScene != nil }

    /// The user can see this template and its preview, but can't use it until they subscribe.
    private var isLocked: Bool { template.requiresPro && !app.isPro }

    /// What the preview shows and what gets generated: the sample, or the user's photo with
    /// its fixes applied and the user's framing cropped in (the same `UIImage` until something
    /// changes).
    private var chosenPhoto: UIImage? { sample ?? framedCache.photo(for: session) }

    /// The whole upright photo the framing works on: the fixed one when a fix is applied.
    private var sourceCG: CGImage? { session.outputImage ?? session.sourceImage }

    /// The user can drag and pinch the preview: their own photo, once it is a bitmap, and big
    /// enough to have anything to move or zoom.
    private var canFrame: Bool {
        guard hasFixUI, !isLocked, let cg = sourceCG else { return false }
        return PhotoFraming.hasRoom(photoSize: CGSize(width: cg.width, height: cg.height))
    }

    /// Changes when the framing or the photo it applies to changes: the framed faces are measured again.
    private var framingKey: FramingKey {
        FramingKey(image: sourceCG.map { ObjectIdentifier($0) }, framing: session.framing)
    }

    /// The fixes only exist for the user's own photo, never for the Sample.
    private var hasFixUI: Bool { sample == nil }

    /// The faces and seed that place Old photo's marks. `.none` for the Sample photo, which has
    /// no photo to measure (amendment P.5).
    private var printContext: PrintContext {
        guard hasFixUI else { return .none }
        if session.framing.isIdentity { return session.printContext }
        // The framed photo's own faces, once measured; the whole photo's until then.
        if let framedPrint, framedPrint.key == framingKey { return framedPrint.context }
        return session.printContext
    }

    /// Generate waits while a fix runs or the photo's print isn't measured yet (the framed
    /// photo's included): a free video is never spent on a result the user hasn't seen.
    private var isPreparingPhoto: Bool {
        hasFixUI && (session.isPreparing || (!session.framing.isIdentity && sourceCG != nil && framedPrint?.key != framingKey))
    }

    var body: some View {
        GeometryReader { proxy in
            ScrollViewReader { page in
            ScrollView {
                VStack(spacing: 24) {
                    VStack(spacing: 12) {
                        preview(height: Self.previewHeight(visibleHeight: proxy.size.height))
                        if let report { PickNotice(report: report, page: page) }
                        lookRow
                        if let prompt = template.modelConfig.knownScene?.headlinePrompt {
                            HeadlineField(prompt: prompt, limit: template.modelConfig.knownScene?.headlineLimit ?? 24,
                                          headline: headlineText)
                        }
                        FilmPills(grain: $grain, light: $light)
                        // The Photo card sits under the Look row; it never moves the preview.
                        if hasFixUI, session.showsCard {
                            PhotoFixCard(session: session, look: look) { showCompare = true }
                        }
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: hasFixUI && session.showsCard)
                    info
                    MusicCard(song: $song, isCopying: $isCopying)
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity)
            }
            }
        }
        .background(Color.paper)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let picked, !hasLoadedPicked { hasLoadedPicked = true; pickerItem = picked }
            if let shot, !hasLoadedPicked { hasLoadedPicked = true; use(shot) }
            if isLocked, !hasSeenLockedHint {
                showLockedHint = true
                hasSeenLockedHint = true
            }
        }
        .toolbar { ToolbarItem(placement: .topBarTrailing) { FavoriteButton(id: template.id) } }
        // The action bar replaces the tab bar here, so the two never stack.
        .toolbar(.hidden, for: .tabBar)
        .safeAreaInset(edge: .bottom, spacing: 0) { actionBar }
        .photosPicker(isPresented: $showLibrary, selection: $pickerItem, matching: .images, preferredItemEncoding: .current, photoLibrary: .shared())
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            Task { await loadPhoto(item) }
        }
        // The look preview and the chips need the new photo as a bitmap: made once, off the main thread.
        .task(id: chosenPhoto) {
            await prepareLookPhoto()
            // The preview now shows the new framing: the still photo the fingers moved can go.
            // (Not when a newer photo already replaced this one.)
            guard !Task.isCancelled else { return }
            framingSettled += 1
        }
        .task(id: framingKey) { await measureFramedPrint() }
        .task(id: headline) {
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { previewHeadline = headline }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraView { $0.first.map(use) }.environment(app)
        }
        .fullScreenCover(item: $generationJob, onDismiss: { if !isInCover { ReviewPrompt.shared.finishedPageClosed() } }) { job in
            GenerationFlowView(template: job.template, photo: job.photo, finish: job.finish, photoInfo: job.photoInfo, music: job.music)
                .environment(app)
                .environment(finishCoordinator)
        }
        .sheet(isPresented: $showCompare) {
            PhotoCompareView(session: session, look: look)
        }
        .sheet(isPresented: $showPaywall) {
            PaywallView().environment(app)
        }
    }

    /// Big enough to judge the motion, small enough that the name shows without scrolling
    /// under the Look row.
    private static func previewHeight(visibleHeight: CGFloat) -> CGFloat {
        min(500, max(240, visibleHeight - 210))
    }

    // MARK: Preview

    private func preview(height: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.hero, style: .continuous)

        return ZStack {
            if isScene, chosenPhoto == nil, worded(previewHeadline) == template, look.resolved == .original, !grain, !light {
                // Nothing of the user's yet: the clip the gallery shows.
                TemplateSample(template: template, isPlaying: !isFramingLive)
                    .transition(.opacity)
            } else if look.resolved == .original, !grain, !light, !isScene {
                // No look: today's Canvas preview, at no extra cost.
                MotionPreview(image: chosenPhoto.map { Image(uiImage: $0) } ?? ArtworkCache.image(for: template),
                              config: template.modelConfig, isPlaying: !isFramingLive)
                    .transition(.opacity)
            } else if let lookPhoto {
                // The export's own renderer plus the look: exactly what gets generated. It pauses
                // while the generation flow covers this screen, which needs the cores.
                FinishedMotionPreview(photo: lookPhoto, depth: chosenPhoto?.photoDepth, config: worded(previewHeadline).modelConfig, look: look, grain: grain, light: light,
                                      isPlaying: generationJob == nil && !isFramingLive, print: printContext)
                    .transition(.opacity)
            } else {
                // A new photo is being prepared for the look: a moment.
                Color.black
                    .transition(.opacity)
            }
        }
        .id(chosenPhoto) // restart the loop + crossfade when the photo changes
        .transition(.opacity)
        // Switching between Original and a look crossfades; under Reduce Motion it just switches.
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: look)
        // A definite 9:16 size: exactly the framing that gets exported.
        .frame(width: (height * 9 / 16).rounded(), height: height)
        // Fingers on the preview move and zoom the photo inside the frame.
        .overlay {
            PhotoFramingLayer(photo: sourceCG, framing: session.framing, isEnabled: framingEnabled,
                              settled: framingSettled, isLive: $isFramingLive) { framing in
                session.framing = framing
            }
        }
        .overlay(alignment: .topTrailing) {
            if isLocked { ProLockChip().padding(12) }
        }
        .overlay(alignment: .topLeading) {
            Label(previewCaption, systemImage: "play.circle.fill")
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                // A see-through material was too faint over a bright sky.
                .foregroundStyle(.white)
                .background(.black.opacity(0.6), in: Capsule())
                .padding(12)
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
        }
        // While a fix runs the preview keeps the last good photo under a light sweep (or a static
        // dim under Reduce Motion).
        .overlay {
            if hasFixUI, session.isWorking { PhotoWorkingOverlay() }
        }
        .overlay {
            if isLoadingPhoto {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black.opacity(0.3))
            }
        }
        .overlay(alignment: .topTrailing) {
            if canFrame, !session.framing.isIdentity, !isFramingLive {
                Button { resetFraming() } label: {
                    Label("Reset", systemImage: "arrow.counterclockwise")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .foregroundStyle(.white)
                        .background(.black.opacity(0.6), in: Capsule())
                        .contentShape(Rectangle().inset(by: -8))
                }
                .buttonStyle(.plain)
                .padding(12)
                .accessibilityLabel("Reset framing")
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: session.framing.isIdentity)
        .clipShape(shape)
        .shadow(color: .black.opacity(0.18), radius: 18, y: 10)
        // The fixed photo crossfades in over 0.35 s; under Reduce Motion it swaps at once.
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: chosenPhoto)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(previewAccessibilityLabel)
        .accessibilityActions {
            if framingEnabled {
                Button("Zoom in") { nudgeFraming(zoom: 1.25) }
                Button("Zoom out") { nudgeFraming(zoom: 1 / 1.25) }
                Button("Move photo left") { nudgeFraming(dx: -0.15) }
                Button("Move photo right") { nudgeFraming(dx: 0.15) }
                Button("Move photo up") { nudgeFraming(dy: -0.15) }
                Button("Move photo down") { nudgeFraming(dy: 0.15) }
                if !session.framing.isIdentity { Button("Reset framing") { resetFraming() } }
            }
        }
    }

    // MARK: Framing

    /// Fingers and VoiceOver can frame the photo: not for the Sample, nor while a photo loads, a
    /// fix runs or the generation flow covers the screen.
    private var framingEnabled: Bool {
        canFrame && generationJob == nil && !isLoadingPhoto && !session.isWorking
    }

    private func resetFraming() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { session.framing = .identity }
    }

    /// The same framing as a drag and a pinch, for VoiceOver: `dx` and `dy` are fractions of the frame.
    private func nudgeFraming(dx: Double = 0, dy: Double = 0, zoom: Double = 1) {
        guard let cg = sourceCG else { return }
        let before = session.framing
        let after = before.adjusted(
            photoSize: CGSize(width: cg.width, height: cg.height), drag: CGSize(width: dx, height: dy),
            magnification: zoom, anchor: CGPoint(x: 0.5, y: 0.5))
        if after == before {
            // At the zoom limit or the photo's edge: say so, since nothing on screen changes.
            UIAccessibility.post(notification: .announcement, argument: "Can't go further")
        } else {
            session.framing = after
        }
    }

    /// Faces of the framed photo (Old photo's marks keep clear of them), measured once per framing.
    private func measureFramedPrint() async {
        let key = framingKey
        guard hasFixUI, !key.framing.isIdentity, let source = sourceCG else { return }
        guard let cropped = key.framing.crop(source) else {
            framedPrint = FramedPrint(key: key, context: session.printContext) // nothing to measure: don't wait on it
            return
        }
        let context = await Task.detached(priority: .userInitiated) { PrintContext.make(photo: cropped) }.value
        guard !Task.isCancelled, key == framingKey else { return }
        framedPrint = FramedPrint(key: key, context: context)
    }

    private var previewAccessibilityLabel: String {
        var label = "\(template.name) live motion preview, \(previewCaption)"
        // "Your photo, restored": what was done to it, the same words as the Photo card.
        if hasFixUI, let fixes = session.appliedFixes.summary { label += ", \(fixes.lowercased())" }
        if look.resolved != .original { label += ", \(look.spokenName) look" }
        return label
    }

    private var previewCaption: String {
        if sample != nil { return "Sample photo" }
        if session.hasPhoto { return "Your photo" }
        return "Sample"
    }

    // MARK: Look

    /// Original · B&W · Old photo, directly under the preview.
    private var lookRow: some View {
        LookChipRow(selection: $look, photo: lookPhoto, tuning: LookTuning(effects: template.modelConfig.effects),
                    print: printContext)
            .sensoryFeedback(.selection, trigger: look) { _, _ in app.hapticsEnabled }
    }

    /// What the look preview and the look chips draw: the chosen photo prepared for them, or the
    /// template's artwork. Nil only while a newly chosen photo is being prepared.
    private var lookPhoto: CGImage? {
        guard let chosenPhoto else { return ArtworkCache.cgImage(for: template) }
        if let lookSource, lookSource.photo === chosenPhoto { return lookSource.image }
        return FinishedMotionPreview.cachedRenderablePhoto(for: chosenPhoto)
    }

    private func prepareLookPhoto() async {
        guard let photo = chosenPhoto, lookPhoto == nil,
              let image = await FinishedMotionPreview.renderablePhoto(for: photo),
              photo === chosenPhoto // a newer choice replaced this one
        else { return }
        lookSource = LookSource(photo: photo, image: image)
    }

    private var info: some View {
        VStack(spacing: 10) {
            if let badge = template.primaryBadge { TagBadge(kind: badge) }
            Text(template.name)
                .font(.display(.largeTitle))
                .multilineTextAlignment(.center)
            Text(template.tagline)
                .font(.body)
                .foregroundStyle(Color.muted)
                .multilineTextAlignment(.center)
            specs
                .padding(.top, 8)
            Text(footerHint)
                .font(.footnote)
                .foregroundStyle(Color.muted)
                .multilineTextAlignment(.center)
                .padding(.top, 6)
        }
    }

    private var footerHint: String {
        if canFrame { return "We crop your photo to 9:16. Drag the preview to reposition it, pinch to zoom." }
        return CameraBase.isAvailable
            ? "We crop your photo to 9:16 automatically."
            : "Camera isn't available here (e.g. in the Simulator). Use Library or Sample."
    }

    /// How the template moves, what it is for and what it adds, from its `model_config`.
    private var specs: some View {
        let motion = template.modelConfig.knownScene?.label ?? template.modelConfig.motionType.label
        let seconds = template.duration.formatted(.number.precision(.fractionLength(0...1)))
        let intensity = template.modelConfig.intensity.label
        let effects = template.modelConfig.effects.map(\.label)
        var rows = [("Motion", motion), ("Length", "\(seconds)s"), ("Intensity", intensity),
                    ("Best for", template.bestFor)]
        if !effects.isEmpty { rows.append(("Effects", effects.joined(separator: " · "))) }
        return VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 { Divider() }
                specRow(row.0, value: row.1)
            }
        }
        .cardSurface(padding: 0)
    }

    private func specRow(_ title: String, value: String) -> some View {
        // Side by side; the value drops under its title when the two no longer fit.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                Text(title).foregroundStyle(Color.muted)
                Spacer(minLength: 0)
                Text(value).fontWeight(.medium).lineLimit(1)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Color.muted)
                Text(value).fontWeight(.medium)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.subheadline)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }

    // MARK: Action bar

    private var actionBar: some View {
        VStack(spacing: 8) {
            if isLocked {
                if showLockedHint { lockedHint }
                PrimaryButton(title: template.isEarlyAccess ? "Unlock Early Access" : "Unlock with Pro",
                              systemImage: "lock.open.fill") { showPaywall = true }
            } else if chosenPhoto == nil {
                sourceButtons
            } else {
                HStack(spacing: 10) {
                    changePhotoMenu
                    if isPreparingPhoto {
                        // A fix is running: nothing to generate from yet.
                        PrimaryButton(title: "Preparing photo…", systemImage: nil, isLoading: true) {}
                    } else {
                        PrimaryButton(title: "Generate Video", systemImage: "wand.and.stars", isLoading: isLoadingPhoto) { generate() }
                            .disabled(isCopying)
                    }
                }
            }

            Text(footnote)
                .font(.caption)
                .foregroundStyle(Color.muted)
                .multilineTextAlignment(.center)
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background { Color.surface.ignoresSafeArea(edges: .bottom) }
        .overlay(alignment: .top) { Rectangle().fill(Color.hairline).frame(height: 0.75) }
        // The bar covers the page, so it stops growing before it hides it.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    /// One-time tip on the first locked template: you can look around, but making a video needs Pro.
    private var lockedHint: some View {
        HStack(spacing: 8) {
            Image(systemName: "eye.fill").foregroundStyle(Color.brass)
            Text("Preview free · Generate with Pro")
                .font(.footnote.weight(.semibold))
            Spacer(minLength: 0)
            Button {
                withAnimation(.easeOut(duration: 0.2)) { showLockedHint = false }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss tip")
        }
        .padding(.leading, 14)
        .background(Color.lift, in: .rect(cornerRadius: Radius.control))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    /// One tap to the library, the camera, or a built-in sample.
    private var sourceButtons: some View {
        HStack(spacing: 10) {
            sourceButton("Library", systemImage: "photo.on.rectangle.angled", prominent: true) { showLibrary = true }
            sourceButton("Camera", systemImage: "camera.fill", enabled: CameraBase.isAvailable) { showCamera = true }
            sourceButton("Sample", systemImage: "sparkles") { useSample() }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func sourceButton(
        _ title: String,
        systemImage: String,
        prominent: Bool = false,
        enabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) { SourceLabel(title: title, systemImage: systemImage, prominent: prominent) }
        .buttonStyle(PressableButtonStyle())
        .disabled(!enabled || isLoadingPhoto)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(title == "Sample" ? "Use a sample photo" : "Choose from \(title)")
    }

    private var changePhotoMenu: some View {
        Menu {
            Button { showLibrary = true } label: {
                Label("Photo Library", systemImage: "photo.on.rectangle.angled")
            }
            if CameraBase.isAvailable {
                Button { showCamera = true } label: {
                    Label("Take Photo", systemImage: "camera")
                }
            }
            Button { useSample() } label: {
                Label("Use Sample Photo", systemImage: "sparkles")
            }
            // Restore and Colorize act on the user's own photo, not the Sample.
            if hasFixUI { PhotoFixMenuSection(session: session) }
        } label: {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.primary)
                .frame(width: 52, height: 52)
                .background(Color.lift, in: .rect(cornerRadius: Radius.control))
                .contentShape(.rect(cornerRadius: Radius.control))
        }
        .disabled(isLoadingPhoto)
        .accessibilityLabel("Photo options")
    }

    private var footnote: String {
        if app.isPro { return "Pro · unlimited · \(app.effectiveQuality.label)" }
        if isLocked {
            return template.isEarlyAccess
                ? "Early-access templates are part of TrendFrame Pro"
                : "This template is part of TrendFrame Pro. Free: \(TemplateCatalog.all.filter { !$0.requiresPro }.map(\.name).joined(separator: ", "))"
        }
        let left = app.remainingFreeGenerations
        return left == 0
            ? "You've used today's free videos. Resets at midnight."
            : "\(left) of \(AppModel.freeDailyLimit) free videos left today · made on your iPhone"
    }

    private func generate() {
        // A Pro template can't be used without Pro, whatever got us here.
        guard !isLocked else { showPaywall = true; return }
        // Never spend a free video on a photo a fix is still working on.
        guard let photo = chosenPhoto, !isPreparingPhoto else { return }
        app.refreshDailyUsage() // the day may have rolled over while the app stayed open
        guard app.canGenerate else {
            showPaywall = true
            return
        }
        // The photo carries what was done to it and its print context to the clip, so every later
        // re-finish draws the same marks (amendment P.5). The Sample photo has neither.
        let info = hasFixUI ? ClipPhotoInfo(fixes: session.appliedFixes, print: printContext) : .unknown
        generationJob = GenerationJob(template: worded(headline), photo: photo, finish: ClipFinish(look: look, grain: grain, light: light), photoInfo: info, music: song?.file)
    }

    // MARK: Photo loading

    private func loadPhoto(_ item: PhotosPickerItem) async {
        let request = UUID()
        photoRequest = request
        report = nil
        isLoadingPhoto = true
        defer {
            if photoRequest == request { isLoadingPhoto = false }
            pickerItem = nil
        }
        do {
            let image = try await ImageLoader.load(item)
            guard photoRequest == request else { return } // a newer choice replaced this one
            setOwnPhoto(image)
        } catch {
            guard photoRequest == request else { return }
            report = PickReport(title: "Couldn't open that photo", why: PickTrouble.why(1, error))
        }
    }

    /// Camera photos arrive at once and replace any library load still in flight.
    private func use(_ shot: Shot) {
        guard case .photo(let data) = shot.kind, let image = UIImage(data: data) else { return }
        photoRequest = UUID()
        report = nil
        isLoadingPhoto = false
        setOwnPhoto(image)
    }

    private func setOwnPhoto(_ image: UIImage) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { sample = nil }
        session.setPhoto(image)
    }

    private func useSample() {
        let request = UUID()
        photoRequest = request
        report = nil
        if let cached = ArtworkCache.cachedSamplePhoto(for: template) {
            isLoadingPhoto = false
            withAnimation(.easeInOut(duration: 0.35)) { sample = cached }
            return
        }
        // The first time, the full-size sample is drawn off the main thread.
        isLoadingPhoto = true
        Task {
            let image = await ArtworkCache.samplePhoto(for: template)
            guard photoRequest == request else { return } // a newer choice replaced this one
            isLoadingPhoto = false
            guard let image else { return }
            withAnimation(.easeInOut(duration: 0.35)) { sample = image }
        }
    }
}

/// Crops the user's photo to its framing, once per photo and framing, so the screen can compare
/// the result by identity like any other photo (`.task(id:)`, `.id`, the preview cache).
@MainActor
private final class FramedPhotoCache {
    private var memo: (source: CGImage, framing: PhotoFraming, image: UIImage)?

    func photo(for session: PhotoSession) -> UIImage? {
        let framing = session.framing
        // The automatic crop (or no bitmap yet): the photo as it is.
        guard !framing.isIdentity, let source = session.outputImage ?? session.sourceImage else {
            memo = nil // the previous photo's full-size bitmap must not outlive its photo
            return session.photo
        }
        if let memo, memo.source === source, memo.framing == framing { return memo.image }
        guard let cropped = framing.crop(source) else { return session.photo }
        let image = UIImage(cgImage: cropped, scale: 1, orientation: .up)
        let size = CGSize(width: source.width, height: source.height), window = framing.window(photoSize: size)
        image.photoDepth = session.original?.photoDepth?.cropped(to: CGRect(x: window.minX / size.width, y: window.minY / size.height,
                                                                            width: window.width / size.width, height: window.height / size.height))
        memo = (source, framing, image)
        return image
    }
}

/// Which photo and which framing a measurement belongs to.
private struct FramingKey: Hashable {
    let image: ObjectIdentifier?
    let framing: PhotoFraming
}

private struct FramedPrint {
    let key: FramingKey
    let context: PrintContext
}

/// The photo `FinishedMotionPreview.renderablePhoto(for:)` made, and the photo it was made from.
private struct LookSource {
    let photo: UIImage
    let image: CGImage
}

/// Identifies one generation run so `fullScreenCover(item:)` gets a fresh flow each time.
struct GenerationJob: Identifiable {
    let id = UUID()
    let template: MotionTemplate
    let photo: UIImage
    /// What the clip is finished with: the look chosen on the template screen.
    let finish: ClipFinish
    /// What was done to the photo and where Old photo's marks go: it goes with the clip.
    var photoInfo: ClipPhotoInfo = .unknown
    var music: SetClipFile?
}

#Preview {
    NavigationStack {
        TemplateDetailView(template: TemplateCatalog.all[0], session: PhotoSession(), look: .constant(.oldPhoto))
    }
    .environment(AppModel())
    .environment(FinishCoordinator())
}

/// Library, Camera or Sample: a symbol over its name, three in a row.
struct SourceLabel: View {
    let title: String
    let systemImage: String
    var prominent = false

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
            Text(title)
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, minHeight: 58, maxHeight: .infinity)
        .foregroundStyle(prominent ? Color.onBrand : Color.primary)
        .background(prominent ? Color.brandFill : Color.lift, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
    }
}
