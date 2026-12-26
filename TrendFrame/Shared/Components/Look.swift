import SwiftUI
import UIKit

// The look TrendFrame shares with LineCut: warm paper or charcoal, brass, and serif headings.
// The values are LineCut's own, so change them in both apps.

extension Color {
    private static func pair(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }
    private static func rgb(_ red: Double, _ green: Double, _ blue: Double, _ alpha: Double = 1) -> UIColor {
        UIColor(red: red, green: green, blue: blue, alpha: alpha)
    }

    /// The page: warm paper, or charcoal.
    static let paper = pair(light: rgb(0.973, 0.961, 0.929), dark: rgb(0.071, 0.071, 0.071))
    /// Cards and rows, a step lighter than the page.
    static let surface = pair(light: rgb(0.988, 0.980, 0.961), dark: rgb(0.118, 0.118, 0.118))
    /// A quiet fill for a control on the page or on a card.
    static let lift = pair(light: rgb(0.36, 0.24, 0.10, 0.075), dark: rgb(1, 1, 1, 0.08))
    static let ink = pair(light: rgb(0.110, 0.098, 0.082), dark: rgb(0.961, 0.961, 0.961))
    static let muted = pair(light: rgb(0.420, 0.396, 0.376), dark: rgb(0.627, 0.627, 0.627))
    static let hairline = pair(light: rgb(0.450, 0.360, 0.200, 0.20), dark: rgb(1, 1, 1, 0.08))
    /// The accent for icons, links and what is chosen. Deeper on a light page, to stay readable.
    static let brass = pair(light: rgb(0.478, 0.373, 0.220), dark: rgb(0.784, 0.667, 0.478))
    /// The fill of every main button and badge. Its words are `onBrand`.
    static let brandFill = pair(light: rgb(0.549, 0.439, 0.278), dark: rgb(0.784, 0.667, 0.478))
    /// Words on `brandFill`: white on the deep brass of light, near black on the pale brass of dark.
    static let onBrand = pair(light: .white, dark: rgb(0.102, 0.102, 0.102))
    /// Pale brass for strokes and icons on always-dark screens.
    static let brandOnDark = Color(red: 0.784, green: 0.667, blue: 0.478)
    /// Behind the chosen item of a list.
    static let brassSoft = pair(light: rgb(0.925, 0.886, 0.800), dark: rgb(0.220, 0.196, 0.122))
}

extension Font {
    /// Headings, in LineCut's serif.
    static func display(_ style: Font.TextStyle, _ weight: Font.Weight = .medium) -> Font {
        .system(style, design: .serif, weight: weight)
    }
}

/// The app's name with a fine brass line under it, at the top of the gallery.
struct Wordmark: View {
    @ScaledMetric(relativeTo: .title) private var size = 34.0
    var body: some View {
        Text("TrendFrame")
            .font(.custom("BodoniSvtyTwoITCTT-Book", fixedSize: min(size, 52)))
            .foregroundStyle(Color.ink)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.bottom, 3)
            .overlay(alignment: .bottom) { Rectangle().fill(Color.brass).frame(height: 1) }
            .accessibilityAddTraits(.isHeader)
    }
}

/// How the app looks. It starts light, as LineCut does.
enum Appearance: String, CaseIterable {
    case system, light, dark
    static let key = "tf.appearance"
    var title: String { switch self { case .system: "Match iPhone"; case .light: "Light"; case .dark: "Dark" } }
    var symbol: String { switch self { case .system: "circle.lefthalf.filled"; case .light: "sun.max"; case .dark: "moon" } }
    var scheme: ColorScheme? { switch self { case .system: nil; case .light: .light; case .dark: .dark } }
}

/// Three buttons for how the app looks: like the iPhone, light or dark.
struct AppearancePicker: View {
    @AppStorage(Appearance.key) private var look = Appearance.light
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 2) { choices }
            VStack(spacing: 2) { choices }
        }
        .padding(3)
        .background(Color.ink.opacity(0.07), in: .rect(cornerRadius: 11))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Appearance")
    }

    private var choices: some View {
        ForEach(Appearance.allCases, id: \.self) { one in
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { look = one }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: one.symbol)
                    Text(one.title).lineLimit(1).fixedSize()
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(look == one ? Color.onBrand : Color.ink)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background { if look == one { RoundedRectangle(cornerRadius: 8).fill(Color.brandFill) } }
                .contentShape(.rect(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(look == one ? .isSelected : [])
        }
    }
}

enum BarStyle {
    /// Serif titles in the navigation bars, in the page's ink. The bars themselves stay the system's.
    @MainActor static func apply() {
        // The filled button of an alert. iOS writes on it in white, so it's the deep brass in dark mode too.
        UIView.appearance(whenContainedInInstancesOf: [UIAlertController.self]).tintColor =
            UIColor(red: 0.549, green: 0.439, blue: 0.278, alpha: 1)
        func serif(_ style: UIFont.TextStyle, _ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
            let base = UIFont.systemFont(ofSize: size, weight: weight)
            let font = base.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: size) } ?? base
            return UIFontMetrics(forTextStyle: style).scaledFont(for: font)
        }
        let bar = UINavigationBar.appearance()
        bar.largeTitleTextAttributes = [.font: serif(.largeTitle, 34, .medium), .foregroundColor: UIColor(Color.ink)]
        bar.titleTextAttributes = [.font: serif(.headline, 18, .medium), .foregroundColor: UIColor(Color.ink)]
    }
}

extension View {
    /// Attaches an alert: `.popup { $0.alert(…) }`. The app's tint would also color the words on an alert's
    /// filled button, so the alert hangs on an untinted view behind this one. `BarStyle` sets the fill.
    func popup<Host: View>(@ViewBuilder _ host: (Color) -> Host) -> some View {
        background { host(Color.clear).tint(nil) }
    }
}
