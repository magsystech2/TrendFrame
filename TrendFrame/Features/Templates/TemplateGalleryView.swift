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

        var id: String { rawValue }

        func matches(_ template: MotionTemplate) -> Bool {
            switch self {
            case .all: true
            case .trending: template.isTrending
            case .new: template.isNew
            case .earlyAccess: template.isEarlyAccess
            case .photoSets, .words: false
            }
        }

        var sets: [PhotoSet] {
            switch self {
            case .photoSets: PhotoSet.allCases.filter { !$0.isAboutWords }
            case .words: PhotoSet.allCases.filter(\.isAboutWords)
            default: []
            }
        }
    }

    @Environment(AppModel.self) private var app
    @State private var filter: Filter = .all
    @State private var showPaywall = false
    /// The user's photo and the Restore and Colorize fixes on it. It lives here so it carries over
    /// from one template to the next.
    @State private var photoSession = PhotoSession()
    @Environment(\.scenePhase) private var scenePhase
    /// The look picked on a template screen. Like the photo, it carries over from one template
    /// to the next, and it is remembered for the next launch.
    @State private var look = LookID(UserDefaults.standard.string(forKey: "tf.lastLook") ?? LookID.original.rawValue)
    @Namespace private var zoom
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
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    topRow
                    weeklyHeader
                    if templates.isEmpty {
                        // Only if the catalog failed to load: say so instead of a blank screen.
                        ContentUnavailableView("No templates right now", systemImage: "sparkles.rectangle.stack",
                                               description: Text("New templates drop every Monday. Check back soon."))
                            .padding(.top, 40)
                    }
                    if filter == .all, let featured { featuredCard(featured) }
                    if filter == .all { setsShelf }
                    // Extra air between the hero and the chips, so the card gets the attention.
                    filterBar.padding(.top, 8)
                    LazyVGrid(columns: columns, spacing: 24) {
                        ForEach(filter.sets) { setLink($0) }
                        ForEach(filtered) { template in
                            NavigationLink(value: template) {
                                TemplateCardView(template: template)
                                    .zoomSource(id: template.id, in: zoom)
                            }
                            .buttonStyle(PressableButtonStyle())
                            .simultaneousGesture(TapGesture().onEnded { tapHaptic() })
                        }
                    }
                    .animation(.spring(response: 0.45, dampingFraction: 0.85), value: filter)
                }
                .padding(.horizontal, 20)
                // Room under the last row, so it never feels cut off by the tab bar.
                .padding(.bottom, 56)
            }
            .background(Color.paper)
            // The name sits on the page, as in LineCut. The title still names the back button.
            .navigationTitle("TrendFrame")
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: MotionTemplate.self) { template in
                TemplateDetailView(template: template, session: photoSession, look: $look)
                    .zoomDestination(id: template.id, in: zoom)
            }
            .navigationDestination(for: PhotoSet.self) { set in
                PhotoSetView(set: set)
                    .zoomDestination(id: set.templateID, in: zoom)
            }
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
            case .background: photoSession.suspend()
            case .active: photoSession.resume()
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

    /// "Trending this week" + next-drop countdown, with the plan / free-quota pill.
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
            Text("Trending this week")
                .font(.display(.title2))
                .accessibilityAddTraits(.isHeader)
            // Quiet text under the heading, not another pill competing with it.
            HStack(spacing: 4) {
                Text("New drop in")
                RefreshCountdown()
                    .fontWeight(.semibold)
            }
            .font(.footnote)
            .foregroundStyle(Color.muted)
            .accessibilityElement(children: .combine)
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
        NavigationLink(value: featured) {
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
            .zoomSource(id: featured.id, in: zoom)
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
                    ForEach(Filter.photoSets.sets + Filter.words.sets) { setLink($0).frame(width: min(shelfWidth, 280)) }
                }
            }
            .scrollClipDisabled()
        }
        .padding(.top, 8)
    }

    private func setLink(_ set: PhotoSet) -> some View {
        NavigationLink(value: set) {
            PhotoSetCard(set: set).zoomSource(id: set.templateID, in: zoom)
        }
        .buttonStyle(PressableButtonStyle())
        .simultaneousGesture(TapGesture().onEnded { tapHaptic() })
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(Filter.allCases) { item in
                    Button {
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
