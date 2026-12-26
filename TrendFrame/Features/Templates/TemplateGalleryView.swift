import SwiftUI
import UIKit

/// Home screen: this week's trends, a featured hero, filters and the template grid.
struct TemplateGalleryView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case trending = "Trending"
        case new = "New"
        case earlyAccess = "Early Access"

        var id: String { rawValue }

        func matches(_ template: MotionTemplate) -> Bool {
            switch self {
            case .all: true
            case .trending: template.isTrending
            case .new: template.isNew
            case .earlyAccess: template.isEarlyAccess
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
                VStack(alignment: .leading, spacing: 22) {
                    weeklyHeader
                    if templates.isEmpty {
                        // Only if the catalog failed to load: say so instead of a blank screen.
                        ContentUnavailableView("No templates right now", systemImage: "sparkles.rectangle.stack",
                                               description: Text("New templates drop every Monday. Check back soon."))
                            .padding(.top, 40)
                    }
                    if filter == .all, let featured { featuredCard(featured) }
                    // Extra air between the hero and the chips, so the card gets the attention.
                    filterBar.padding(.top, 6)
                    LazyVGrid(columns: columns, spacing: 26) {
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
            .navigationTitle("TrendFrame")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if !app.isPro {
                        // Plain text: system toolbars (Liquid Glass) don't draw custom
                        // shapes inside button labels, so the quota lives in the header.
                        Button("Go Pro") { showPaywall = true }
                            .fontWeight(.bold)
                    }
                }
            }
            .navigationDestination(for: MotionTemplate.self) { template in
                TemplateDetailView(template: template, session: photoSession, look: $look)
                    .zoomDestination(id: template.id, in: zoom)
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
        VStack(alignment: .leading, spacing: 6) {
            Label("Trending this week", systemImage: "flame.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)
            // The countdown is a small pill, so it stays quiet next to the heading.
            HStack(spacing: 4) {
                Image(systemName: "clock")
                Text("New drop in")
                RefreshCountdown()
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(.secondarySystemFill), in: Capsule())
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private var planPill: some View {
        if app.isPro {
            // Already Pro: a quiet badge, not a second call to action.
            HStack(spacing: 5) {
                Image(systemName: "crown.fill").foregroundStyle(Color.brandFill)
                Text("Pro").foregroundStyle(.primary)
            }
            .font(.footnote.weight(.bold))
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .background(Color(.secondarySystemFill), in: Capsule())
                .accessibilityLabel("TrendFrame Pro. Unlimited videos.")
        } else {
            Button {
                showPaywall = true
            } label: {
                HStack(spacing: 8) {
                    HStack(spacing: 3) {
                        ForEach(0..<AppModel.freeDailyLimit, id: \.self) { index in
                            Circle()
                                .fill(index < app.remainingFreeGenerations ? Color.accentColor : Color(.tertiaryLabel))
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
                .background(Color(.secondarySystemFill), in: Capsule())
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
            VStack(alignment: .leading, spacing: 10) {
                TagBadge(kind: .trending)
                // The title and its social-proof line sit together, so the line reads as its caption.
                VStack(alignment: .leading, spacing: 2) {
                    Text(featured.name)
                        .font(.system(.largeTitle, weight: .heavy))
                        .fontWidth(.expanded)
                        .foregroundStyle(.white)
                        .minimumScaleFactor(0.8)
                    Text(featured.socialProof ?? "#1 this week")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                }
                HStack(alignment: .bottom) {
                    Text(featured.tagline)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    // Brand-filled with a play mark: the clearest "tap here" on the screen.
                    Label("Try it", systemImage: "play.fill")
                        .font(.headline)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .background(Color.brandFill, in: Capsule())
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                }
            }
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
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .zoomSource(id: featured.id, in: zoom)
        }
        .buttonStyle(PressableButtonStyle(scale: 0.98))
        .simultaneousGesture(TapGesture().onEnded { tapHaptic() })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(featured.requiresPro && !app.isPro ? "Locked, Pro only. " : "")Featured, trending: \(featured.name). \(featured.tagline). \(featured.socialProof ?? "Number 1 this week").")
        .accessibilityAddTraits(.isButton)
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
                            .foregroundStyle(filter == item ? Color.white : .primary)
                            .background {
                                if filter == item {
                                    // A brand-filled pill: the chosen filter is obvious at a glance.
                                    Capsule()
                                        .fill(Color.brandFill)
                                        .matchedGeometryEffect(id: "pill", in: filterPill)
                                } else {
                                    Capsule().fill(Color(.secondarySystemFill))
                                }
                            }
                            .contentShape(Capsule())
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
