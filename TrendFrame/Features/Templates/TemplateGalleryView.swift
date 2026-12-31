import PhotosUI
import SwiftUI
import UIKit

/// Home screen: a template to try, new on each visit, then the two quick starts, and every template under LineCut's tabs.
struct TemplateGalleryView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        /// LineCut's designs for several photos, and the ones built around words.
        case photoSets = "Photo sets"
        case words = "Words"
        case onePhoto = "One photo"
        case favorites = "Favorites"

        var id: String { rawValue }
        /// Whether the templates that move a single photo belong here.
        var holdsSingles: Bool { self == .all || self == .onePhoto }

        var sets: [PhotoSet] {
            switch self {
            case .photoSets: PhotoSet.allCases.filter { !$0.isAboutWords && $0.most > 1 }
            case .words: PhotoSet.allCases.filter(\.isAboutWords)
            case .onePhoto: PhotoSet.allCases.filter { $0.most == 1 }
            default: []
            }
        }
    }

    @Environment(AppModel.self) private var app
    @Environment(FinishCoordinator.self) private var finishCoordinator
    @State private var filter: Filter = .all
    @State private var showPaywall = false
    @State private var search = ""
    @FocusState private var searching: Bool
    @State private var path: [Route] = []
    @Environment(\.colorScheme) private var scheme
    @State private var weekly = SurpriseMaker(week: true)
    @State private var wasAway = false
    @State private var surprise = SurpriseMaker()
    @State private var opened: Opened?
    /// What the camera on this page took, and the video made from it.
    @State private var isFilming = false
    @State private var shots: [Shot] = []
    @State private var own: SurpriseMaker?
    @State private var wasSurprise = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var textSize
    private let favorites = Favorites()
    /// Search is hidden for now. Set this to true to bring the field back.
    private static let showsSearch = false

    /// The template at the top. It changes each time the app is opened, never to the same one twice in a row.
    @State private var heroID: String?
    @State private var heroDraw = Double.random(in: 0..<1)
    @State private var lastHero = UserDefaults.standard.string(forKey: Self.lastHeroKey)
    /// How much of the page shows between the clock and the tabs, and how tall the two cards under the big one are without photos.
    @State private var visible: CGFloat = 0
    @State private var cards: CGFloat = 0
    /// The week's photos on their card, with the gap above them.
    private static let photosRow: CGFloat = 88
    private static let lastHeroKey = "tf.lastHero"

    private enum Route: Hashable {
        /// A template, full screen, with the ones around it.
        case look(TemplatePick, [TemplatePick])
        case fill(TemplatePick, [PhotosPickerItem], [Shot])
        case wideRecap
    }
    private enum Opened: Int, Identifiable { case week, surprise, own; var id: Int { rawValue } }
    private var isLooking: Bool { if case .look = path.last { true } else { false } }

    /// The newest designs, shown larger.
    private static let newest: [PhotoSet] = [.moments, .peopleFirst, .oneDay, .threeWords]
    /// The two that move in 3D lead them. 3D Photo keeps its place among the templates for one photo too.
    private var newestPicks: [TemplatePick] { [.set(.moments)] + templates.filter { $0.id == "depth" }.map(TemplatePick.one) + Self.newest.dropFirst().map(TemplatePick.set) }

    /// What the page lists, in order.
    private var listed: [TemplatePick] {
        if isSearching { return every.filter { $0.matches(search) } }
        if filter == .favorites { return favorites.ids.reversed().compactMap { id in every.first { $0.id == id } } }
        return filter.sets.map(TemplatePick.set) + (filter.holdsSingles ? templates.map(TemplatePick.one) : [])
    }
    private var every: [TemplatePick] { templates.map(TemplatePick.one) + PhotoSet.allCases.map(TemplatePick.set) }
    private var isSearching: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty }
    private var isHome: Bool { filter == .all && !isSearching }
    /// The user's photo and the Restore and Colorize fixes on it. It lives here so it carries over
    /// from one template to the next.
    @State private var photoSession = PhotoSession()
    @Environment(\.scenePhase) private var scenePhase
    /// The look picked on a template screen. Like the photo, it carries over from one template
    /// to the next, and it is remembered for the next launch.
    @State private var look = LookID(UserDefaults.standard.string(forKey: "tf.lastLook") ?? LookID.original.rawValue)
    @Namespace private var filterPill

    /// The shelf's cards widen with the text, so their names stay whole.
    @ScaledMetric(relativeTo: .headline) private var shelfWidth = 132.0
    /// Two columns cut the names short at the largest text sizes. There each template has the whole width, with a smaller picture.
    /// Some cards have a line more of words. The pictures of a row start on one line anyway.
    private var columns: [GridItem] { Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top), count: textSize.isAccessibilitySize ? 1 : 2) }
    private var pictureWidth: CGFloat? { textSize.isAccessibilitySize ? 220 : nil }

    /// The catalog can be replaced by a newer download while the app is open. Reading its
    /// `revision` here makes the gallery redraw when that happens.
    private let catalog = CatalogStore.shared

    private var templates: [MotionTemplate] {
        _ = catalog.revision
        return TemplateCatalog.all
    }

    /// Once drawn it stays for the visit, even if a new catalog arrives. Only templates the user can make are drawn,
    /// and none built around huge words, which would run into the card's own title.
    private var hero: TemplatePick? {
        let every = self.every
        if let kept = every.first(where: { $0.id == heroID }), fits(kept) { return kept }
        let open = every.filter { pick in
            if case .set(let set) = pick, set.isAboutWords || set == .peopleFirst { return false }
            return fits(pick) && (app.isPro || !pick.requiresPro)
        }
        let fresh = open.filter { $0.id != lastHero }
        let pool = fresh.isEmpty ? open : fresh
        return pool.isEmpty ? nil : pool[min(Int(heroDraw * Double(pool.count)), pool.count - 1)]
    }

    /// The samples of photo sets show words of their own. On a shorter card, or behind very large text, they would run into the card's title.
    private func fits(_ pick: TemplatePick) -> Bool {
        guard case .set(let set) = pick else { return true }
        if textSize.isAccessibilitySize { return false }
        return start.hero >= (set == .filmCuts || set == .recap ? 320 : set == .beforeAfter ? 236 : 0)
    }

    private func turnHero() {
        lastHero = heroID
        heroDraw = .random(in: 0..<1)
        heroID = nil
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    topRow
                    // These stay put when a tab is chosen, so the tabs don't jump away from the finger.
                    if !isSearching {
                        if let hero { heroCard(hero) }
                        let hasPhotos = start.photos && !weekly.recent.isEmpty
                        VStack(spacing: 16) {
                            surpriseCard
                            weekCard
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height - (hasPhotos ? Self.photosRow : 0) } action: { cards = $0 }
                    }
                    weeklyHeader.padding(.top, 8)
                    if templates.isEmpty {
                        // Only if the catalog failed to load: say so instead of a blank screen.
                        ContentUnavailableView("No templates right now", systemImage: "sparkles.rectangle.stack",
                                               description: Text("Close TrendFrame and open it again."))
                            .padding(.top, 40)
                    }
                    if Self.showsSearch { searchField }
                    tabBar
                    if isHome { newestShelf; wideCard; setsShelf; singlesHeading }
                    LazyVGrid(columns: columns, spacing: 24) {
                        ForEach(listed) { link($0, among: listed, pictureWidth: pictureWidth) }
                    }
                    .animation(.spring(response: 0.45, dampingFraction: 0.85), value: filter)
                    if listed.isEmpty, !templates.isEmpty {
                        if search.isEmpty { ContentUnavailableView("No favorites yet", systemImage: "heart", description: Text("Tap the heart on a template to keep it here.")) }
                        else { ContentUnavailableView.search(text: search) }
                    }
                }
                .padding(.horizontal, 20)
                // Room under the last row, so it never feels cut off by the tab bar.
                .padding(.bottom, 56)
            }
            .scrollDismissesKeyboard(.immediately)
            // Only with the tabs in place. On the way back from a template they come in last, and the big card would grow and then jump.
            .onGeometryChange(for: [CGFloat].self) { [$0.size.height, $0.safeAreaInsets.bottom] } action: { page in
                if page[1] > 40, !searching { visible = page[0] }
            }
            .background(Color.paper)
            // The name sits on the page, as in LineCut. The title still names the back button.
            .navigationTitle("TrendFrame")
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .look(let pick, let all): TemplateViewer(first: pick, all: all) { path.append(.fill($0, $1, $2)) }
                case .fill(.one(let template), let picks, let shots): TemplateDetailView(template: template, session: photoSession, look: $look, picked: picks.first, shot: shots.first)
                case .fill(.set(let set), let picks, let shots): PhotoSetView(set: set, picks: picks, shots: shots)
                case .wideRecap: PhotoSetView(set: .recap, wide: true)
                }
            }
            .fullScreenCover(isPresented: $isFilming, onDismiss: {
                guard !shots.isEmpty else { return }
                own = SurpriseMaker(shots: shots)
                (shots, opened) = ([], .own)
            }) { CameraView(most: 10, seconds: 3) { shots = $0 }.environment(app) }
            .fullScreenCover(item: $opened, onDismiss: { ReviewPrompt.shared.finishedPageClosed(); weekly.close(); own?.close(); own = nil; if wasSurprise { wasSurprise = false; surprise.close() }; Task { await weekly.peek() } }) { which in
                SurpriseView(maker: which == .week ? weekly : which == .own ? own ?? surprise : surprise, around: scheme).environment(app).environment(finishCoordinator).environment(\.isInCover, true)
            }
            .onChange(of: hero?.id, initial: true) { _, id in
                heroID = id
                UserDefaults.standard.set(id, forKey: Self.lastHeroKey)
            }
            // Other photos of the week on each visit, but not on each change of tab.
            .task { if weekly.recent.isEmpty { await weekly.turnCard(asked: false) } else { await weekly.peek() } }
            .sheet(isPresented: $showPaywall) {
                PaywallView().environment(app)
            }
        }
        // Nothing over a template but its own controls. In the light look the clock would be black on black.
        .statusBarHidden(isLooking)
        // The fixes draw on the GPU, which iOS refuses in the background: they stop quietly there
        // and run again on return. Only `.background` suspends, never `.inactive` (Notification
        // Center and the app switcher cause that, and nothing is lost by carrying on).
        .onChange(of: look) { _, look in
            UserDefaults.standard.set(look.rawValue, forKey: "tf.lastLook")
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: wasAway = true; photoSession.suspend(); weekly.suspend(); surprise.suspend(); own?.suspend()
            case .active: photoSession.resume(); weekly.resume(); surprise.resume(); own?.resume()
                let isNewVisit = wasAway && opened == nil
                wasAway = false
                if isNewVisit, path.isEmpty { turnHero() }
                Task { if isNewVisit { await weekly.turnCard(asked: false) } else { await weekly.peek() } }
            default: break
            }
        }
    }

    /// A light tap when a card is opened. Follows the Haptics switch in Settings.
    private func tapHaptic() {
        guard app.hapticsEnabled else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    // MARK: Sections

    /// The app's name, and the way to Pro.
    /// The big card gives way on smaller iPhones, so that "Make it" shows above the tabs. The smallest ones
    /// leave out the week's photos for that. With very large text nothing fits, and the page just scrolls.
    private var start: (hero: CGFloat, photos: Bool) {
        let room = visible - cards - 112 // the name's row, the gaps and a little air above the tabs
        if room - Self.photosRow >= 236 { return (min(room - Self.photosRow, 340), true) }
        return room >= 210 ? (min(room, 340), false) : (340, true)
    }

    private var topRow: some View {
        HStack(spacing: 12) {
            Wordmark()
            Spacer(minLength: 0)
            if CameraBase.isAvailable {
                Button { tapHaptic(); isFilming = true } label: {
                    Image(systemName: "camera.fill").font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.ink)
                        .frame(width: 44, height: 44).background(Color.lift, in: .rect(cornerRadius: Radius.control)).contentShape(.rect(cornerRadius: Radius.control))
                }
                .buttonStyle(PressableButtonStyle()).accessibilityLabel("Camera")
            }
            if !app.isPro {
                Button { showPaywall = true } label: {
                    Text("Go Pro")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                        .foregroundStyle(Color.onBrand)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                        .background(Color.brandFill, in: .rect(cornerRadius: Radius.control))
                        .contentShape(.rect(cornerRadius: Radius.control))
                }
                .buttonStyle(PressableButtonStyle())
            }
        }
        .padding(.top, 8)
    }

    /// The heading, and a countdown only when the catalog announces a drop, with the plan / free-quota pill.
    /// Falls back to a stacked layout when the row is too wide (small phones, large text).
    private var weeklyHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                weeklyLabels
                Spacer(minLength: 0)
                planPill
            }
            VStack(alignment: .leading, spacing: 10) {
                weeklyLabels
                planPill
            }
        }
    }

    private var weeklyLabels: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Pick a template")
                .font(.display(.title2))
                .accessibilityAddTraits(.isHeader)
            // Quiet text under the heading, not another pill competing with it.
            if TemplateCatalog.nextRefresh() != nil {
                HStack(spacing: 4) {
                    Text("New templates in")
                    RefreshCountdown()
                        .fontWeight(.semibold)
                }
                .font(.footnote)
                .foregroundStyle(Color.muted)
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder
    private var planPill: some View {
        if app.isPro {
            // Already Pro: a quiet badge, not a second call to action.
            HStack(spacing: 5) {
                Image(systemName: "crown.fill").foregroundStyle(Color.brass)
                Text("Pro").foregroundStyle(.primary)
            }
            .font(.footnote.weight(.bold))
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .background(Color.lift, in: .rect(cornerRadius: 10))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("TrendFrame Pro. Unlimited videos.")
        } else {
            Button {
                showPaywall = true
            } label: {
                HStack(spacing: 8) {
                    HStack(spacing: 3) {
                        ForEach(0..<AppModel.freeDailyLimit, id: \.self) { index in
                            Circle()
                                .fill(index < app.remainingFreeGenerations ? Color.brass : Color(.tertiaryLabel))
                                .frame(width: 7, height: 7)
                        }
                    }
                    // Same short form at zero, so the header stays one row on 6.1" phones.
                    Text("\(app.remainingFreeGenerations) free left")
                        .font(.footnote.weight(.semibold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 34)
                .background(Color.lift, in: .rect(cornerRadius: 10))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel("\(app.remainingFreeGenerations) of \(AppModel.freeDailyLimit) free videos left today")
            .accessibilityHint("Shows TrendFrame Pro plans")
        }
    }

    private func heroCard(_ pick: TemplatePick) -> some View {
        // The samples of photo sets are brighter, with white prints right behind the title.
        let isSet = if case .set = pick { true } else { false }
        let large = textSize.isAccessibilitySize
        return NavigationLink(value: Route.look(pick, every)) {
            VStack(alignment: .leading, spacing: 16) {
                // The title and its line sit together, so they read as one caption.
                VStack(alignment: .leading, spacing: 4) {
                    Text(pick.title)
                        .font(.display(.largeTitle))
                        .minimumScaleFactor(0.8)
                    Text(pick.line)
                        .font(.subheadline)
                        .opacity(0.9)
                }
                // The card grows with its words; it never cuts them short.
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
                // The page's one main button, the full width of the card.
                Label("Use this template", systemImage: "play.fill")
                    .font(.headline)
                    // Beside a play sign, larger letters than this no longer fit on a line.
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Color.brandFill, in: .rect(cornerRadius: Radius.control))
                    .foregroundStyle(Color.onBrand)
            }
            .foregroundStyle(.white)
            .padding(20)
            // 340pt tall where there is room, and taller when large text needs it; the
            // animated artwork fills whatever size that ends up being.
            .frame(maxWidth: .infinity, minHeight: start.hero, alignment: .bottomLeading)
            .background {
                ZStack {
                    heroPicture(pick)
                    LinearGradient(
                        // The shade stays behind the words when the card is shorter. Very large words reach higher up, so the shade does too.
                        stops: [.init(color: .clear, location: large ? 0 : max(0, 1 - 272 / start.hero)),
                                .init(color: .black.opacity(isSet || large ? 0.6 : 0.35), location: large ? 0.3 : 1 - 153 / start.hero),
                                // Fully black under the button, or a sample's own caption shows there, cut in half.
                                .init(color: .black.opacity(isSet ? 1 : 0.88), location: isSet ? 1 - 41 / start.hero : 1)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
            .overlay(alignment: .topTrailing) {
                if pick.requiresPro, !app.isPro { ProLockChip().padding(16) }
            }
            .clipShape(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle(scale: 0.98))
        // Named before the gesture: named after it, VoiceOver finds the card twice, once with every word on it.
        .accessibilityLabel("\(pick.requiresPro && !app.isPro ? "Locked, Pro only. " : "")Template to try: \(pick.title). \(pick.line)")
        .simultaneousGesture(TapGesture().onEnded { tapHaptic() })
        // A new template is a new card: its motion starts from the beginning.
        .id(pick.id)
    }

    @ViewBuilder private func heroPicture(_ pick: TemplatePick) -> some View {
        switch pick {
        case .one(let template): TemplateSample(template: template)
        case .set(let set):
            // The card's words cover the lower half, so the middle of the sample goes above them. Some samples have a title there.
            // Samples with several lines of words sit a little lower, to keep the first line. "Before" and "After" stand near the top.
            let lift = set == .beforeAfter ? 0.22 : set == .quote ? 0.6 : set == .storyText ? 0.66 : 0.68
            GeometryReader { card in
                let tall = max(card.size.height, card.size.width * 16 / 9)
                Color.black
                    .overlay { if let cover = set.cover { Image(uiImage: cover).resizable().scaledToFill() } }
                    .overlay { if !reduceMotion, UIAccessibility.isVideoAutoplayEnabled, path.isEmpty, opened == nil, let sample = set.sampleURL { LoopingPlayerView(url: sample).allowsHitTesting(false) } }
                    .frame(width: card.size.width, height: tall)
                    .offset(y: (card.size.height - tall) * lift)
            }
            .clipped()
        }
    }

    /// Over the templates that move a single photo, so they don't run on from the photo sets.
    private var singlesHeading: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("One photo").font(.display(.title2)).accessibilityAddTraits(.isHeader)
            Text("Make a single photo move").font(.footnote).foregroundStyle(Color.muted)
        }
        .padding(.top, 8)
    }

    /// The designs for several photos, side by side.
    private var setsShelf: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Photo sets and words").font(.display(.title2)).accessibilityAddTraits(.isHeader)
                Text("Several photos and clips in one video").font(.footnote).foregroundStyle(Color.muted)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(shelved) { link(.set($0), among: shelved.map(TemplatePick.set), isShelf: true).frame(width: min(shelfWidth, 280)) }
                }
            }
            .scrollClipDisabled()
        }
        .padding(.top, 8)
    }

    private var shelved: [PhotoSet] { PhotoSet.allCases.filter { !Self.newest.contains($0) } }

    private func link(_ pick: TemplatePick, among picks: [TemplatePick], pictureWidth: CGFloat? = nil, isShelf: Bool = false) -> some View {
        NavigationLink(value: Route.look(pick, picks)) {
            switch pick {
            case .one(let template): TemplateCardView(template: template, pictureWidth: pictureWidth, isBesideSets: isShelf)
            case .set(let set): PhotoSetCard(set: set, pictureWidth: pictureWidth, isOnShelf: isShelf)
            }
        }
        .buttonStyle(PressableButtonStyle())
        .simultaneousGesture(TapGesture().onEnded { tapHaptic() })
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.muted).accessibilityHidden(true)
            TextField("Search templates", text: $search, prompt: Text("Birthday, recap, beat").foregroundStyle(Color.muted))
                .accessibilityLabel("Search templates").focused($searching).submitLabel(.search).autocorrectionDisabled()
            if !search.isEmpty {
                Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.muted).frame(width: 44, height: 44).contentShape(.rect) }
                    .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 14).padding(.trailing, search.isEmpty ? 14 : 0).frame(minHeight: 48)
        .background(Color.lift, in: .rect(cornerRadius: Radius.control))
    }

    /// The quickest start: this week's photos, already chosen.
    /// A card's round icon beside its words, or above them when very large text needs the whole width.
    private func besideOrAbove(@ViewBuilder _ content: () -> some View) -> some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 14))
        return layout { content() }
    }

    private var weekCard: some View {
        Button { tapHaptic(); opened = .week } label: {
            VStack(alignment: .leading, spacing: 14) {
                besideOrAbove {
                    Image(systemName: "sun.horizon").font(.title3).dynamicTypeSize(...DynamicTypeSize.xxxLarge).foregroundStyle(Color.brass).frame(width: 48, height: 48)
                        .overlay { Circle().strokeBorder(Color.brass, lineWidth: 1) }.accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("From this week").font(.display(.title3)).foregroundStyle(Color.ink)
                        Text("A video from your latest photos").font(.subheadline).foregroundStyle(Color.muted)
                    }
                    .padding(.trailing, start.photos && weekly.hasMore && !textSize.isAccessibilitySize ? 28 : 0) // room for the button in the corner
                }
                if start.photos, !weekly.recent.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(weekly.recent, id: \.self) { image in
                            Color.black.frame(maxWidth: .infinity).frame(height: 74).overlay { Image(uiImage: image).resizable().scaledToFill() }.clipShape(.rect(cornerRadius: 9))
                        }
                    }
                    .accessibilityHidden(true)
                }
                HStack(spacing: 8) { Text("Make it"); Image(systemName: "arrow.right") }.font(.headline).foregroundStyle(Color.onBrand)
                    .frame(maxWidth: .infinity, minHeight: 46).background(Color.brandFill, in: .rect(cornerRadius: Radius.control))
            }
            .cardSurface()
        }
        .buttonStyle(PressableButtonStyle(scale: 0.98))
        .overlay(alignment: .topTrailing) {
            if start.photos, weekly.hasMore {
                Button { tapHaptic(); Task { await weekly.turnCard(asked: true) } } label: {
                    Image(systemName: "arrow.clockwise").font(.body.weight(.semibold)).dynamicTypeSize(...DynamicTypeSize.xxxLarge).foregroundStyle(Color.brass)
                        .frame(width: 44, height: 44).contentShape(.rect)
                }
                .buttonStyle(.plain).padding(8).accessibilityLabel("Show other photos from this week")
            }
        }
    }

    private var surpriseCard: some View {
        Button { tapHaptic(); wasSurprise = true; opened = .surprise } label: {
            besideOrAbove {
                Image(systemName: "sparkles").font(.title3).dynamicTypeSize(...DynamicTypeSize.xxxLarge).foregroundStyle(Color.brass).frame(width: 48, height: 48)
                    .overlay { Circle().strokeBorder(Color.brass, lineWidth: 1) }.accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Surprise me").font(.display(.title3)).foregroundStyle(Color.ink)
                    Text("A video from a day it picks").font(.subheadline).foregroundStyle(Color.muted)
                }
                if !textSize.isAccessibilitySize {
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.muted).accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading)
            .cardSurface()
        }
        .buttonStyle(PressableButtonStyle(scale: 0.98))
    }

    private var newestShelf: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Newest designs").font(.display(.title2)).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(newestPicks) { link($0, among: newestPicks, isShelf: true).frame(width: min(shelfWidth * 1.6, 320)) }
                }
            }
            .scrollClipDisabled()
        }
        .padding(.top, 8)
    }

    /// Recap, played wide: some designs also come in 16:9.
    private var wideCard: some View {
        NavigationLink(value: Route.wideRecap) {
            Color.black.aspectRatio(16 / 9, contentMode: .fit)
                .overlay { if let cover = UIImage(named: "set-recap-wide.jpg") { Image(uiImage: cover).resizable().scaledToFill() } }
                .overlay { if !reduceMotion, UIAccessibility.isVideoAutoplayEnabled, path.isEmpty, opened == nil, let sample = PhotoSet.recap.wideSampleURL { LoopingPlayerView(url: sample).allowsHitTesting(false) } }
                .overlay { LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom) }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Recap").font(.display(.title2))
                        Text("Also wide, 16:9").font(.subheadline).opacity(0.9)
                    }
                    .foregroundStyle(.white).padding(16)
                }
                .clipShape(.rect(cornerRadius: Radius.hero)).contentShape(.rect(cornerRadius: Radius.hero))
        }
        .buttonStyle(PressableButtonStyle(scale: 0.98))
        .accessibilityLabel("Recap, also wide, 16 by 9")
    }

    /// LineCut's tabs: what the templates are made from, and the ones kept.
    private var tabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(Filter.allCases) { item in
                    Button {
                        search = ""
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { filter = item }
                    } label: {
                        Text(item.rawValue)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16)
                            .frame(minHeight: 44)
                            .foregroundStyle(filter == item ? Color.onBrand : .primary)
                            .background {
                                if filter == item {
                                    // Solid brass: the chosen tab is obvious at a glance.
                                    Capsule().fill(Color.brandFill).matchedGeometryEffect(id: "pill", in: filterPill)
                                } else {
                                    Capsule().fill(Color.surface).overlay { Capsule().strokeBorder(Color.hairline, lineWidth: 1) }
                                }
                            }
                            .contentShape(.capsule)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(filter == item ? .isSelected : [])
                }
            }
        }
        .scrollClipDisabled()
        .sensoryFeedback(.selection, trigger: filter) { _, _ in app.hapticsEnabled }
    }
}

#Preview {
    TemplateGalleryView()
        .environment(AppModel())
        .environment(FinishCoordinator())
}
