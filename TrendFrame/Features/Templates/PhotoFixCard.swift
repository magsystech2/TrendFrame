import SwiftUI

/// The Photo card on the template screen: where Restore and Colorize live (addendum §D.1–D.4,
/// ux.md §2.1). It sits under the Look row and shows a header line, the two toggles, an optional
/// trailing action (Compare, or Try Again after a failure) and at most one note.
///
/// It is both the suggestion and the control, so it needs no banner or dismiss button. The caller
/// shows it for the user's own photo only (never the Sample photo), when `session.showsCard`:
///
/// ```swift
/// if sample == nil, session.showsCard {
///     PhotoFixCard(session: session, look: look) { showCompare = true }
/// }
/// ```
///
/// It reads `PhotoSession` (an `@Observable`, so it updates by itself), posts the VoiceOver
/// announcements and the haptics for each outcome (never for progress), and never blocks: the
/// rest of the screen stays usable while a fix runs.
struct PhotoFixCard: View {
    let session: PhotoSession
    /// The look chosen on the template screen: Old photo and B&W remove color, and the card says so.
    let look: LookID
    let onCompare: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow
            chips
                .accessibilitySortPriority(3)
            if let note {
                Label {
                    Text(note.text)
                } icon: {
                    Image(systemName: note.symbol)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityLabel(note.spoken)
                .accessibilitySortPriority(1)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        // Opacity alone under Reduce Motion; otherwise it also slides down from the Look row.
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Photo")
        .sensoryFeedback(.selection, trigger: session.fixes) { _, _ in app.hapticsEnabled }
        .sensoryFeedback(trigger: session.event) { _, event in
            guard app.hapticsEnabled, let event else { return nil }
            switch event.kind {
            case .applied: return .success
            case .alreadyClean: return .warning
            case .failed: return .error
            }
        }
        // Announced once per outcome; progress ticks are left to the chips' values.
        .onChange(of: session.event) { _, event in
            guard let event else { return }
            AccessibilityNotification.Announcement(event.announcement).post()
        }
    }

    // MARK: Header

    /// One line of status or suggestion; at larger text sizes the trailing action moves under it.
    private var headerRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                headerText
                Spacer(minLength: 8)
                trailing
            }
            VStack(alignment: .leading, spacing: 4) {
                headerText
                trailing
            }
        }
    }

    private var headerText: some View {
        Text(header)
            .font(.footnote.weight(.semibold))
            // The state the user reads ("Couldn't restore this photo."), so it is 78% primary
            // (about 9:1) rather than `.secondary` (3.4:1 on this card).
            .foregroundStyle(Color.primary.opacity(0.78))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilitySortPriority(4)
            .animation(nil, value: header)
    }

    /// ux.md §2.2 and §5, by priority: the step running, the failure, "already clean", what is
    /// applied, then the suggestion.
    private var header: String {
        if let activity = session.activity { return activity.header }
        if let failure = session.failure { return failure.header }
        if session.showsAlreadyClean { return "This photo already looks clean." }
        if let applied = session.appliedFixes.summary { return applied }
        return session.canColorize ? "Black-and-white photo? Restore it or add color." : "Fix photo"
    }

    /// Try Again after a failure; Compare once a fix is applied and nothing is running.
    @ViewBuilder
    private var trailing: some View {
        if let failure = session.failure {
            Button { session.retry() } label: {
                Text("Try Again")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(PhotoFixColors.onLabel(colorScheme))
            .accessibilityLabel("Try again")
            .accessibilityHint(failure.fix == .restore ? "Tries restoring again" : "Tries colorizing again")
            .accessibilitySortPriority(2)
        } else if !session.appliedFixes.isEmpty, session.activity == nil {
            Button { onCompare() } label: {
                Text("Compare")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(PhotoFixColors.onLabel(colorScheme))
            .accessibilityHint("Shows your photo before and after.")
            .accessibilitySortPriority(2)
        }
    }

    // MARK: Toggles

    private var showsColorize: Bool {
        session.canColorize || session.fixes.colorize || session.failure?.fix == .colorize
    }

    private var chips: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                restoreChip(fillsWidth: false)
                if showsColorize { colorizeChip(fillsWidth: false) }
                Spacer(minLength: 0)
            }
            VStack(spacing: 8) {
                restoreChip(fillsWidth: true)
                if showsColorize { colorizeChip(fillsWidth: true) }
            }
        }
    }

    private func restoreChip(fillsWidth: Bool) -> some View {
        PhotoFixToggles.restore(session, fillsWidth: fillsWidth)
    }

    private func colorizeChip(fillsWidth: Bool) -> some View {
        PhotoFixToggles.colorize(session, fillsWidth: fillsWidth)
    }

    // MARK: Note

    private struct Note {
        let text: String
        let symbol: String
        var spoken: String
    }

    /// At most one note, by priority: the failure's detail, the first-use note, the look note, the
    /// AI-guess note.
    private var note: Note? {
        if let detail = session.failure?.note {
            return Note(text: detail, symbol: "info.circle", spoken: detail)
        }
        if case .preparingColorize(firstTime: true)? = session.activity {
            let text = "First time only. Everything stays on your iPhone."
            return Note(text: text, symbol: "lock.fill", spoken: text)
        }
        let colorizing = session.fixes.colorize || session.appliedFixes.colorize
        if colorizing, look.removesColor {
            return Note(text: "\(look.title) removes color, so Colorize won't show.", symbol: "info.circle",
                        spoken: "\(look.spokenName) removes color, so Colorize won't show.")
        }
        if session.appliedFixes.colorize {
            let text = "Colors are an AI guess and may not be accurate."
            return Note(text: text, symbol: "info.circle", spoken: text)
        }
        return nil
    }
}

