import PhotosUI
import SwiftUI

/// A video made from this week's photos, or from a day of its own choosing, filling the screen.
/// Nothing is saved until someone makes the video.
struct SurpriseView: View {
    @Bindable var maker: SurpriseMaker
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @Environment(FinishCoordinator.self) private var finishCoordinator
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Page: Hashable { case edit, one(MotionTemplate) }
    @State private var path: [Page] = []
    @State private var choosing = false
    @State private var picks: [PhotosPickerItem] = []
    @State private var styling = false
    @State private var hiding = false
    @AppStorage(Appearance.key) private var appearance = Appearance.light
    /// How the page under this one looks, for "Match iPhone".
    let around: ColorScheme
    @State private var paused = false
    @State private var showPaywall = false
    @State private var isStarting = false
    @State private var job: Job?
    @State private var session = PhotoSession()
    @State private var look = LookID.original

    private struct Job: Identifiable { let id = UUID(), template: MotionTemplate, photo: UIImage, set: PhotoSetJob }

    private var showsVideo: Bool { maker.step == .ready || (maker.step == .working && !maker.items.isEmpty) }
    private var busy: Bool { maker.step == .working || isStarting }

    var body: some View {
        NavigationStack(path: $path) {
            page
                .toolbar(.hidden, for: .navigationBar)
                .navigationTitle(maker.title.isEmpty ? "Back" : maker.title)
                .navigationDestination(for: Page.self) { page in
                    switch page {
                    case .edit: PhotoSetView(set: maker.set, items: maker.composed.items, texts: maker.composed.texts, wide: maker.wide, title: maker.title)
                    case .one(let template): TemplateDetailView(template: template, session: session, look: $look)
                    }
                }
        }
        // The clock would be dark on black.
        .statusBarHidden(showsVideo && path.isEmpty)
        // Menus and questions over the black page are dark too, or their red words would be hard to read.
        .preferredColorScheme(showsVideo && path.isEmpty ? .dark : appearance.scheme ?? around)
        .onAppear { maker.open() }
        .photosPicker(isPresented: $choosing, selection: $picks, maxSelectionCount: 10, selectionBehavior: .ordered, matching: .images, preferredItemEncoding: .current)
        .onChange(of: picks) { _, now in if !now.isEmpty { maker.use(now); picks = [] } }
        .onChange(of: maker.movie, initial: true) { paused = reduceMotion || !UIAccessibility.isVideoAutoplayEnabled }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { session.suspend() } else if phase == .active { session.resume() }
        }
        .sheet(isPresented: $styling) {
            StylePicker(now: maker.set, wide: maker.wide) { maker.change(to: $0) } one: { template in
                guard let photo = maker.bestPhoto, let picture = UIImage(data: photo.jpeg) else { return }
                session.setPhoto(picture)
                path.append(.one(template))
            }
            .environment(app)
        }
        .sheet(isPresented: $showPaywall) { PaywallView().environment(app) }
        // The gallery says when this page has closed too: nothing may come up over it.
        .fullScreenCover(item: $job) { job in
            GenerationFlowView(template: job.template, photo: job.photo, set: job.set).environment(app).environment(finishCoordinator)
        }
        .popup { $0.alert("Don't show these photos again?", isPresented: $hiding) {
            Button("Don't show again", role: .destructive) { maker.hide() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Surprise me skips every photo from that day. They stay in Photos.") } }
    }

    private func make() {
        guard !busy, let template = maker.set.template, let first = maker.composed.items.first else { return }
        app.refreshDailyUsage()
        guard app.canGenerate else { showPaywall = true; return }
        isStarting = true
        Task {
            if let set = await maker.job() { job = Job(template: template, photo: first.picture, set: set) }
            isStarting = false
        }
    }

    @ViewBuilder private var page: some View {
        if showsVideo, textSize.isAccessibilitySize {
            // Large words need the room, so the video scrolls with them.
            ScrollView {
                VStack(spacing: 16) {
                    HStack { close; Spacer(); more }
                    Text(maker.title).font(.headline).foregroundStyle(.white).frame(maxWidth: .infinity, alignment: .leading)
                    video.clipShape(.rect(cornerRadius: 16)).frame(maxHeight: 380)
                    controls
                }
                .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 20)
            }
            .background(Color.black.ignoresSafeArea()).environment(\.colorScheme, .dark)
        } else if showsVideo {
            VStack(spacing: 12) {
                HStack {
                    close
                    Spacer()
                    Text(maker.title).font(.headline).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                    Spacer()
                    more
                }
                video.clipShape(.rect(cornerRadius: 16)).frame(maxHeight: .infinity)
                controls
            }
            .padding(.horizontal, 20).padding(.vertical, 8)
            .background(Color.black.ignoresSafeArea()).environment(\.colorScheme, .dark)
        } else {
            GeometryReader { proxy in
                ScrollView { message.frame(maxWidth: .infinity, minHeight: proxy.size.height) }.scrollBounceBehavior(.basedOnSize)
            }
            .safeAreaInset(edge: .top) {
                HStack {
                    Spacer()
                    Button { shut() } label: { Image(systemName: "xmark").font(.body.weight(.semibold)).foregroundStyle(Color.ink).dynamicTypeSize(...DynamicTypeSize.xxxLarge).frame(width: 44, height: 44).background(Color.lift, in: .circle).contentShape(.circle) }
                        .buttonStyle(.plain).accessibilityLabel("Close")
                }
                .padding(.horizontal, 20)
            }
            .background(Color.paper.ignoresSafeArea())
        }
    }

    private func shut() { dismiss() }
    private var close: some View { Button { shut() } label: { round("xmark") }.buttonStyle(.plain).accessibilityLabel("Close") }
    private func round(_ symbol: String) -> some View {
        Image(systemName: symbol).dynamicTypeSize(...DynamicTypeSize.xxxLarge).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white).frame(width: 44, height: 44).background(.white.opacity(0.16), in: .circle).contentShape(.circle)
    }

