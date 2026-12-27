import SwiftUI

/// Two-step intro shown on first launch (replayable from Settings).
struct OnboardingView: View {
    var onFinish: () -> Void

    @State private var page = 0
    /// Measured height of the dots + buttons, so each page's text sits right above them
    /// at every text size.
    @State private var controlsHeight: CGFloat = 170

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    /// What plays above a page's words: one of the app's own samples, so it shows what people get.
    private enum Art {
        case set(PhotoSet)
        case template(id: String)
    }

    private struct Page {
        let art: Art
        let title: String
        let body: String
    }

    private let pages: [Page] = [
        Page(art: .set(.photoDump),
             title: "Your camera roll,\nnow a reel.",
             body: "Pick a few photos or clips. TrendFrame makes one video from them, right on your\u{A0}iPhone."),
        // Heartbeat is free, so nobody meets a locked style here.
        Page(art: .template(id: "heartbeat"),
             title: "Pick a style.\nShare\u{A0}it.",
             body: "One photo works too. Add text or your own music, then open it in TikTok, Instagram or\u{A0}WhatsApp."),
    ]

    var body: some View {
        ZStack(alignment: .bottom) {
            backdrop.ignoresSafeArea()

            TabView(selection: $page) {
                ForEach(pages.indices, id: \.self) { index in
                    pageView(pages[index], isShown: index == page).tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            controls
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controlsHeight = $0 }
        }
        // Dark only here, like the app icon, and no status bar over it. Forcing the window's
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

    private func pageView(_ page: Page, isShown: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            card(page.art, isShown: isShown)
            Group {
                // With very large words a set line break would leave one of them alone.
                Text(typeSize.isAccessibilitySize ? page.title.replacingOccurrences(of: "\n", with: " ") : page.title)
                    .font(.display(.largeTitle))
                    .minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                Text(page.body)
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.78))
            }
            // The words come first; the card gets the height they leave.
            .layoutPriority(1)
        }
        .foregroundStyle(.white)
        // Grows with text size, but stops before the words would push the headline off
        // screen on small phones.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal, 24)
        .padding(.bottom, controlsHeight + 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }

    /// The sample on a card, like the front photo of the app icon's stack. A set of photos has
    /// the icon's two glass prints behind it; a one-photo style stands alone.
    private func card(_ art: Art, isShown: Bool) -> some View {
        GeometryReader { space in
            // Very large words on a small phone leave no room for a picture worth showing.
            if space.size.height >= 160 {
                Color.black
                    .aspectRatio(9 / 16, contentMode: .fit)
                    .overlay { film(art, isShown: isShown) }
                    .clipShape(.rect(cornerRadius: 22, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.22)) }
                    .background {
                        if case .set = art {
                            glassPrint(rim: Color(hex: 0xFFA45C), degrees: -11)
                            glassPrint(rim: Color(hex: 0x9B5CFF), degrees: 11)
                        }
                    }
                    .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
                    .padding(.vertical, 22)
                    .frame(width: space.size.width, height: space.size.height)
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func film(_ art: Art, isShown: Bool) -> some View {
        switch art {
        case .set(let set):
            // The cover is how the sample opens, so nothing jumps when it starts to play.
            if let cover = set.cover { Image(uiImage: cover).resizable().scaledToFill() }
            if !reduceMotion, UIAccessibility.isVideoAutoplayEnabled, let sample = set.sampleURL {
                LoopingPlayerView(url: sample, isPlaying: isShown)
            }
        case .template(let id):
            if let template = TemplateCatalog.template(id: id) ?? TemplateCatalog.all.first {
                MotionPreview(image: ArtworkCache.image(for: template), config: template.modelConfig, isPlaying: isShown)
            }
        }
    }

    private func glassPrint(rim: Color, degrees: Double) -> some View {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
            .fill(LinearGradient(colors: [Color(hex: 0x3A2348), Color(hex: 0x1C1026)], startPoint: .top, endPoint: .bottom))
            .strokeBorder(LinearGradient(colors: [rim, rim.opacity(0.25)], startPoint: .top, endPoint: .bottom), lineWidth: 1.5)
            // A little smaller than the card, so only the sides show.
            .scaleEffect(0.92)
            .rotationEffect(.degrees(degrees), anchor: .bottom)
    }

    /// The app icon's background: near-black aubergine with a warm glow behind the card.
    private var backdrop: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0x190B2D), Color(hex: 0x0B0A10)], startPoint: .topLeading, endPoint: .bottomTrailing)
            EllipticalGradient(colors: [Color(hex: 0x5A1A3A), Color(hex: 0x5A1A3A).opacity(0)],
                               center: UnitPoint(x: 0.5, y: 0.34), startRadiusFraction: 0, endRadiusFraction: 0.55)
        }
    }
}

#Preview {
    OnboardingView(onFinish: {})
}
