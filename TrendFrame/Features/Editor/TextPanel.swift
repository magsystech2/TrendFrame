import SwiftUI
import UIKit

/// The editor's Text tab (spec §9.1): the text field with its counter and Remove, six style
/// tiles, the color swatches, the position picker and the five animations. Everything is a
/// pick on the model; the preview above redraws from its next frame.
///
/// While the field has focus the panel collapses to the field, a compact style row and a Done
/// key that closes the keyboard (the typing mode). At accessibility sizes the rows become
/// labeled stacks and the counter is always shown.
struct TextPanel: View {
    let model: FinishEditorModel
    /// Whether the field has focus: the typing mode.
    @Binding var isTyping: Bool
    /// A position pick: the guides show for a moment so the user sees where the text will sit.
    var onPositionPicked: () -> Void = {}
    /// An animation pick: the preview replays from frame 0.
    var onAnimationPicked: () -> Void = {}

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    /// Room for "Motion", the longest label, at every text size.
    @ScaledMetric(relativeTo: .footnote) private var labelRoom: CGFloat = 45

    private var isAccessibilitySize: Bool { dynamicTypeSize.isAccessibilitySize }
    private var animation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.3, dampingFraction: 0.8)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            fieldRow
            if isTyping {
                typingRow
            } else {
                row("Style") { styleTiles }
                row("Color") { swatches }
                row("Place") { placement }
                row("Motion") { animationChips }
                if !model.isPro { watermarkNotice }
            }
        }
        .animation(animation, value: isTyping)
    }

    // MARK: Rows

    /// A labeled row: the label on the left, or above at accessibility sizes.
    @ViewBuilder
    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        if isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.footnote.weight(.semibold)).foregroundStyle(Color.muted)
                    .accessibilityAddTraits(.isHeader)
                content()
            }
        } else {
            HStack(spacing: 8) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.muted)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(width: max(52, labelRoom), alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                content()
            }
        }
    }

    // MARK: Field

    private var fieldRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 0) {
                CaptionTextView(model: model, text: model.textDraft, isFocused: $isTyping)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("caption-field")
                VStack(alignment: .trailing, spacing: 0) {
                    if showsCounter {
                        counter
                    }
                    removeButton
                }
            }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.lift))
            if let message = model.overLimitMessage {
                Text(message)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Self.warning)
                    .accessibilityIdentifier("over-limit-message")
            } else if let hint = model.hint {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(Color.muted)
            }
        }
    }

    /// Red enough to read as a warning on the dark bar (contrast above 4.5:1).
    private static let warning = Color(hex: 0xFF8A80)

    /// "24/80", from 60 characters on and always at accessibility sizes.
    private var showsCounter: Bool { model.characterCount >= 60 || isAccessibilitySize }

    private var counter: some View {
        Text("\(model.characterCount)/\(TextLimits.maxGraphemes)")
            .font(.caption.monospacedDigit().weight(.semibold))
            .foregroundStyle(model.isOverLimit || model.characterCount > TextLimits.maxGraphemes ? Self.warning : .secondary)
            .padding(.top, 10)
            .padding(.trailing, 12)
            .accessibilityLabel("\(model.characterCount) of \(TextLimits.maxGraphemes) characters")
            .accessibilityIdentifier("counter")
    }

    /// ⊗: clears the text at once. The field's undo restores it.
    @ViewBuilder
    private var removeButton: some View {
        if !model.textDraft.isEmpty {
            Button {
                withAnimation(animation) { model.removeText() }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Color.muted)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove text")
        }
    }

    // MARK: Typing mode

    /// The compact row while typing: the six styles at 44 pt, and the key that closes the keyboard.
    private var typingRow: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(TextStylePreset.all, id: \.id) { preset in
                        styleTile(preset, side: 44, showsName: false)
                    }
                }
                .padding(.vertical, 1)
            }
            .fixedSize(horizontal: false, vertical: true)
            // The 44 pt target belongs to the button itself (a frame around it doesn't grow its accessibility frame).
            Button { isTyping = false } label: {
                Text("Done").font(.body.weight(.semibold)).frame(minWidth: 44, minHeight: 30)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.roundedRectangle(radius: Radius.control))
            .tint(Color.brass)
            .accessibilityLabel("Done typing")
        }
    }

    // MARK: Styles

    private var styleTiles: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(TextStylePreset.all, id: \.id) { preset in
                    styleTile(preset, side: 64, showsName: true)
                }
            }
            .padding(.vertical, 2)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// One style: "Aa" drawn by `TextLayerRenderer` in the current color, with the style's name.
    /// A style the text doesn't fit is dimmed, says "Too long" and can't be picked.
    private func styleTile(_ preset: TextStylePreset, side: CGFloat, showsName: Bool) -> some View {
        let isSelected = model.isSelected(style: preset.id)
        let fits = model.canSelect(style: preset.id)
        return Button {
            withAnimation(animation) { model.select(style: preset.id) }
        } label: {
            VStack(spacing: 4) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(white: 0.28))
                    if let image = model.tileImage(for: preset.id, side: side, scale: displayScale) {
                        Image(decorative: image, scale: displayScale)
                            .resizable()
                            .scaledToFit()
                    }
                }
                .frame(width: side, height: side)
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.brass, lineWidth: isSelected ? 2 : 0)
                }
                .opacity(fits ? 1 : 0.35)
                if showsName {
                    Text(fits ? preset.name : "Too long")
                        .font(.caption2)
                        .foregroundStyle(fits ? Color.primary : Color.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .frame(minWidth: max(side, 44), minHeight: max(side, 44))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!fits)
        .accessibilityLabel(fits ? "\(preset.name) style" : "\(preset.name) style, too long for this text")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: Colors

    /// The swatches: 32 pt dots in 44 × 44 hit areas. All eight fit side by side where there is
    /// room (a 393 pt screen, no label column); otherwise the row scrolls.
    private var swatches: some View {
        ViewThatFits(in: .horizontal) {
            swatchStack
            ScrollView(.horizontal, showsIndicators: false) { swatchStack }
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var swatchStack: some View {
        HStack(spacing: 0) {
            ForEach(model.swatchColors, id: \.hex) { swatch in
                let isSelected = model.color == swatch.hex
                Button {
                    withAnimation(animation) { model.select(color: swatch.hex) }
                } label: {
                    Circle()
                        .fill(Color(hex: swatch.hex.rgb))
                        .frame(width: 32, height: 32)
                        // Ink and White stay visible on the bar.
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1))
                        .padding(3)
                        .overlay(Circle().strokeBorder(Color.brass, lineWidth: isSelected ? 2 : 0))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(swatch.name)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    // MARK: Position and motion

    /// Top / Middle / Bottom, and a line saying the text can also be dragged and pinched on the
    /// video, with Reset once it has been.
    private var placement: some View {
        VStack(alignment: .leading, spacing: 4) {
            positionPicker
            if model.canPlaceText {
                HStack(spacing: 8) {
                    Text(model.hasFreePlacement ? "Placed by hand" : "Drag the text on the video to move it. Pinch to resize.")
                        .font(.footnote)
                        .foregroundStyle(Color.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if model.hasFreePlacement {
                        Button {
                            withAnimation(animation) { model.resetPlacement() }
                            onPositionPicked()
                        } label: {
                            Text("Reset").font(.footnote.weight(.semibold)).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }
                        .accessibilityHint("Puts the text back at its position and size")
                    }
                }
            }
        }
    }

    /// No segment is selected once the text has been dragged somewhere of its own.
    private var positionPicker: some View {
        Picker("Position", selection: Binding<TextPosition?>(
            get: { model.anchor == nil ? model.position : nil },
            set: { value in
                guard let value else { return }
                withAnimation(animation) { model.select(position: value) }
                onPositionPicked()
            }
        )) {
            ForEach(TextPosition.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
        }
        .pickerStyle(.segmented)
        .controlSize(.large)
        .frame(minHeight: 44)
    }

    private var animationChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(TextAnimationID.all, id: \.rawValue) { id in
                    let isSelected = model.isSelected(animation: id)
                    Button {
                        withAnimation(animation) { model.select(animation: id) }
                        onAnimationPicked()
                    } label: {
                        Text(id.title)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16)
                            .frame(minWidth: 44, minHeight: 44)
                            .foregroundStyle(isSelected ? Color.onBrand : Color.primary)
                            .background(isSelected ? Color.brandFill : Color.lift, in: .rect(cornerRadius: Radius.control))
                            .contentShape(.rect(cornerRadius: Radius.control))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(id.title) animation")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var watermarkNotice: some View {
        Label("Free plan: your video includes the TrendFrame watermark.", systemImage: "info.circle")
            .font(.footnote)
            .foregroundStyle(Color.muted)
            .labelStyle(.titleAndIcon)
    }
}