    private var more: some View {
        Menu {
            if maker.fromLibrary, !maker.week { Button("Don't show these photos again", systemImage: "eye.slash") { hiding = true } }
            Button("Choose photos myself", systemImage: "photo.on.rectangle") { choosing = true }
            if !maker.week, !maker.hidden.isEmpty { Button("Show hidden photos again", systemImage: "eye") { maker.showHidden() } }
        } label: { round("ellipsis") }
        // What the camera just took is what this page is about.
        .disabled(busy || !maker.shots.isEmpty).opacity(maker.shots.isEmpty ? 1 : 0).accessibilityHidden(!maker.shots.isEmpty).accessibilityLabel("More")
    }

    /// While the video is being made there is nothing to play, so it is only a note then.
    @ViewBuilder private var video: some View {
        let one = picture.accessibilityElement(children: .ignore)
        if maker.step == .working { one.accessibilityLabel(maker.note).accessibilityAddTraits(.updatesFrequently) }
        else {
            one.accessibilityLabel("Your video, \(maker.title)").accessibilityValue(paused ? "Paused" : "Playing")
                .accessibilityAddTraits(.isButton).accessibilityAction { paused.toggle() }
        }
    }

    private var picture: some View {
        Color.black.aspectRatio(maker.wide ? 16 / 9 : 9 / 16, contentMode: .fit)
            .overlay { if let first = maker.items.first { Image(uiImage: first.picture).resizable().scaledToFill().blur(radius: 18).opacity(0.7) } }
            .overlay { if maker.step == .ready, let movie = maker.movie { LoopingPlayerView(url: movie, isPlaying: !paused && path.isEmpty && job == nil) } }
            .overlay { if maker.step == .working { VStack(spacing: 14) { ProgressView().controlSize(.large); Text(maker.note).font(.subheadline.weight(.medium)) }.tint(.white).foregroundStyle(.white).padding(20).background(.black.opacity(0.55), in: .rect(cornerRadius: 16)) } }
            .overlay { if maker.step == .ready, paused { Image(systemName: "play.fill").font(.title2).dynamicTypeSize(...DynamicTypeSize.xLarge).foregroundStyle(.white).padding(18).background(.black.opacity(0.55), in: .circle) } }
            .clipped().contentShape(.rect)
            .onTapGesture { if maker.step == .ready { paused.toggle() } }
    }

