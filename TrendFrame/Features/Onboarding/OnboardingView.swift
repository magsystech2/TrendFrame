import SwiftUI

/// Two-step intro shown on first launch (replayable from Settings).
struct OnboardingView: View {
    var onFinish: () -> Void

    @State private var page = 0
    /// Measured height of the dots + buttons, so each page's text sits right above them
    /// at every text size.
    @State private var controlsHeight: CGFloat = 170

    private struct Page {
        /// The template playing behind the page; nil only if the catalog is empty.
        let template: MotionTemplate?
        let title: String
        let body: String
    }

    private let pages: [Page] = [
        Page(template: TemplateCatalog.template(id: "memory-glow") ?? TemplateCatalog.all.first,
             title: "One photo.\nZero editing.",
             body: "Pick any photo. TrendFrame turns it into a moving, vertical video in seconds."),
        Page(template: TemplateCatalog.template(id: "orbit") ?? TemplateCatalog.all.dropFirst().first
                ?? TemplateCatalog.all.first,
             title: "Ride this week's\ntrends.",
             body: "Fresh motion templates drop every Monday. Post to TikTok, Reels and WhatsApp in one tap."),
    ]

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()

            TabView(selection: $page) {
                ForEach(pages.indices, id: \.self) { index in
                    pageView(pages[index]).tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()

            controls
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controlsHeight = $0 }
        }
        // Dark only here, and no status bar over the full-bleed art. Forcing the window's
        // color scheme instead would flip the tab bar's look mid-fade when onboarding ends.
        .environment(\.colorScheme, .dark)
        .statusBarHidden()
    }

    private var controls: some View {
        VStack(spacing: 20) {
            HStack(spacing: 8) {
                ForEach(pages.indices, id: \.self) { index in
                    Capsule()
                        .fill(.white.opacity(index == page ? 1 : 0.3))
                        .frame(width: index == page ? 24 : 8, height: 8)
                }
            }
            .animation(.spring(response: 0.35, dampingFraction: 0.75), value: page)
            .accessibilityHidden(true)

            PrimaryButton(title: page == pages.count - 1 ? "Get Started" : "Continue",
                          systemImage: page == pages.count - 1 ? "sparkles" : nil) {
                if page < pages.count - 1 {
                    withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) { page += 1 }
                } else {
                    onFinish()
                }
            }

            Button(action: onFinish) {
                Text("Skip")
                    .frame(minWidth: 88, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.white.opacity(0.6))
                .opacity(page == pages.count - 1 ? 0 : 1)
                .disabled(page == pages.count - 1)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
    }

    private func pageView(_ page: Page) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(page.title)
                .font(.system(.largeTitle, weight: .heavy))
                .fontWidth(.expanded)
                .minimumScaleFactor(0.7)
                .accessibilityAddTraits(.isHeader)
            Text(page.body)
                .font(.title3)
                .foregroundStyle(.white.opacity(0.78))
        }
        .foregroundStyle(.white)
        // Full-bleed marketing copy over art: grows with text size, but stops
        // before it would push the headline off screen on small phones.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal, 24)
        .padding(.bottom, controlsHeight + 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        // The text respects the safe area; the art runs edge to edge, under the
        // Dynamic Island and the home indicator.
        .background {
            ZStack {
                if let template = page.template {
                    MotionPreview(image: ArtworkCache.image(for: template), config: template.modelConfig)
                } else {
                    LinearGradient(colors: [Color(hex: 0x1B1033), Color(hex: 0xFF3B5C)], startPoint: .top, endPoint: .bottom)
                }
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.25),
                        .init(color: .black.opacity(0.7), location: 0.55),
                        .init(color: .black, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .ignoresSafeArea()
        }
    }
}

#Preview {
    OnboardingView(onFinish: {})
}