// MARK: - The two toggles, shared with the Compare sheet

/// The Restore and Colorize toggles bound to a session, in the shared `PhotoFixToggleStyle`.
@MainActor
enum PhotoFixToggles {
    static func restore(_ session: PhotoSession, fillsWidth: Bool = false) -> some View {
        Toggle(isOn: Binding(get: { session.fixes.restore }, set: { session.setRestore($0) })) {
            Text("Restore")
        }
        .toggleStyle(PhotoFixToggleStyle(fix: .restore, working: session.activity?.fix == .restore ? session.activity : nil,
                                         fillsWidth: fillsWidth))
    }

    static func colorize(_ session: PhotoSession, fillsWidth: Bool = false) -> some View {
        Toggle(isOn: Binding(get: { session.fixes.colorize }, set: { session.setColorize($0) })) {
            Text("Colorize")
        }
        .toggleStyle(PhotoFixToggleStyle(fix: .colorize, working: session.activity?.fix == .colorize ? session.activity : nil,
                                         fillsWidth: fillsWidth))
    }
}

// MARK: - The photo menu's Fix Photo section

/// The "Fix Photo" section of the photo menu (the round button next to Generate): two checkmark
/// toggles with a subtitle each (ux.md §2.3). The caller adds it for the user's own photo only
/// (`sample == nil`); Colorize is disabled unless the photo offers it.
///
/// ```swift
/// Menu { …sources…; if sample == nil { PhotoFixMenuSection(session: session) } } label: { … }
/// ```
struct PhotoFixMenuSection: View {
    let session: PhotoSession

    var body: some View {
        if session.hasPhoto {
            Section("Fix Photo") {
                Toggle(isOn: Binding(get: { session.fixes.restore }, set: { session.setRestore($0) })) {
                    Label {
                        Text("Restore Photo")
                        Text("Removes dust, scratches and fading")
                    } icon: {
                        Image(systemName: "bandage")
                    }
                }
                .disabled(!session.canRestore)
                if session.canColorize || session.fixes.colorize {
                    Toggle(isOn: Binding(get: { session.fixes.colorize }, set: { session.setColorize($0) })) {
                        Label {
                            Text("Colorize Photo")
                            Text("Adds color to black-and-white photos")
                        } icon: {
                            Image(systemName: "paintpalette")
                        }
                    }
                    .disabled(!session.canColorize && !session.fixes.colorize)
                }
            }
        }
    }
}

// MARK: - The preview's busy state

/// Over the template preview while a fix runs: a light sweep, or a static 15% dim under Reduce
/// Motion. The preview keeps showing the last good photo under it (ux.md §3).
///
/// ```swift
/// .overlay { if session.isWorking { PhotoWorkingOverlay() } }
/// ```
struct PhotoWorkingOverlay: View {
    @State private var phase: CGFloat = -1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                Color.black.opacity(0.15)
            } else {
                GeometryReader { geo in
                    LinearGradient(colors: [.clear, .white.opacity(0.28), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
                        .frame(width: geo.size.width * 0.8)
                        .offset(x: phase * geo.size.width * 1.6)
                        .blendMode(.plusLighter)
                }
                .onAppear {
                    withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: false)) { phase = 1 }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .transition(.opacity)
    }
}

