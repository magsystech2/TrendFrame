import PhotosUI
import SwiftUI

/// Any template in the gallery: one that moves a single photo, or a design for several.
enum TemplatePick: Hashable, Identifiable {
    case one(MotionTemplate), set(PhotoSet)

    var id: String { switch self { case .one(let template): template.id; case .set(let set): set.templateID } }
    var title: String { switch self { case .one(let template): template.name; case .set(let set): set.title } }
    /// The line under the name, as a sentence.
    var line: String { switch self { case .one(let template): template.tagline; case .set(let set): set.detail } }
    var most: Int { switch self { case .one: 1; case .set(let set): set.most } }
    var seconds: Int { switch self { case .one(let template): Int(template.modelConfig.durationSeconds.rounded()); case .set(let set): set.seconds } }
    var count: String { switch self { case .one: "1 photo"; case .set(let set): set.count } }
    /// How long a clip should run. Nothing where only a photo fits.
    var longest: Double? { if case .set(let set) = self { set.longest(set.lines.map(\.text)) } else { nil } }
    var requiresPro: Bool { if case .one(let template) = self { template.requiresPro } else { false } }

    /// Every word of a search has to be somewhere in the name, the line under it or its other words.
    func matches(_ search: String) -> Bool {
        let about = switch self {
        case .one(let template): "\(template.name) \(template.tagline) \(template.bestFor) one photo"
        case .set(let set): "\(set.title) \(set.detail) \(set.isAboutWords ? "words text" : "photo set") \(set.otherWords)"
        }
        let text = about.lowercased()
        return search.lowercased().split(whereSeparator: \.isWhitespace).allSatisfy { text.contains($0) }
    }
}

private extension PhotoSet {
    /// What else someone might call it.
    var otherWords: String {
        switch self {
        case .moments: "depth parallax people pets"
        case .holiday: "christmas new year winter"
        case .recap: "\(Calendar.current.component(.year, from: .now)) year memories"
        case .birthday: "party"
        case .peopleFirst: "family friends faces"
        case .oneDay: "today diary trip"
        case .beforeAfter: "makeover change progress transformation"
        case .list: "top five favorites tips countdown"
        case .product: "shop sell ad"
        default: ""
        }
    }
}

/// One template at a time, as large as the screen allows. Swipe any way for the next, and one
/// button to put your own photos in. From LineCut.
struct TemplateViewer: View {
    let all: [TemplatePick]
    /// Opens the page that makes the video, with any photos already chosen or taken.
    let fill: (TemplatePick, [PhotosPickerItem], [Shot]) -> Void
    @State private var now: TemplatePick
    @State private var picks: [PhotosPickerItem] = []
    @State private var isFilming = false
    @State private var shots: [Shot] = []
    @State private var showPaywall = false
    /// How far the finger has moved the picture, and whether that is up and down.
    @State private var pull: CGFloat = 0
    @State private var upright = false
    @State private var dragging = false
    @State private var room = CGSize.zero
    @State private var isShown = true
    /// Set by a tap. Until then samples play unless the iPhone is set not to.
    @State private var tapped: Bool?
    /// False as soon as a drag ends in any way, also when the system takes it over.
    @GestureState private var isTouching = false
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(first: TemplatePick, all: [TemplatePick], fill: @escaping (TemplatePick, [PhotosPickerItem], [Shot]) -> Void) {
        self.all = all.contains(first) ? all : [first]
        self.fill = fill
        _now = State(initialValue: first)
    }

    private var place: Int { (all.firstIndex(of: now) ?? 0) + 1 }
    private var isLocked: Bool { now.requiresPro && !app.isPro }
    private var plays: Bool { tapped ?? (!reduceMotion && UIAccessibility.isVideoAutoplayEnabled) }
    private var slide: Animation? { reduceMotion ? nil : .snappy(duration: 0.3) }

    private func follow(_ move: CGSize) {
        if !dragging { (dragging, upright) = (true, abs(move.height) > abs(move.width)) }
        let along = upright ? move.height : move.width
        // Past the first or last there is only a little give.
        pull = (place == 1 && along > 0) || (place == all.count && along < 0) ? along / 4 : along
    }

    private func settle(_ move: CGSize, thrown: CGSize) {
        let along = upright ? move.height : move.width, thrown = upright ? thrown.height : thrown.width
        let length = upright ? room.height : room.width, at = place - 1 + (thrown < 0 ? 1 : -1)
        if abs(thrown) > length * 0.35, along * thrown > 0, all.indices.contains(at) {
            // The next one takes over where it is, then slides the rest of the way.
            now = all[at]
            pull += thrown < 0 ? length : -length
        }
        dragging = false
        withAnimation(slide) { pull = 0 }
    }

