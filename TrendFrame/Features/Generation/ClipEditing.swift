import SwiftData
import SwiftUI

// What Result and the History detail screen share when a clip can be edited (spec §2.3, §2.4,
// §9.5): the Edit row, the pending state of Share and Save, the failure banner and the Pro
// re-finish. Both screens put `ClipControls` under their player card; the History grid uses
// `ProgressRing`.
//
// Everything that changes while a job runs (its progress, its failure) is read here, in small
// views, so the player card above never re-evaluates on a progress tick.

// MARK: - Shorthand

extension Clip {
    /// The finish the clip is going to show: the edit still rendering, else what its file shows.
    /// The Edit row and the detail rows describe this, since it is what the user chose last.
    var shownFinish: ClipFinish { pendingFinish ?? finish }
}

extension ClipFinish {
    /// "“Summer 1987” · Classic" for the detail row; nil without text. Typed line breaks read as
    /// spaces.
    var textSummary: String? {
        guard let text else { return nil }
        let oneLine = text.content.split(whereSeparator: \.isNewline).joined(separator: " ")
        return "“\(oneLine)” · \(TextStylePreset.preset(text.style).name)"
    }
}

extension FinishCoordinator {
    /// 0...1 while the clip's finish is pending, nil when nothing is. A finish that is saved but
    /// has no job yet (the moment between launch and `resumePending`) reads as 0, so Share can't
    /// hand out the file the edit is about to replace.
    func shownProgress(for clip: Clip) -> Double? {
        if let progress = pendingProgress(for: clip.id) { return progress }
        if clip.pendingFinishData != nil, state(for: clip.id) == nil { return 0 }
        return nil
    }

    /// Pro "Remove watermark" / "Export again without watermark" at 1080p (§2.3, §2.4): the clean
    /// master is finished again, with no new generation and no quota. The finish stays what the
    /// clip last had, and the watermark follows the current plan (§2.6).
    func removeWatermark(from clip: Clip, isPro: Bool, context: ModelContext) {
        commit(clip.shownFinish, to: clip, isPro: isPro, context: context)
    }
}

extension Clip {
    /// Whether a Pro user can drop the watermark with an instant re-finish: the file shows one,
    /// the master doesn't, and no edit is rendering. (A pre-feature master has it baked in: only
    /// a new generation removes it.)
    func canRemoveWatermarkInstantly(isPro: Bool, pending: Bool) -> Bool {
        isPro && hasWatermark && !masterIsWatermarked && !pending
    }
}

// MARK: - The controls under the player

/// Edit row, safe-zone toggle, failure banner, Share, Save and a screen's own upsell, in the
/// order Result and the detail screen both show them.
struct ClipControls<Upsell: View>: View {
    let clip: Clip
    @Binding var showSafeZones: Bool
    /// Opens the editor on a tab.
    let onEdit: (ClipEditTab) -> Void
    @ViewBuilder var upsell: () -> Upsell

    @Environment(FinishCoordinator.self) private var coordinator

    var body: some View {
        VStack(spacing: 14) {
            ClipEditRow(finish: clip.shownFinish, isDisabled: coordinator.isMasterMissing(clip), onEdit: onEdit)

            if !clip.isWide { Toggle(isOn: $showSafeZones.animation(.easeInOut)) {
                Label("Safe-zone guides", systemImage: "rectangle.dashed")
                    .font(.subheadline.weight(.medium))
            }
            .tint(Color.brandFill) }

            if let message = coordinator.failureMessage(for: clip.id) {
                FinishFailureBanner(
                    clip: clip,
                    message: message,
                    // A clip that can't be edited can't render again: only the way out is offered.
                    canRetry: !coordinator.isMasterMissing(clip)
                )
            }

            ClipShareControls(clip: clip, progress: coordinator.shownProgress(for: clip))

            upsell()
        }
    }
}

// MARK: - Edit row

/// Which editor tab a button opens. `ClipEditorCover` maps it to the editor's own tab.
enum ClipEditTab: Hashable {
    case text, look
}

/// Two equal capsule buttons, 52 pt tall: **Aa Text** (**Aa Edit text** once there is text) and
/// **◐ Look · Original**. When the master is gone both are disabled, with the reason under them
/// (§2.4, §8.4).
struct ClipEditRow: View {
    let finish: ClipFinish
    var isDisabled = false
    let onEdit: (ClipEditTab) -> Void