// MARK: - Previews

#if DEBUG
/// A stand-in for the real fixer in previews and screenshots: it draws its results with
/// CoreGraphics (a faded print, then a restored one, then a colored one) after a short or an
/// endless wait. No Core Image, no model.
final class PreviewPhotoFixer: PhotoFixing, @unchecked Sendable {
    enum Behavior {
        /// Results after about a third of a second.
        case succeed
        /// Never finishes (the header shows the working state).
        case slow
        /// Colorize reports "getting ready" and never finishes.
        case firstColorize
        /// Restore says the photo is clean.
        case clean
        /// Both fixes fail.
        case fail
    }

    let behavior: Behavior
    init(_ behavior: Behavior) { self.behavior = behavior }

    func analyze(_ image: CGImage) async -> PhotoAnalysis {
        var a = PhotoAnalysis(unmeasuredWidth: image.width, height: image.height)
        a.isMeasured = true
        a.p95Chroma = 0.04
        a.hueSpread = 2
        return a
    }

    func restore(_ image: CGImage, analysis: PhotoAnalysis) async throws -> RestoreResult {
        switch behavior {
        case .succeed:
            try await Task.sleep(for: .milliseconds(350))
            return .restored(PreviewPhotos.make(.restored))
        case .slow, .firstColorize:
            try await Task.sleep(for: .seconds(3600))
            return .alreadyClean
        case .clean:
            try await Task.sleep(for: .milliseconds(200))
            return .alreadyClean
        case .fail:
            throw PhotoFixError.restoreFailed
        }
    }

    func colorize(_ image: CGImage, status: @escaping @Sendable (ColorizeStatus) -> Void) async throws -> CGImage {
        switch behavior {
        case .succeed, .clean:
            try await Task.sleep(for: .milliseconds(350))
            return PreviewPhotos.make(.colorized)
        case .slow:
            status(.running)
            try await Task.sleep(for: .seconds(3600))
        case .firstColorize:
            status(.preparing(firstTime: true))
            try await Task.sleep(for: .seconds(3600))
        case .fail:
            throw PhotoFixError.colorizeFailed
        }
        return image
    }

    var colorizerIsAvailable: Bool { true }
    func prewarmColorizer() async {}
    func releaseColorizer() async {}
}

/// Drawn stand-ins for a damaged print and its fixed versions: a sky, hills and a figure, with
/// a faded or a restored or a colored palette.
enum PreviewPhotos {
    enum Look { case faded, restored, colorized }

    static func make(_ look: Look, width: Int = 600, height: Int = 800) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        func color(_ gray: CGFloat, _ tint: (CGFloat, CGFloat, CGFloat)) -> CGColor {
            CGColor(srgbRed: gray * tint.0, green: gray * tint.1, blue: gray * tint.2, alpha: 1)
        }
        // Faded prints sit between 0.30 and 0.75; the restored one uses the full range.
        let low: CGFloat = look == .faded ? 0.30 : 0.05, high: CGFloat = look == .faded ? 0.75 : 0.95
        let tint: (CGFloat, CGFloat, CGFloat) = look == .faded ? (1, 0.93, 0.78) : (1, 1, 1)
        func level(_ t: CGFloat) -> CGFloat { low + (high - low) * t }
        let w = CGFloat(width), h = CGFloat(height)
        let sky = look == .colorized ? [CGColor(srgbRed: 0.55, green: 0.75, blue: 0.95, alpha: 1), CGColor(srgbRed: 0.95, green: 0.85, blue: 0.7, alpha: 1)]
                                     : [color(level(0.95), tint), color(level(0.7), tint)]
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: sky as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: h * 0.4), options: [])
        ctx.setFillColor(look == .colorized ? CGColor(srgbRed: 0.35, green: 0.55, blue: 0.3, alpha: 1) : color(level(0.35), tint))
        ctx.fillEllipse(in: CGRect(x: -w * 0.3, y: -h * 0.25, width: w * 1.6, height: h * 0.8))
        ctx.setFillColor(look == .colorized ? CGColor(srgbRed: 0.2, green: 0.3, blue: 0.5, alpha: 1) : color(level(0.12), tint))
        ctx.fill(CGRect(x: w * 0.3, y: h * 0.1, width: w * 0.4, height: h * 0.4))
        ctx.setFillColor(look == .colorized ? CGColor(srgbRed: 0.93, green: 0.74, blue: 0.62, alpha: 1) : color(level(0.7), tint))
        ctx.fillEllipse(in: CGRect(x: w * 0.38, y: h * 0.48, width: w * 0.24, height: w * 0.28))
        if look == .faded {
            // Dust and a crack.
            ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85))
            ctx.setLineWidth(2)
            ctx.move(to: CGPoint(x: 0, y: h * 0.62))
            ctx.addLine(to: CGPoint(x: w * 0.3, y: h * 0.55))
            ctx.addLine(to: CGPoint(x: w * 0.5, y: h * 0.3))
            ctx.addLine(to: CGPoint(x: w * 0.55, y: 0))
            ctx.strokePath()
            ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.8))
            for i in 0..<40 {
                let x = CGFloat((i * 97) % width), y = CGFloat((i * 211) % height)
                ctx.fillEllipse(in: CGRect(x: x, y: y, width: 3 + CGFloat(i % 4), height: 3 + CGFloat(i % 3)))
            }
        }
        return ctx.makeImage()!
    }
}

