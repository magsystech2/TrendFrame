import PhotosUI
import SwiftUI
import UIKit

/// Home screen: this week's trends, a featured hero, filters and the template grid.
struct TemplateGalleryView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case trending = "Trending"
        case new = "New"
        case earlyAccess = "Early Access"
        /// LineCut's designs for several photos, and the ones built around words.
        case photoSets = "Photo sets"
        case words = "Words"
        case onePhoto = "One photo"
        case favorites = "Favorites"

        var id: String { rawValue }

        func matches(_ template: MotionTemplate) -> Bool {
            switch self {
            case .all: true
            case .trending: template.isTrending
            case .new: template.isNew
            case .earlyAccess: template.isEarlyAccess
            case .onePhoto: true
            case .photoSets, .words, .favorites: false
            }
        }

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
    @State private var weekly = SurpriseMaker(week: true)
    @State private var wasAway = false
    @State private var surprise = SurpriseMaker()
    @State private var opened: Opened?
    @State private var wasSurprise = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let favorites = Favorites()

    private enum Route: Hashable {
        /// A template, full screen, with the ones around it.
        case look(TemplatePick, [TemplatePick])
        case fill(TemplatePick, [PhotosPickerItem])
        case wideRecap
    }
    private enum Opened: Int, Identifiable { case week, surprise; var id: Int { rawValue } }

    /// The newest designs, shown larger.
    private static let newest: [PhotoSet] = [.peopleFirst, .oneDay, .threeWords]

    /// What the page lists, in order.
    private var listed: [TemplatePick] {
        let every = templates.map(TemplatePick.one) + PhotoSet.allCases.map(TemplatePick.set)
        if !search.trimmingCharacters(in: .whitespaces).isEmpty { return every.filter { $0.matches(search) } }
        if filter == .favorites { return favorites.ids.reversed().compactMap { id in every.first { $0.id == id } } }
        return filter.sets.map(TemplatePick.set) + filtered.map(TemplatePick.one)
    }
    private var isHome: Bool { filter == .all && search.trimmingCharacters(in: .whitespaces).isEmpty }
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
    private let columns = [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)]

    /// The catalog can be replaced by a newer download while the app is open. Reading its
    /// `revision` here makes the gallery redraw when that happens.
    private let catalog = CatalogStore.shared

    private var templates: [MotionTemplate] {
        _ = catalog.revision
        return TemplateCatalog.all
    }

    /// The hero: this week's top trend. Nil only if the catalog is empty.
    private var featured: MotionTemplate? { templates.first(where: \.isTrending) ?? templates.first }

    private var filtered: [MotionTemplate] {
        templates.filter { filter.matches($0) && ($0 != featured || filter != .all) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    topRow
                    weeklyHeader
                    if templates.isEmpty {
                        // Only if the catalog failed to load: say so instead of a blank screen.
                        ContentUnavailableView("No templates right now", systemImage: "sparkles.rectangle.stack",
                                               description: Text("Close TrendFrame and open it again."))
                            .padding(.top, 40)
                    }
                    searchField
                    if isHome { weekCard }
                    if isHome, let featured { featuredCard(featured) }
                    if isHome { surpriseCard; newestShelf; wideCard; setsShelf }
                    // Extra air between the hero and the chips, so the card gets the attention.
                    filterBar.padding(.top, 8)
                    LazyVGrid(columns: columns, spacing: 24) {
                        ForEach(listed) { pick in
                            NavigationLink(value: Route.look(pick, listed)) {
                                switch pick {
                                case .one(let template): TemplateCardView(template: template)
                                case .set(let set): PhotoSetCard(set: set)
                                }
                            }
                            .buttonStyle(PressableButtonStyle())
                            .simultaneousGesture(TapGesture().onEnded { tapHaptic() })
                        }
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
            .background(Color.paper)
            // The name sits on the page, as in LineCut. The title still names the back button.
            .navigationTitle("TrendFrame")
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .look(let pick, let all): TemplateViewer(first: pick, all: all) { path.append(.fill($0, $1)) }
                case .fill(.one(let template), let picks): TemplateDetailView(template: template, session: photoSession, look: $look, picked: picks.first)
                case .fill(.set(let set), let picks): PhotoSetView(set: set, picks: picks)
                case .wideRecap: PhotoSetView(set: .recap, wide: true)
                }
            }
            .fullScreenCover(item: $opened, onDismiss: { weekly.close(); if wasSurprise { wasSurprise = false; surprise.close() }; Task { await weekly.peek() } }) { which in
                SurpriseView(maker: which == .week ? weekly : surprise).environment(app).environment(finishCoordinator)
            }
            // Other photos of the week on each visit, but not on each change of tab.
            .task { if weekly.recent.isEmpty { await weekly.turnCard(asked: false) } else { await weekly.peek() } }
            .sheet(isPresented: $showPaywall) {
                PaywallView().environment(app)
            }
        }
        // The fixes draw on the GPU, which iOS refuses in the background: they stop quietly there
        // and run again on return. Only `.background` suspends, never `.inactive` (Notification
        // Center and the app switcher cause that, and nothing is lost by carrying on).
        .onChange(of: look) { _, look in
            UserDefaults.standard.set(look.rawValue, forKey: "tf.lastLook")
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: wasAway = true; photoSession.suspend(); weekly.suspend(); surprise.suspend()
            case .active: photoSession.resume(); weekly.resume(); surprise.resume()
                let isNewVisit = wasAway && opened == nil
                wasAway = false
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
    private var topRow: some View {
        HStack(spacing: 12) {
            Wordmark()
            Spacer(minLength: 0)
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

    private func featuredCard(_ featured: MotionTemplate) -> some View {
        NavigationLink(value: Route.look(.one(featured), templates.map(TemplatePick.one))) {
            VStack(alignment: .leading, spacing: 16) {
                // The title and its line sit together, so they read as one caption.
                VStack(alignment: .leading, spacing: 4) {
                    Text(featured.name)
                        .font(.display(.largeTitle))
                        .minimumScaleFactor(0.8)
                    Text(featured.tagline)
                        .font(.subheadline)
                        .opacity(0.9)
                        .lineLimit(2)
                }
                // The page's one main button, the full width of the card.
                Label("Use this template", systemImage: "play.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Color.brandFill, in: .rect(cornerRadius: Radius.control))
                    .foregroundStyle(Color.onBrand)
            }
            .foregroundStyle(.white)
            .padding(20)
            // At least 340pt tall, and taller when large text needs the room; the
            // animated artwork fills whatever size that ends up being.
            .frame(maxWidth: .infinity, minHeight: 340, alignment: .bottomLeading)
            .background {
                ZStack {
                    MotionPreview(image: ArtworkCache.image(for: featured), config: featured.modelConfig)
                    LinearGradient(
                        stops: [.init(color: .clear, location: 0.2),
                                .init(color: .black.opacity(0.35), location: 0.55),
                                .init(color: .black.opacity(0.88), location: 1)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
            .overlay(alignment: .topTrailing) {
                if featured.requiresPro, !app.isPro { ProLockChip().padding(16) }
            }
            .clipShape(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Radius.hero, style: .continuous))
            
        }
        .buttonStyle(PressableButtonStyle(scale: 0.98))
        .simultaneousGesture(TapGesture().onEnded { tapHaptic() })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(featured.requiresPro && !app.isPro ? "Locked, Pro only. " : "")Featured, trending: \(featured.name). \(featured.tagline).")
        .accessibilityAddTraits(.isButton)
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
                    ForEach(shelved) { setLink($0, among: shelved).frame(width: min(shelfWidth, 280)) }
                }
            }
            .scrollClipDisabled()
        }
        .padding(.top, 8)
    }

    private var shelved: [PhotoSet] { PhotoSet.allCases.filter { !Self.newest.contains($0) } }

    private func setLink(_ set: PhotoSet, among sets: [PhotoSet]) -> some View {
        NavigationLink(value: Route.look(.set(set), sets.map(TemplatePick.set))) { PhotoSetCard(set: set) }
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
    private var weekCard: some View {
        Button { tapHaptic(); opened = .week } label: {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    Image(systemName: "sun.horizon").font(.title3).dynamicTypeSize(...DynamicTypeSize.xxxLarge).foregroundStyle(Color.brass).frame(width: 48, height: 48)
                        .overlay { Circle().strokeBorder(Color.brass, lineWidth: 1) }.accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("From this week").font(.display(.title3)).foregroundStyle(Color.ink)
                        Text("A video from your latest photos").font(.subheadline).foregroundStyle(Color.muted)
                    }
                    .padding(.trailing, weekly.hasMore ? 28 : 0) // room for the button in the corner
                }
                if !weekly.recent.isEmpty {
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
        .buttonStyle(PressableButtonStyle(scale: 0.98)).accessibilityElement(children: .combine)
        .overlay(alignment: .topTrailing) {
            if weekly.hasMore {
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
            HStack(spacing: 14) {
                Image(systemName: "sparkles").font(.title3).dynamicTypeSize(...DynamicTypeSize.xxxLarge).foregroundStyle(Color.brass).frame(width: 48, height: 48)
                    .overlay { Circle().strokeBorder(Color.brass, lineWidth: 1) }.accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Surprise me").font(.display(.title3)).foregroundStyle(Color.ink)
                    Text("A video from a day it picks").font(.subheadline).foregroundStyle(Color.muted)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.muted).accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .cardSurface()
        }
        .buttonStyle(PressableButtonStyle(scale: 0.98)).accessibilityElement(children: .combine)
    }

    private var newestShelf: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Newest designs").font(.display(.title2)).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(Self.newest) { setLink($0, among: Self.newest).frame(width: min(shelfWidth * 1.6, 320)) }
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
        .accessibilityElement(children: .ignore).accessibilityLabel("Recap, also wide, 16 by 9").accessibilityAddTraits(.isButton)
    }

    private var filterBar: some View {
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
                                    // A solid brass chip: the chosen filter is obvious at a glance.
                                    RoundedRectangle(cornerRadius: Radius.control)
                                        .fill(Color.brandFill)
                                        .matchedGeometryEffect(id: "pill", in: filterPill)
                                } else {
                                    RoundedRectangle(cornerRadius: Radius.control).fill(Color.lift)
                                }
                            }
                            .contentShape(.rect(cornerRadius: Radius.control))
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