    var body: some View {
        GeometryReader { safe in
            let edges = safe.safeAreaInsets
            let size = CGSize(width: safe.size.width + edges.leading + edges.trailing, height: safe.size.height + edges.top + edges.bottom)
            let tall = min(size.height, size.width * 16 / 9)
            ZStack(alignment: .top) {
                // The one shown, and its neighbors waiting on the side the finger moves along.
                ForEach(all.enumerated().filter { abs($0.offset - (place - 1)) < 2 }, id: \.element) { index, pick in
                    let steps = CGFloat(index - (place - 1))
                    ZStack(alignment: .top) {
                        Color.black
                        picture(pick).frame(width: tall * 9 / 16, height: tall).clipped()
                    }
                    .frame(width: size.width, height: size.height).clipped()
                    .offset(x: upright ? 0 : steps * size.width + pull, y: upright ? steps * size.height + pull : 0)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .clipped().contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 12)
                .updating($isTouching) { _, touching, _ in touching = true }
                .onChanged { follow($0.translation) }
                .onEnded { settle($0.translation, thrown: $0.predictedEndTranslation) })
            .onTapGesture { tapped = !plays }
            .onChange(of: isTouching) { _, touching in
                guard !touching, dragging else { return }
                dragging = false
                withAnimation(slide) { pull = 0 }
            }
            .ignoresSafeArea()
            .onChange(of: size, initial: true) { room = size }
        }
        .accessibilityHidden(true)
        .background(Color.black.ignoresSafeArea())
        // Keeps the Back button readable over a bright picture.
        .overlay(alignment: .top) { LinearGradient(colors: [.black.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom).frame(height: 110).ignoresSafeArea(edges: .top).allowsHitTesting(false) }
        .overlay(alignment: .bottom) { controls }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .sensoryFeedback(.selection, trigger: now) { _, _ in app.hapticsEnabled }
        .onAppear { isShown = true }
        .onDisappear { isShown = false }
        .sheet(isPresented: $showPaywall) { PaywallView().environment(app) }
        .onChange(of: picks) { _, chosen in
            guard !chosen.isEmpty else { return }
            fill(now, chosen, [])
            picks = []
        }
        .fullScreenCover(isPresented: $isFilming, onDismiss: { if !shots.isEmpty { fill(now, [], shots); shots = [] } }) {
            CameraView(most: now.most, seconds: now.longest) { shots = $0 }.environment(app)
        }
    }

    @ViewBuilder private func picture(_ pick: TemplatePick) -> some View {
        let isOn = pick == now && isShown
        switch pick {
        case .one(let template): TemplateSample(template: template, isPlaying: isOn && plays, isChosen: tapped != nil)
        case .set(let set):
            ZStack {
                if let cover = set.cover { Image(uiImage: cover).resizable().scaledToFill() }
                if isOn, plays || tapped != nil, let sample = set.sampleURL { LoopingPlayerView(url: sample, isPlaying: plays) }
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(now.title).font(.display(.title))
                    // Which one it is stays down here: in the top corner it covered the titles in some pictures.
                    Text("\(now.count), \(now.seconds) seconds\(all.count > 1 ? " · \(place)\u{00A0}of\u{00A0}\(all.count)" : "")").font(.subheadline).monospacedDigit().opacity(0.9)
                }
                .foregroundStyle(.white).shadow(color: .black.opacity(0.5), radius: 4)
                // The name is the value: that is what's read out after a swipe to another template.
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Template")
                .accessibilityValue("\(now.title), \(now.count), \(now.seconds) seconds\(all.count > 1 ? ", \(place) of \(all.count)" : "")")
                .accessibilityHint("Swipe up or down for another template")
                .accessibilityAction(named: plays ? "Pause sample" : "Play sample") { tapped = !plays }
                .accessibilityAdjustableAction { way in
                    let at = place - 1 + (way == .increment ? 1 : -1)
                    if all.indices.contains(at) { now = all[at] }
                }
                Spacer(minLength: 0)
                FavoriteButton(id: now.id, color: .white).background(.black.opacity(0.4), in: .circle)
            }
            if isLocked {
                PrimaryButton(title: "Unlock with Pro", systemImage: "lock.open.fill") { showPaywall = true }
            } else {
                HStack(spacing: 10) {
                    if case .one = now {
                        PhotosPicker(selection: $picks, maxSelectionCount: 1, matching: .images, preferredItemEncoding: .current, photoLibrary: .shared()) { add("Add your photo") }.buttonStyle(PressableButtonStyle())
                    } else {
                        PhotosPicker(selection: $picks, maxSelectionCount: now.most == 1 ? 1 : now.most + 3, selectionBehavior: .ordered, matching: .any(of: [.images, .videos]),
                                     preferredItemEncoding: .current) { add(now.most == 1 ? "Add your photo" : "Add your photos") }.buttonStyle(PressableButtonStyle())
                    }
                    if CameraBase.isAvailable {
                        Button { isFilming = true } label: {
                            Image(systemName: "camera.fill").font(.headline).foregroundStyle(.white).frame(width: 54, height: 54)
                                .background(.white.opacity(0.22), in: .rect(cornerRadius: Radius.control)).contentShape(.rect(cornerRadius: Radius.control))
                        }
                        .buttonStyle(PressableButtonStyle()).accessibilityLabel("Camera")
                    }
                }
            }
            Button { fill(now, [], []) } label: {
                Text(now.most == 1 ? "Open without a photo" : "Open without photos").font(.subheadline.weight(.semibold)).foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 20).padding(.bottom, 4)
        // Dark enough behind the name too, whatever the picture is.
        .background {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .top, endPoint: .bottom).frame(height: 50)
                LinearGradient(colors: [.black.opacity(0.45), .black.opacity(0.8)], startPoint: .top, endPoint: .init(x: 0.5, y: 0.4))
            }
            .padding(.top, -50).ignoresSafeArea().allowsHitTesting(false)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private func add(_ title: String) -> some View {
        Label(title, systemImage: "photo.badge.plus").font(.headline).foregroundStyle(Color.onBrand)
            .frame(maxWidth: .infinity, minHeight: 54).background(Color.brandFill, in: .rect(cornerRadius: Radius.control)).contentShape(.rect(cornerRadius: Radius.control))
    }
}