/// A card on a surface, in one of its states, in one appearance.
@MainActor
private struct CardPreview: View {
    enum Scene { case suggestion, restoring, firstColorize, applied, appliedUnderBW, failed, clean }

    let scene: Scene
    let scheme: ColorScheme
    @State private var session: PhotoSession

    init(_ scene: Scene, scheme: ColorScheme) {
        self.scene = scene
        self.scheme = scheme
        let behavior: PreviewPhotoFixer.Behavior = switch scene {
        case .suggestion, .applied, .appliedUnderBW: .succeed
        case .restoring: .slow
        case .firstColorize: .firstColorize
        case .failed: .fail
        case .clean: .clean
        }
        _session = State(initialValue: PhotoSession(fixer: PreviewPhotoFixer(behavior), printMaker: { _ in .none },
                                                    noticeDuration: .seconds(3600)))
    }

    var body: some View {
        PhotoFixCard(session: session, look: scene == .appliedUnderBW ? .oldPhoto : .original) {}
            .padding(20)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(Color(.systemBackground))
            .environment(AppModel())
            .preferredColorScheme(scheme)
            .task {
                session.setPhoto(cgImage: PreviewPhotos.make(.faded))
                await session.waitUntilSettled()
                switch scene {
                case .suggestion: break
                case .restoring, .clean, .failed: session.setRestore(true)
                case .firstColorize: session.setColorize(true)
                case .applied, .appliedUnderBW:
                    session.setRestore(true)
                    session.setColorize(true)
                }
            }
    }
}

#Preview("Suggestion · light") { CardPreview(.suggestion, scheme: .light) }
#Preview("Suggestion · dark") { CardPreview(.suggestion, scheme: .dark) }
#Preview("Restoring · light") { CardPreview(.restoring, scheme: .light) }
#Preview("Restoring · dark") { CardPreview(.restoring, scheme: .dark) }
#Preview("Getting Colorize ready · light") { CardPreview(.firstColorize, scheme: .light) }
#Preview("Getting Colorize ready · dark") { CardPreview(.firstColorize, scheme: .dark) }
#Preview("Restored and colorized · light") { CardPreview(.applied, scheme: .light) }
#Preview("Restored and colorized · dark") { CardPreview(.applied, scheme: .dark) }
#Preview("Colorize under Old photo · light") { CardPreview(.appliedUnderBW, scheme: .light) }
#Preview("Colorize under Old photo · dark") { CardPreview(.appliedUnderBW, scheme: .dark) }
#Preview("Already clean · light") { CardPreview(.clean, scheme: .light) }
#Preview("Already clean · dark") { CardPreview(.clean, scheme: .dark) }
#Preview("Failed · light") { CardPreview(.failed, scheme: .light) }
#Preview("Failed · dark") { CardPreview(.failed, scheme: .dark) }
#Preview("Accessibility size · light") {
    CardPreview(.applied, scheme: .light).dynamicTypeSize(.accessibility2)
}
#endif
