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

    @State private var texts: [String]
    /// The words under each photo of One day, as last written by the app.
    @State private var stamped: [String]
    @State private var picks: [PhotosPickerItem] = []
    @State private var items: [PhotoSetItem] = []
    @State private var loading: Task<Void, Never>?
    @State private var missing = 0
    @State private var preview: URL?
    @State private var isPreviewing = false
    @State private var isStarting = false
    @State private var job: Job?
    @State private var showPaywall = false
    @State private var failed = false
    /// Whether the clips are heard in the video, and in the preview.
    @State private var sound = false
    @State private var isHeard = false
    @FocusState private var typing: Int?

    private struct Job: Identifiable {
        let id = UUID()
        let template: MotionTemplate
        let photo: UIImage
        let set: PhotoSetJob
    }

    /// What the preview shows. A change makes a new one.
    private struct PreviewKey: Equatable { var photos: [UUID]; var texts: [String]; var sound: Bool; var isActive: Bool }

    init(set: PhotoSet) {
        self.set = set
        _texts = State(initialValue: set.lines.map(\.text))
        _stamped = State(initialValue: set.lines.dropFirst().map(\.text))
    }

    private var spots: Int { self.set.room(texts) }
    private var hasClips: Bool { items.prefix(spots).contains { $0.clip != nil } }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    player(height: max(260, min(560, proxy.size.height * 0.62)))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(set.title).font(.display(.title)).accessibilityAddTraits(.isHeader)
                        Text(set.detail).foregroundStyle(Color.muted)
                        Text("\(set.count == "One photo per word" ? "One photo or clip per word" : set.most == 1 ? "1 photo or clip" : "\(set.most) photos or clips") · \(set.seconds)s").font(.footnote).foregroundStyle(Color.muted)
                    }
                    if !items.isEmpty || loading != nil { photosCard }
                    wordsCard
                    if hasClips { soundCard }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Color.paper)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { typing = nil }.fontWeight(.semibold)
            }
        }
        // Out of the way of the keyboard and its Done button.
        .safeAreaInset(edge: .bottom, spacing: 0) { if typing == nil { actionBar } }
        .onChange(of: picks) { _, now in if !now.isEmpty { load(now) } }
        .onChange(of: items.map(\.id)) { if loading == nil { stamp() } }
        .task(id: PreviewKey(photos: items.map(\.id), texts: texts, sound: sound && hasClips, isActive: scenePhase == .active && job == nil && loading == nil)) { await makePreview() }
        .onDisappear { if job == nil { loading?.cancel(); drop() } }
        .fullScreenCover(item: $job, onDismiss: { ReviewPrompt.shared.finishedPageClosed() }) { job in
            GenerationFlowView(template: job.template, photo: job.photo, set: job.set)
                .environment(app)
                .environment(finishCoordinator)
        }
        .sheet(isPresented: $showPaywall) { PaywallView().environment(app) }
        .alert("Couldn't open those", isPresented: $failed) { Button("OK", role: .cancel) {} } message: { Text("Those photos or clips couldn't be opened. Try other ones.") }
    }

    // MARK: Preview

    private func player(height: CGFloat) -> some View {
        ZStack {
            Color.black
            if let cover = set.cover, preview == nil { Image(uiImage: cover).resizable().scaledToFill() }
            if let url = preview ?? (reduceMotion ? nil : set.sampleURL) {
                LoopingPlayerView(url: url, isPlaying: job == nil && !reduceMotion, isMuted: !isHeard)
            }
        }
        .frame(width: height * 9 / 16, height: height)
        // At the bottom, where no design puts its words.
        .overlay(alignment: .bottomLeading) {
            Text(preview == nil ? "Sample" : "Yours")
                .font(.caption.weight(.semibold)).foregroundStyle(.white)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(.black.opacity(0.6), in: .rect(cornerRadius: 8)).padding(12)
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
        }
        .overlay { if isPreviewing { ProgressView().tint(.white).padding(16).background(.black.opacity(0.55), in: .circle) } }
        .clipShape(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(preview == nil ? "Sample of \(set.title)" : "\(set.title) with your \(hasClips ? "clips" : "photos")")
        .overlay { if preview != nil, sound, hasClips, !reduceMotion { SoundButton(isOn: $isHeard).padding(8).frame(width: height * 9 / 16, height: height, alignment: .topTrailing) } }
    }

    /// Makes a small version with the photos and words as they are now.
    private func makePreview() async {
        guard scenePhase == .active, job == nil, loading == nil else { isPreviewing = false; return }
        guard !items.isEmpty else { drop(); isPreviewing = false; return }
        // While someone types, only the last words are worth drawing.
        if preview != nil { try? await Task.sleep(for: .milliseconds(700)) }
        guard !Task.isCancelled else { return }
        isPreviewing = true
        let items = Array(items.prefix(spots)), plan = PhotoSetPlan(set, texts: texts, photos: items.count), sound = sound && hasClips
        let url = ClipStorage.temporaryURL(for: "preview-\(UUID().uuidString).mp4")
        let work = Task.detached(priority: .userInitiated) {
            let photos = items.compactMap { $0.photo(maxPixels: 1200) }
            guard photos.count == items.count else { throw PhotoSetError.photos }
            try await PhotoSetRenderer(plan: plan, photos: photos, size: CGSize(width: 540, height: 960), sound: sound).write(to: url) { _ in }
        }
        do {
            try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled else { try? FileManager.default.removeItem(at: url); return }
            let old = preview
            preview = url
            isPreviewing = false
            // The old picture stays up until the new one has a frame.
            try? await Task.sleep(for: .seconds(1))
            if let old { try? FileManager.default.removeItem(at: old) }
        } catch {
            try? FileManager.default.removeItem(at: url)
            if !Task.isCancelled { isPreviewing = false }
        }
    }

    private func drop() {
        if let preview { try? FileManager.default.removeItem(at: preview) }
        preview = nil
    }

    // MARK: Photos

    private var photosCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(items.contains { $0.clip != nil } ? "Your photos and clips" : "Your photos").font(.display(.title3)).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        Menu {
                            if index > 0 { Button("Move earlier", systemImage: "arrow.left") { withAnimation { items.swapAt(index, index - 1) } } }
                            if index + 1 < items.count { Button("Move later", systemImage: "arrow.right") { withAnimation { items.swapAt(index, index + 1) } } }
                            Button("Remove", systemImage: "trash", role: .destructive) { withAnimation { items.removeAll { $0.id == item.id } } }
                        } label: {
                            Image(uiImage: item.picture).resizable().scaledToFill().frame(width: 66, height: 88)
                                .clipShape(.rect(cornerRadius: 10)).opacity(index < spots ? 1 : 0.35)
                                .overlay(alignment: .bottomTrailing) {
                                    if item.clip != nil { Image(systemName: "video.fill").font(.system(size: 11)).foregroundStyle(.white).padding(5).background(.black.opacity(0.6), in: .circle).padding(4) }
                                }
                                .contentShape(.rect)
                        }
                        .disabled(loading != nil)
                        .accessibilityLabel("\(item.clip == nil ? "Photo" : "Clip") \(index + 1) of \(items.count)")
                    }
                    if loading != nil { ProgressView().frame(width: 66, height: 88) }
                }
            }
            Text(hint).font(.footnote).foregroundStyle(Color.muted)
        }
        .cardSurface()
    }

    private var hint: String {
        var text = "Tap one to move or remove it."
        if items.count < spots, loading == nil { text = "\(items.count) of \(spots) chosen. They repeat to fill the rest. " + text }
        if items.count > spots { text = spots == 1 ? "Only the first one is used. " + text : "Only the first \(spots) fit. " + text }
        if set == .oneDay { text += " They start in the order they were taken." }
        if set == .beforeAfter { text += " The older one goes first." }
        if set == .peopleFirst { text += " Those with faces go first." }
        if clipsRunShort { text += " A clip that's too short holds its last picture." }
        if missing > 0 { text += " \(missing) couldn't be opened." }
        return text
    }

    /// Whether a clip ends before a place it fills does.
    private var clipsRunShort: Bool {
        guard hasClips else { return false }
        let used = Array(items.prefix(spots)), plan = PhotoSetPlan(set, texts: texts, photos: used.count)
        return plan.runs.contains { run in
            guard let clip = used[plan.pictures[run.lowerBound]].clip else { return false }
            return clip.duration + 0.1 < run.reduce(0) { $0 + plan.slots[$1].length }
        }
    }

    private func load(_ picks: [PhotosPickerItem]) {
        fill { add in
            for pick in picks {
                guard !Task.isCancelled else { return }
                add(await PhotoSetItem.load(pick))
            }
        }
        self.picks = []
    }

    private func useSamples() {
        let count = spots
        fill { add in for item in await PhotoSetItem.samples(count) { add(item) } }
    }

    private func fill(_ work: @escaping @MainActor (@MainActor (PhotoSetItem?) -> Void) async -> Void) {
        loading?.cancel()
        (items, missing) = ([], 0)
        loading = Task { @MainActor in
            await work { item in
                guard !Task.isCancelled else { return }
                if let item { items.append(item) } else { missing += 1 }
            }
            guard !Task.isCancelled else { return }
            sort()
            loading = nil
            stamp()
            if items.isEmpty { failed = true }
        }
    }

    /// Some designs have an order of their own. It can still be changed by hand.
    private func sort() {
        if set == .oneDay || set == .beforeAfter, items.allSatisfy({ $0.taken != nil }) { items.sort { $0.taken! < $1.taken! } }
        if set == .peopleFirst { items = items.filter { $0.faces != nil } + items.filter { $0.faces == nil } }
    }

    /// Writes the times under the photos of One day, but never over words someone typed.
    private func stamp() {
        guard set == .oneDay, items.contains(where: { $0.taken != nil }) else { return }
        let used = items.prefix(spots)
        for at in stamped.indices where texts[at + 1] == stamped[at] {
            let time = used[at % used.count].taken?.formatted(date: .omitted, time: .shortened) ?? ""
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
            row {
                if items.isEmpty, loading == nil {
                    picker {
                        Label(set.most == 1 ? "Photo or clip" : "Photos and clips", systemImage: "photo.badge.plus")
                            .font(.headline).foregroundStyle(Color.onBrand)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(Color.brandFill, in: .rect(cornerRadius: Radius.control))
                    }
                    Button(action: useSamples) { quiet("Sample", "sparkles") }.buttonStyle(PressableButtonStyle())
                } else {
                    picker { quiet("Change", "photo.on.rectangle.angled") }.disabled(loading != nil)
                    PrimaryButton(title: loading == nil ? "Make video" : "Adding…", systemImage: loading == nil ? "wand.and.stars" : nil,
                                  isLoading: loading != nil || isStarting) { make() }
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
        PhotosPicker(selection: $picks, maxSelectionCount: set.most, selectionBehavior: .ordered, matching: .any(of: [.images, .videos]),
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
        guard !items.isEmpty, loading == nil, !isStarting, let template = set.template else { return }
        app.refreshDailyUsage() // the day may have rolled over while the app stayed open
        guard app.canGenerate else { showPaywall = true; return }
        typing = nil
        isStarting = true
        let items = Array(items.prefix(spots)), plan = PhotoSetPlan(set, texts: texts, photos: items.count)
        Task {
            let photos = await Task.detached(priority: .userInitiated) { items.compactMap { $0.photo() } }.value
            isStarting = false
            guard photos.count == items.count else { failed = true; return }
            isHeard = false
            job = Job(template: template, photo: items[0].picture, set: PhotoSetJob(plan: plan, photos: photos, sound: sound && hasClips))
        }
    }
}

#Preview {
    NavigationStack { PhotoSetView(set: .recap) }
        .environment(AppModel())
        .environment(FinishCoordinator())
}