    private var controls: some View {
        VStack(spacing: 10) {
            if let missing = maker.missing { PickNotice(report: missing) }
            Text(maker.facts).font(.subheadline).foregroundStyle(.white.opacity(0.85)).frame(maxWidth: .infinity, alignment: .leading)
            if maker.week, maker.fromLibrary {
                // Auto goes by what is in the photos.
                Picker("Mood", selection: Binding { maker.asked } set: { maker.feel($0) }) {
                    Text("Auto").tag(Surprise.Mood?.none)
                    ForEach(Surprise.Mood.allCases) { Text($0.title).tag(Optional($0)) }
                }
                .pickerStyle(.segmented).disabled(busy)
            }
            Picker("Shape", selection: Binding { maker.wide } set: { maker.turn($0) }) {
                Text("Tall 9:16").tag(false)
                Text("Wide 16:9").tag(true)
            }
            .pickerStyle(.segmented).disabled(busy)
            PrimaryButton(title: "Make video", systemImage: "wand.and.stars", isLoading: isStarting) { make() }.disabled(busy)
            if textSize.isAccessibilitySize { edit; style } else { HStack(spacing: 10) { edit; style } }
            if maker.fromLibrary, !maker.week {
                Button { maker.surprise() } label: { quiet("Surprise me again", "arrow.clockwise") }.buttonStyle(.plain).disabled(busy)
            } else if maker.week, maker.hasOthers {
                Button { maker.others() } label: { quiet("Other photos", "arrow.clockwise") }.buttonStyle(.plain).disabled(busy)
            }
        }
    }

