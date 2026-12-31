import PhotosUI
import SwiftUI
import UIKit

/// One of LineCut's designs for several photos: its sample, your photos in order, and its words.
/// Once there are photos, the sample gives way to the same design made from them.
struct PhotoSetView: View {
    let set: PhotoSet

    @Environment(AppModel.self) private var app
    @Environment(FinishCoordinator.self) private var finishCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.isInCover) private var isInCover

    @State private var texts: [String]
    /// The words under each photo of One day, as last written by the app.
    @State private var stamped: [String]
    @State private var picks: [PhotosPickerItem] = []
    @State private var items: [PhotoSetItem] = []
    @State private var loading: Task<Void, Never>?
    /// How many there will be once loading ends.
    @State private var expected = 0
    @State private var preview: URL?
    @State private var isPreviewing = false
    @State private var isStarting = false
    @State private var job: Job?
    @State private var showPaywall = false
    @State private var report: PickReport?
    /// The tune in the preview, and whether the preview is in sight.
    @State private var tuneInside: Tune?
    @State private var isInSight = true
    /// Whether the clips are heard in the video, and in the preview.
    @State private var sound = false
    @State private var isHeard = false
    @State private var song: Song?
    @State private var wide: Bool
    @State private var grain = false
    @State private var light = false
    /// The order before "Pick for me", to go back to.
    @State private var previousOrder: [UUID]?
    @State private var fixing: UUID?
    @State private var fix: Task<Void, Never>?
    @State private var note: String?
    /// Chosen on the page before this one, to add as it opens.
    @State private var waiting: [PhotosPickerItem]
    @State private var taken: [Shot]
    @State private var isFilming = false
    /// Choosing more, to go with the ones already here.
    @State private var isAdding = false
    @State private var more: [PhotosPickerItem] = []
    /// The name Surprise gave it, until the photos are replaced.
    @State private var title: String?
    @State private var isCopying = false
    /// Set by a tap. Until then the video plays unless the iPhone is set not to.
    @State private var tapped: Bool?
    @FocusState private var typing: Int?

    private struct Job: Identifiable {
        let id = UUID()
        let template: MotionTemplate
        let photo: UIImage
        let set: PhotoSetJob
    }

    /// What the preview shows. A change makes a new one.
    private struct PreviewKey: Equatable {
        struct Photo: Equatable { var id: UUID; var looks: Set<PhotoLook> }
        var photos: [Photo], texts: [String], song: Song?
        var sound: Bool, wide: Bool, grain: Bool, light: Bool, isActive: Bool
    }
    private var previewKey: PreviewKey {
        PreviewKey(photos: items.map { .init(id: $0.id, looks: $0.looks) }, texts: texts, song: song, sound: sound && hasClips, wide: wide, grain: grain, light: light,
                   isActive: scenePhase == .active && job == nil && loading == nil && fixing == nil)
    }

    init(set: PhotoSet, picks: [PhotosPickerItem] = [], shots: [Shot] = [], items: [PhotoSetItem] = [], texts: [String]? = nil, wide: Bool = false, title: String? = nil) {
        self.set = set
        _title = State(initialValue: title)
        let words = texts ?? set.lines.map(\.text)
        _texts = State(initialValue: words)
        _stamped = State(initialValue: Array(words.dropFirst()))
        _items = State(initialValue: items)
        _waiting = State(initialValue: picks)
        _taken = State(initialValue: shots)
        _wide = State(initialValue: wide && set.suitsWide)
    }

    private var spots: Int { self.set.room(texts) }
    /// A few more than it uses, so "Pick for me" has a choice.
    private var limit: Int { self.set.most == 1 ? 1 : self.set.most + 3 }
    private var hasSound: Bool { song != nil || sound && hasClips }
    /// The beat its photos land on, when it has one of the tunes.
    private var beat: Beat? { self.set.keepsBeat ? song?.tune?.beat : nil }
    private var seconds: Int { Int(self.set.slots(texts, beat: beat).reduce(0) { $0 + $1.length }.rounded()) }
    private var hasClips: Bool { items.prefix(spots).contains { $0.clip != nil } }

    var body: some View {
        GeometryReader { proxy in
            ScrollViewReader { page in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    player(height: max(260, min(560, proxy.size.height * 0.62)), width: proxy.size.width - 40)
                    if let report { PickNotice(report: report, page: page) }
                    if set.suitsWide { shapePicker }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(set.title).font(.display(.title)).accessibilityAddTraits(.isHeader)
                        Text(set.detail).foregroundStyle(Color.muted)
                        Text("\(set.count == "One photo per word" ? "One photo or clip per word" : set.most == 1 ? "1 photo or clip" : "\(set.most) photos or clips") · \(seconds)s").font(.footnote).foregroundStyle(Color.muted)
                    }
                    if !items.isEmpty || loading != nil { photosCard }
                    wordsCard
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Finish").font(.display(.title3)).accessibilityAddTraits(.isHeader)
                        FilmPills(grain: $grain, light: $light)
                    }
                    .cardSurface()
                    if hasClips { soundCard }
                    MusicCard(song: $song, isHeard: $isHeard, note: set.keepsBeat ? "With these tunes, photos land on the beat." : nil, isCopying: $isCopying)
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            }
        }
        .background(Color.paper)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { FavoriteButton(id: set.templateID) }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { typing = nil }.fontWeight(.semibold)
            }
        }
        // Out of the way of the keyboard and its Done button.
        .safeAreaInset(edge: .bottom, spacing: 0) { if typing == nil { actionBar } }
        .onChange(of: picks) { _, now in if !now.isEmpty { load(now) } }
        .onChange(of: items.map(\.id)) { if loading == nil { stamp() } }
        .task(id: previewKey) { await makePreview() }
        .onChange(of: more) { _, now in if !now.isEmpty { load(now, adding: true); more = [] } }
        .onAppear {
            if !waiting.isEmpty { load(waiting); waiting = [] }
            if !taken.isEmpty { load(taken); taken = [] }
        }
        .onDisappear { if job == nil, !isFilming { loading?.cancel(); fix?.cancel(); drop() } }
        .photosPicker(isPresented: $isAdding, selection: $more, maxSelectionCount: max(1, limit - items.count), selectionBehavior: .ordered, matching: .any(of: [.images, .videos]), preferredItemEncoding: .current)
        .fullScreenCover(isPresented: $isFilming) {
            CameraView(most: items.isEmpty ? set.most : max(1, limit - items.count), seconds: set.longest(texts, beat: beat)) { load($0, adding: true) }.environment(app)
        }
        .fullScreenCover(item: $job, onDismiss: { if !isInCover { ReviewPrompt.shared.finishedPageClosed() } }) { job in
            GenerationFlowView(template: job.template, photo: job.photo, set: job.set)
                .environment(app)
                .environment(finishCoordinator)
        }
        .sheet(isPresented: $showPaywall) { PaywallView().environment(app) }
        .popup { $0.alert("Nothing changed", isPresented: Binding(get: { note != nil }, set: { if !$0 { note = nil } })) { Button("OK", role: .cancel) {}.keyboardShortcut(.defaultAction) } message: { Text(note ?? "") } }
    }

    // MARK: Preview

    private var plays: Bool { tapped ?? (!reduceMotion && UIAccessibility.isVideoAutoplayEnabled) }

    private var shapePicker: some View {
        Picker("Shape", selection: $wide) {
            Text("Tall 9:16").tag(false)
            Text("Wide 16:9").tag(true)
        }
        .pickerStyle(.segmented)
    }

    private func player(height: CGFloat, width: CGFloat) -> some View {
        let frame = wide ? CGSize(width: width, height: width * 9 / 16) : CGSize(width: height * 9 / 16, height: height)
        // Most samples are tall: they stay whole in a wide frame.
        let isWhole = preview != nil || !wide || set.wideSampleURL != nil
        return ZStack {
            Color.black
            ZStack {
                if let cover = wide && set.wideSampleURL != nil ? UIImage(named: "\(set.templateID)-wide.jpg") : set.cover, preview == nil { Image(uiImage: cover).resizable().scaledToFill() }
                if let url = preview ?? (!plays ? nil : wide ? set.wideSampleURL ?? set.sampleURL : set.sampleURL) {
                    LoopingPlayerView(url: url, isPlaying: job == nil && plays, isMuted: !isHeard)
                }
            }
            .frame(width: isWhole ? frame.width : frame.height * 9 / 16, height: frame.height).clipped()
        }
        .frame(width: frame.width, height: frame.height)
        // At the bottom, where no design puts its words.
        .overlay(alignment: .bottomLeading) {
            Text(preview == nil ? "Sample" : "Yours")
                .font(.caption.weight(.semibold)).foregroundStyle(.white)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(.black.opacity(0.6), in: .rect(cornerRadius: 8)).padding(12)
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
        }
        .overlay {
            if !plays, !isPreviewing {
                Image(systemName: "play.fill").font(.title2).foregroundStyle(.white).padding(18).background(.black.opacity(0.55), in: .circle)
            }
        }
        .overlay { if isPreviewing { ProgressView().tint(.white).padding(16).background(.black.opacity(0.55), in: .circle) } }
        .clipShape(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
        .contentShape(.rect)
        .onTapGesture { tapped = !plays }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(plays ? "Playing" : "Paused")
        .accessibilityAction { tapped = !plays }
        .accessibilityLabel(preview == nil ? "Sample of \(set.title)" : "\(set.title) with your \(hasClips ? "clips" : "photos")")
        .onGeometryChange(for: Bool.self) { $0.frame(in: .scrollView).maxY > $0.size.height * 0.4 } action: { isInSight = $0 }
        // Someone who scrolls up while a tune plays sees the photos land on its beat, so it goes on in the preview.
        .onChange(of: set.keepsBeat && isInSight && !isPreviewing && plays && tuneInside != nil && tuneInside == TunePlayer.shared.playing) { _, meets in if meets { isHeard = true } }
        .overlay { if preview != nil, hasSound, plays { SoundButton(isOn: $isHeard).padding(8).frame(width: frame.width, height: frame.height, alignment: .topTrailing) } }
    }

    /// Makes a small version with the photos and words as they are now.
    private func makePreview() async {
        guard scenePhase == .active, job == nil, loading == nil, fixing == nil else { isPreviewing = false; return }
        guard !items.isEmpty else { drop(); isPreviewing = false; return }
        // While someone types, only the last words are worth drawing.
        if preview != nil { try? await Task.sleep(for: .milliseconds(700)) }
        guard !Task.isCancelled else { return }
        isPreviewing = true
        let items = Array(items.prefix(spots)), blank = blankJob(items.count), tune = song?.tune
        let url = ClipStorage.temporaryURL(for: "preview-\(UUID().uuidString).mp4")
        let work = Task.detached(priority: .userInitiated) {
            let photos = items.compactMap { $0.photo(maxPixels: 1200) }
            guard photos.count == items.count else { throw PhotoSetError.photos }
            var job = blank
            job.photos = photos
            try await PhotoSetRenderer(job, size: job.size(short: 540)).write(to: url) { _ in }
        }
        do {
            try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled else { try? FileManager.default.removeItem(at: url); return }
            let old = preview
            preview = url
            tuneInside = tune
            isPreviewing = false
            // The old picture stays up until the new one has a frame.
            try? await Task.sleep(for: .seconds(1))
            if let old { try? FileManager.default.removeItem(at: old) }
        } catch {
            try? FileManager.default.removeItem(at: url)
            if !Task.isCancelled { isPreviewing = false }
        }
    }

    /// Everything about the video but its photos.
    private func blankJob(_ count: Int) -> PhotoSetJob {
        PhotoSetJob(plan: PhotoSetPlan(set, texts: texts, photos: count, wide: wide, beat: beat), photos: [], sound: sound && hasClips, music: song?.file, title: title, grain: grain, light: light)
    }

    private func drop() {
        if let preview { try? FileManager.default.removeItem(at: preview) }
        preview = nil
    }

    // MARK: Photos

    private var photosCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            let title = Text(items.contains { $0.clip != nil } ? "Your photos and clips" : "Your photos").font(.display(.title3)).accessibilityAddTraits(.isHeader)
            // Beside the title and not after the last photo, where it would be out of sight.
            ViewThatFits(in: .horizontal) {
                HStack { title; Spacer(minLength: 8); addMenu }
                VStack(alignment: .leading, spacing: 8) { title; addMenu }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        Menu {
                            if index > 0 { Button("Move earlier", systemImage: "arrow.left") { withAnimation { items.swapAt(index, index - 1) } } }
                            if index + 1 < items.count { Button("Move later", systemImage: "arrow.right") { withAnimation { items.swapAt(index, index + 1) } } }
                            if item.clip == nil {
                                Section("Fix this photo") {
                                    ForEach(PhotoLook.allCases, id: \.self) { look in
                                        if look != .colorize || item.canColorize {
                                            Toggle(look.title, systemImage: look.symbol, isOn: Binding(get: { item.looks.contains(look) }, set: { _ in apply(look, to: item) }))
                                        }
                                    }
                                }
                            }
                            Button("Remove", systemImage: "trash", role: .destructive) { withAnimation { items.removeAll { $0.id == item.id } } }.tint(.red)
                        } label: {
                            Image(uiImage: item.picture).resizable().scaledToFill().frame(width: 66, height: 88)
                                .clipShape(.rect(cornerRadius: 10)).opacity(index < spots ? 1 : 0.35)
                                .overlay(alignment: .bottomTrailing) {
                                    if item.clip != nil { Image(systemName: "video.fill").font(.system(size: 11)).foregroundStyle(.white).padding(5).background(.black.opacity(0.6), in: .circle).padding(4) }
                                }
                                .overlay { if fixing == item.id { ProgressView().tint(.white).padding(8).background(.black.opacity(0.55), in: .circle) } }
                                .contentShape(.rect)
                        }
                        .disabled(loading != nil || fixing != nil)
                        .accessibilityLabel("\(item.clip == nil ? "Photo" : "Clip") \(index + 1) of \(items.count)")
                        .accessibilityValue(PhotoLook.allCases.filter(item.looks.contains).map(\.title).joined(separator: ", "))
                    }
                    if loading != nil { ProgressView().frame(width: 66, height: 88) }
                }
            }
            // There from the start of loading, so the page doesn't jump when it ends.
            if (loading == nil ? items.count : expected) > 1, set != .beforeAfter {
                Button { withAnimation { arrange() } } label: {
                    Label(previousOrder == nil ? "Pick for me" : "Restore order", systemImage: previousOrder == nil ? "wand.and.stars" : "arrow.uturn.backward")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color.lift, in: .rect(cornerRadius: Radius.control))
                        .contentShape(.rect(cornerRadius: Radius.control))
                }
                .buttonStyle(PressableButtonStyle()).disabled(loading != nil || fixing != nil).opacity(loading == nil ? 1 : 0.4)
                .accessibilityHint("Matches framing and clip length to the places")
            }
            Text(hint).font(.footnote).foregroundStyle(Color.muted)
        }
        .cardSurface()
    }

    private var addMenu: some View {
        Menu {
            if CameraBase.isAvailable { Button("Camera", systemImage: "camera") { film() } }
            Button("Photos and clips", systemImage: "photo.on.rectangle.angled") { isAdding = true }
        } label: {
            Label("Add", systemImage: "plus").font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
                .padding(.horizontal, 14).frame(minHeight: 44).background(Color.lift, in: .rect(cornerRadius: Radius.control)).contentShape(.rect(cornerRadius: Radius.control))
        }
        .disabled(loading != nil || fixing != nil || items.count >= limit).opacity(items.count < limit ? 1 : 0.4)
        .accessibilityLabel("Add photos or clips")
    }

    private func film() {
        // The camera needs the sound for itself.
        isHeard = false
        isFilming = true
    }

    private var hint: String {
        let isPhoto = items.isEmpty || items.contains { $0.clip == nil }, isAlone = (loading == nil ? items.count : expected) == 1
        var text = isPhoto ? "Tap a photo to restore it, change its look or move it." : "Tap one to move or remove it."
        // One alone has nowhere to move to.
        if isAlone { text = isPhoto ? "Tap the photo to restore it or change its look." : "Tap the clip to remove it." }
        if items.count < spots, loading == nil { text = "\(items.count) of \(spots) chosen. \(isAlone ? "It repeats" : "They repeat") to fill the rest. " + text }
        if items.count > spots { text = spots == 1 ? "Only the first one is used. " + text : "Only the first \(spots) fit. " + text }
        if set == .oneDay { text += " They start in the order they were taken." }
        if set == .beforeAfter { text += " The older one goes first." }
        if set == .peopleFirst { text += " Those with faces go first." }
        if set == .moments { text += " Photos with a person or a pet in front look best." }
        if clipsRunShort { text += " A clip that's too short holds its last picture." }
        return text
    }

    /// Whether a clip ends before a place it fills does.
    private var clipsRunShort: Bool {
        guard hasClips else { return false }
        let used = Array(items.prefix(spots)), plan = PhotoSetPlan(set, texts: texts, photos: used.count, beat: beat)
        return plan.runs.contains { run in
            guard let clip = used[plan.pictures[run.lowerBound]].clip else { return false }
            return clip.duration + 0.1 < run.reduce(0) { $0 + plan.slots[$1].length }
        }
    }

    private func arrange() {
        if let previousOrder {
            items.sort { (previousOrder.firstIndex(of: $0.id) ?? .max) < (previousOrder.firstIndex(of: $1.id) ?? .max) }
            self.previousOrder = nil
            return
        }
        let before = items
        previousOrder = before.map(\.id)
        items = set.arrangement(texts, candidates: before.map { ($0.clip?.duration, $0.picture.size.width / max(1, $0.picture.size.height)) }, wide: wide, beat: beat).map { before[$0] }
    }

    private func apply(_ look: PhotoLook, to item: PhotoSetItem) {
        guard fixing == nil else { return }
        fixing = item.id
        let wanted = look.switched(in: item.looks)
        fix = Task {
            defer { fixing = nil }
            do {
                let made = try await item.with(wanted)
                if wanted.contains(.colorize) { await PhotoFixer.shared.releaseColorizer() }
                guard !Task.isCancelled, let at = items.firstIndex(where: { $0.id == item.id }) else { return }
                items[at] = made
                if look == .restore, wanted.contains(.restore), !made.looks.contains(.restore) { note = "This photo already looks clean." }
            } catch {
                if !Task.isCancelled { note = "\(look.title) didn't work on this photo. Try again." }
            }
        }
    }

    private func load(_ picks: [PhotosPickerItem], adding: Bool = false) {
        fill(picks.count, adding: adding) { add in
            for pick in picks {
                guard !Task.isCancelled else { return }
                do { add(.success(try await PhotoSetItem.load(pick))) } catch { add(.failure(error)) }
            }
        }
        self.picks = []
    }

    private func load(_ shots: [Shot], adding: Bool = false) {
        fill(shots.count, adding: adding) { add in
            for shot in shots {
                guard !Task.isCancelled else { return }
                do { add(.success(try await PhotoSetItem.load(shot))) } catch { add(.failure(error)) }
            }
        }
    }

    private func useSamples() {
        let count = spots
        fill(count) { add in for item in await PhotoSetItem.samples(count) { add(.success(item)) } }
    }

    private func fill(_ count: Int, adding: Bool = false, _ work: @escaping @MainActor (@MainActor (Result<PhotoSetItem, any Error>) -> Void) async -> Void) {
        loading?.cancel()
        fix?.cancel()
        (items, report, previousOrder) = (adding ? items : [], nil, nil)
        if items.isEmpty { title = nil }
        expected = items.count + count
        loading = Task { @MainActor in
            var missing = 0, why: (any Error)?
            await work { item in
                guard !Task.isCancelled else { return }
                switch item {
                case .success(let item): items.append(item)
                case .failure(let error): (missing, why) = (missing + 1, why ?? error)
                }
            }
            guard !Task.isCancelled else { return }
            sort()
            loading = nil
            stamp()
            if missing > 0 { report = PickReport(title: items.isEmpty ? "Couldn't open \(missing == 1 ? "that one" : "those")" : "\(missing) couldn't be opened", why: PickTrouble.why(missing, why)) }
        }
    }

    /// Some designs have an order of their own. It can still be changed by hand.
    private func sort() {
        if set == .oneDay || set == .beforeAfter, items.allSatisfy({ $0.taken != nil }) { items.sort { $0.taken! < $1.taken! } }
        if set == .peopleFirst { items = items.filter { $0.faces != nil } + items.filter { $0.faces == nil } }
    }

    /// Writes the times under the photos of One day, but never over words someone typed.
    private func stamp() {
        guard set == .oneDay, !items.isEmpty else { return }
        let used = items.prefix(spots)
        for at in stamped.indices where texts[at + 1] == stamped[at] {
            let time = used[at % used.count].taken?.formatted(date: .omitted, time: .shortened) ?? set.lines[at + 1].text
            (texts[at + 1], stamped[at]) = (time, time)
        }
    }

    // MARK: Words

    private var wordsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Words").font(.display(.title3)).accessibilityAddTraits(.isHeader)
            ForEach(set.lines.indices, id: \.self) { index in
                VStack(alignment: .leading, spacing: 4) {
                    Text(set.lines[index].prompt).font(.caption).foregroundStyle(Color.muted).accessibilityHidden(true)
                    TextField(set.lines[index].prompt, text: $texts[index], axis: .vertical)
                        .lineLimit(1...3)
                        .focused($typing, equals: index)
                        .accessibilityLabel(set.lines[index].prompt)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(Color.lift, in: .rect(cornerRadius: Radius.control))
                }
            }
            Text(set == .bigWords ? "Each word gets a picture of its own." : "Leave a line empty to skip it.")
                .font(.footnote).foregroundStyle(Color.muted)
        }
        .cardSurface()
    }

    private var soundCard: some View {
        Toggle("Keep the sound of your clips", isOn: $sound)
            .tint(Color.brandFill)
            .cardSurface()
    }

    // MARK: Action bar

    private var actionBar: some View {
        // Large text gets a line per button.
        let row = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
        return VStack(spacing: 8) {
            if items.isEmpty, loading == nil {
                HStack(spacing: 10) {
                    picker { SourceLabel(title: "Library", systemImage: "photo.on.rectangle.angled", prominent: true) }
                        .accessibilityLabel(set.most == 1 ? "Choose a photo or clip" : "Choose photos and clips")
                    Button(action: film) { SourceLabel(title: "Camera", systemImage: "camera.fill") }.buttonStyle(PressableButtonStyle())
                        .disabled(!CameraBase.isAvailable).opacity(CameraBase.isAvailable ? 1 : 0.4)
                    Button(action: useSamples) { SourceLabel(title: "Sample", systemImage: "sparkles") }.buttonStyle(PressableButtonStyle())
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                row {
                    picker { quiet("Change", "photo.on.rectangle.angled") }.disabled(loading != nil)
                    PrimaryButton(title: loading == nil ? "Make video" : "Adding…", systemImage: loading == nil ? "wand.and.stars" : nil,
                                  isLoading: loading != nil || isStarting) { make() }
                        .disabled(fixing != nil || isCopying)
                }
            }
            Text(footnote).font(.caption).foregroundStyle(Color.muted).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background { Color.surface.ignoresSafeArea(edges: .bottom) }
        .overlay(alignment: .top) { Rectangle().fill(Color.hairline).frame(height: 0.75) }
        // The bar covers the page, so it stops growing before it hides it.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func picker(@ViewBuilder _ label: () -> some View) -> some View {
        PhotosPicker(selection: $picks, maxSelectionCount: limit, selectionBehavior: .ordered, matching: .any(of: [.images, .videos]),
                     preferredItemEncoding: .current, label: label)
            .buttonStyle(PressableButtonStyle())
    }

    private func quiet(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink)
            .padding(.horizontal, 14).frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : nil, minHeight: 52)
            .background(Color.lift, in: .rect(cornerRadius: Radius.control))
            .contentShape(.rect(cornerRadius: Radius.control))
    }

    private var footnote: String {
        if app.isPro { return "Pro · unlimited · \(app.effectiveQuality.label)" }
        let left = app.remainingFreeGenerations
        return left == 0
            ? "You've used today's free videos. Resets at midnight."
            : "\(left) of \(AppModel.freeDailyLimit) free videos left today · made on your iPhone"
    }

    private func make() {
        guard !items.isEmpty, loading == nil, fixing == nil, !isCopying, !isStarting, let template = set.template else { return }
        app.refreshDailyUsage() // the day may have rolled over while the app stayed open
        guard app.canGenerate else { showPaywall = true; return }
        typing = nil
        isStarting = true
        let items = Array(items.prefix(spots))
        var made = blankJob(items.count)
        Task {
            let photos = await Task.detached(priority: .userInitiated) { items.compactMap { $0.photo() } }.value
            isStarting = false
            guard photos.count == items.count else { report = PickReport(title: "Couldn't open those", why: "Choose your photos and clips again."); return }
            isHeard = false
            made.photos = photos
            job = Job(template: template, photo: items[0].picture, set: made)
        }
    }
}

#Preview {
    NavigationStack { PhotoSetView(set: .recap) }
        .environment(AppModel())
        .environment(FinishCoordinator())
}