    var body: some View {
        VStack(spacing: 8) {
            // Side by side; stacked once the labels (Dynamic Type) no longer fit in one line.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { textButton; lookButton }
                VStack(spacing: 12) { textButton; lookButton }
            }
            if isDisabled {
                Text("The original video is missing, so this clip can't be edited.")
                    .font(.footnote)
                    .foregroundStyle(Color.muted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
        }
        .disabled(isDisabled)
    }

    private var textButton: some View {
        editButton(finish.text == nil ? "Text" : "Edit text", systemImage: "textformat") { onEdit(.text) }
            .accessibilityLabel(finish.text == nil ? "Add text" : "Edit text")
            .accessibilityHint("Opens the video editor")
    }

    private var lookButton: some View {
        editButton("Look · \(finish.look.title)", systemImage: "circle.lefthalf.filled") { onEdit(.look) }
            .accessibilityLabel("Look: \(finish.look.spokenName)")
            .accessibilityHint("Opens the video editor")
    }

    private func editButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(.semibold))
                // Both get half the row, and the longer one may need a little more than that.
                .lineLimit(1).minimumScaleFactor(0.7)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 52)
        }
        .buttonStyle(EditCapsuleStyle())
    }
}

/// A 52 pt button on a quiet fill. (The system bordered style pads its label by another
/// 6 pt a side, which would make the row 64 pt.)
private struct EditCapsuleStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.primary)
            .background(Color.lift, in: .rect(cornerRadius: Radius.control))
            .contentShape(.rect(cornerRadius: Radius.control))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

// MARK: - Share and Save while an edit renders

/// Share and Save for the clip's file. While the finish renders (`progress` non-nil) the tiles
/// dim to 40% and are off, and Save reads "Preparing… 62%" with a ring: the file they would hand
/// out is the one being replaced (§9.5). A failed job leaves `progress` nil: the clip keeps its
/// last good file, and Share and Save work on it.
struct ClipShareControls: View {
    let clip: Clip
    let progress: Double?

    var body: some View {
        VStack(spacing: 14) {
            let title = "\(clip.name) · TrendFrame"
            if progress != nil {
                ShareRow(url: clip.videoURL, title: title, clipID: clip.id, thumbnailURL: clip.thumbnailURL)
                    .opacity(0.4)
                    .disabled(true)
                    // One inert element instead of four dimmed buttons.
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Share")
                    .accessibilityHint("Available when your video is ready")
            } else {
                ShareRow(url: clip.videoURL, title: title, clipID: clip.id, thumbnailURL: clip.thumbnailURL)
            }

            if let progress {
                PreparingButton(progress: progress)
            } else {
                // A new file is a new save: "Saved to Photos" is about the old one.
                SaveToPhotosButton(url: clip.videoURL, clipID: clip.id)
                    .id(clip.videoFileName)
            }
        }
    }
}

/// `SaveToPhotosButton`'s stand-in while the clip's file is being replaced. Not a disabled
/// button: a disabled one would dim the ring and the percentage, which are what it is for.
private struct PreparingButton: View {
    let progress: Double

    var body: some View {
        HStack(spacing: 10) {
            ProgressRing(progress: progress, lineWidth: 3)
                .frame(width: 18, height: 18)
            Text("Preparing… \(ProgressRing.percent(progress))%")
                .monospacedDigit()
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, minHeight: 50)
        .background(Color.primary.opacity(0.12), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Save to Photos")
        .accessibilityValue("Preparing, \(ProgressRing.percent(progress)) percent")
        .accessibilityHint("Available when your video is ready")
        .accessibilityAddTraits([.isButton, .updatesFrequently])
    }
}

/// A determinate ring: a track and an arc that starts at 12 o'clock. It takes the foreground
/// color.
struct ProgressRing: View {
    /// 0...1.
    let progress: Double
    var lineWidth: CGFloat = 3

    var body: some View {
        ZStack {
            Circle().stroke(lineWidth: lineWidth).opacity(0.25)
            // A sliver from the start, so a job that hasn't reported yet still reads as a ring in
            // motion rather than an empty circle.
            Circle()
                .trim(from: 0, to: min(1, max(0.03, progress)))
                .stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .animation(.linear(duration: 0.15), value: progress)
        .accessibilityHidden(true)
    }

    /// 0...100, for "62%".
    static func percent(_ progress: Double) -> Int {
        Int((min(1, max(0, progress)) * 100).rounded())
    }
}

// MARK: - Failure banner

/// "Not enough storage for this video…" with **Try Again** and **Discard Edit** (§8.4, §9.5),
/// above Share. The clip keeps its last good file either way.
struct FinishFailureBanner: View {
    let clip: Clip
    let message: String
    /// False when the master is gone: nothing can render again, so only Discard Edit is offered.
    var canRetry = true

    @Environment(AppModel.self) private var app
    @Environment(FinishCoordinator.self) private var coordinator
    @Environment(\.modelContext) private var context

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text(message)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            // Side by side; stacked at accessibility sizes.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { buttons }
                VStack(spacing: 10) { buttons }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var buttons: some View {
        if canRetry {
            Button {
                coordinator.retry(clip, isPro: app.isPro, context: context)
            } label: {
                Text("Try Again").foregroundStyle(Color.onBrand).frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.brandFill)
        }
        Button {
            coordinator.discardPending(clip, context: context)
        } label: {
            Text("Discard Edit").frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(.bordered)
        .tint(.primary)
    }
}

/// An accent text button for the upsells, as Result has always drawn them.
struct ClipUpsellButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.footnote.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.brass)
    }
}