    private var edit: some View { side("Edit", "slider.horizontal.3") { path.append(.edit) } }
    private var style: some View { side("Another style", "play.rectangle.on.rectangle") { styling = true } }
    private func side(_ title: String, _ symbol: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Label(title, systemImage: symbol).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(.white)
                .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 48).background(.white.opacity(0.14), in: .rect(cornerRadius: Radius.control)).contentShape(.rect(cornerRadius: Radius.control))
        }
        .buttonStyle(PressableButtonStyle()).disabled(busy)
    }

    // MARK: Without a video

    private var message: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            switch maker.step {
            case .working:
                ProgressView().controlSize(.large)
                words(maker.note, "")
            case .nothing:
                words(maker.week ? "Not enough photos this week" : "No surprise yet",
                      maker.isLimited ? "TrendFrame can only see the photos you shared, and it needs at least three good ones. Share more in Settings, or choose some here."
                      : maker.week ? "It needs at least three good ones. You can also choose some yourself." : "It needs at least three good photos from one day. You can also choose some yourself.")
            case .denied: words("TrendFrame can't see your photos", "Turn on Photos for TrendFrame in Settings, or choose just the ones you want to use.")
            case .failed: words(maker.failure?.title ?? "That video didn't work", maker.failure?.why ?? "Your photos are fine. Try again, or choose different ones.")
            default:
                Image(systemName: "sparkles").font(.system(size: 44)).foregroundStyle(Color.brass).accessibilityHidden(true)
                words("Let TrendFrame surprise you", "It finds photos from one day or weekend and makes a short video.")
                VStack(alignment: .leading, spacing: 18) {
                    point("lock", "Stays on this iPhone", "Your photos are never uploaded.")
                    point("eye.slash", "You stay in control", "Hide any day's photos for good.")
                    point("photo.on.rectangle", "Share all or just some", "It works with only the photos you allow.")
                }
                .padding(.top, 26)
            }
            Spacer(minLength: 24)
            if !busy { actions }
        }
        .frame(maxWidth: 420).padding(.horizontal, 24).padding(.bottom, 16)
    }

    private var actions: some View {
        VStack(spacing: 6) {
            switch maker.step {
            case .welcome: PrimaryButton(title: "Continue", systemImage: nil) { maker.start() }
            case .failed: PrimaryButton(title: "Try again", systemImage: nil) { maker.retry() }
            default: PrimaryButton(title: "Choose photos myself", systemImage: nil) { choosing = true }
            }
            if maker.step == .denied || (maker.step == .nothing && maker.isLimited), let url = URL(string: UIApplication.openSettingsURLString) {
                Link(destination: url) { quiet("Open Settings", "gearshape") }
            } else if maker.step == .nothing, !maker.week, !maker.hidden.isEmpty {
                Button { maker.showHidden() } label: { quiet("Show hidden photos again", "eye") }.buttonStyle(.plain)
            } else if maker.step != .nothing {
                Button { choosing = true } label: { quiet("Choose photos myself", "photo.on.rectangle") }.buttonStyle(.plain)
            }
            if maker.step == .welcome, !SurpriseMaker.allowed { Text("Next, your iPhone asks for access to Photos.").font(.footnote).foregroundStyle(Color.muted) }
        }
    }

    private func quiet(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).font(.subheadline.weight(.semibold)).foregroundStyle(Color.brass).frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect)
    }

    private func words(_ title: String, _ text: String) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.display(.title)).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
            if !text.isEmpty { Text(text).foregroundStyle(Color.muted) }
        }
        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.top, 22)
    }

    private func point(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(spacing: 16) {
            Image(systemName: symbol).font(.title3).foregroundStyle(Color.brass).frame(width: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) { Text(title).font(.headline).foregroundStyle(Color.ink); Text(text).font(.subheadline).foregroundStyle(Color.muted) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Every style, for the photos already here.
private struct StylePicker: View {
    let now: PhotoSet
    let wide: Bool
    let choose: (PhotoSet) -> Void
    let one: (MotionTemplate) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    heading("With several photos")
                    grid { ForEach(PhotoSet.allCases.filter { $0 != .quote && $0 != .product && (!wide || $0.suitsWide) }) { tile($0) } }
                    if wide { Text("These styles fit a wide video. Choose Tall to see them all.").font(.subheadline).foregroundStyle(Color.muted) } else {
                        heading("With your best photo")
                        grid {
                            tile(.quote)
                            ForEach(TemplateCatalog.all) { template in
                                button(template.name, isNow: false, isLocked: template.requiresPro && !app.isPro) { one(template) } picture: {
                                    ArtworkCache.poster(for: template).resizable().scaledToFill()
                                }
                                .accessibilityHint(template.requiresPro && !app.isPro ? "Pro only" : "")
                            }
                        }
                    }
                }
                .padding(20)
            }
            .background(Color.paper).navigationTitle("Another style").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .presentationDragIndicator(.visible)
    }

    private func heading(_ title: String) -> some View { Text(title).font(.display(.title3)).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader) }
    private func grid(@ViewBuilder _ tiles: () -> some View) -> some View { LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 12)], spacing: 14, content: tiles) }

    private func tile(_ set: PhotoSet) -> some View {
        button(set.title, isNow: set == now) { if set != now { choose(set) } } picture: { if let cover = set.cover { Image(uiImage: cover).resizable().scaledToFill() } }
    }

    private func button(_ title: String, isNow: Bool, isLocked: Bool = false, _ act: @escaping () -> Void, @ViewBuilder picture: () -> some View) -> some View {
        Button { dismiss(); act() } label: {
            VStack(alignment: .leading, spacing: 6) {
                Color.black.aspectRatio(9 / 14, contentMode: .fit).overlay(content: picture).clipShape(.rect(cornerRadius: 12))
                    // On the tile, not on the taller picture, which is cut at the top.
                    .overlay(alignment: .topTrailing) {
                        if isLocked { Image(systemName: "lock.fill").font(.caption).foregroundStyle(.white).padding(6).background(.black.opacity(0.55), in: .circle).padding(6) }
                    }
                    .overlay { if isNow { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.brass, lineWidth: 3) } }
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(Color.ink).lineLimit(1).minimumScaleFactor(0.7)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityLabel(title).accessibilityAddTraits(isNow ? .isSelected : [])
    }
}
