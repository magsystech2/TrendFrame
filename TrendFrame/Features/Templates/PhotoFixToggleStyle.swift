import SwiftUI

/// The look of the Restore and Colorize toggles, shared by the Photo card and the Compare sheet
/// (addendum §D.3 #3 and #4, ux.md §2.1 and §10).
///
/// They are real `Toggle`s: a custom style drops the system's toggle semantics, so this one puts
/// them back with the `.isToggle` trait and an On, Off or "working" value.
///
/// - **Off:** `secondarySystemFill` with a `.primary` label and the fix's symbol, the same fill
///   as the Look chips.
/// - **On:** a tinted fill (`brandFill` at 18%), a brand-colored label and a leading checkmark.
/// - **Working:** the tinted fill with a small `ProgressView` where the checkmark is.
///
/// Solid pink stays reserved for Generate and the selected Look ring. The label colors are chosen
/// for 4.5:1 or more on the tint in both appearances (`PhotoFixColors`).
struct PhotoFixToggleStyle: ToggleStyle {
    let fix: PhotoSession.Fix
    /// The step running for this fix, if any: the spinner, and the value VoiceOver reads.
    var working: PhotoSession.Activity?
    /// Stack the chips at full width (accessibility text sizes).
    var fillsWidth = false

    func makeBody(configuration: Configuration) -> some View {
        PhotoFixToggleButton(isOn: configuration.$isOn, label: configuration.label, fix: fix,
                             working: working, fillsWidth: fillsWidth)
    }
}

/// Label colors on the On tint. Light: brand rose 800 on `brandFill` 18% over the card's
/// `secondarySystemBackground` (#F2F2F7) is 5.4:1 (and 6.0:1 on white). Dark: a light rose on the
/// same tint over #1C1C1E is 6.9:1 (5.8:1 over the lightest dark surface, #2C2C2E). The photoui
/// test reads these two constants and checks the contrast.
enum PhotoFixColors {
    static let onLabelLightHex: UInt32 = 0x9F1239
    static let onLabelDarkHex: UInt32 = 0xFF8FA3
    /// The On fill's opacity: `Color.brandFill` at this opacity over the surface.
    static let onTint = 0.18

    static func onLabel(_ scheme: ColorScheme) -> Color {
        Color(hex: scheme == .dark ? onLabelDarkHex : onLabelLightHex)
    }
}

private struct PhotoFixToggleButton<Label: View>: View {
    @Binding var isOn: Bool
    let label: Label
    let fix: PhotoSession.Fix
    let working: PhotoSession.Activity?
    let fillsWidth: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let tinted = isOn || working != nil
        let tint = PhotoFixColors.onLabel(colorScheme)
        return Button {
            isOn.toggle()
        } label: {
            HStack(spacing: 6) {
                leading(tint: tint)
                    .frame(width: 20, height: 20)
                label
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: 44, alignment: fillsWidth ? .leading : .center)
            .foregroundStyle(tinted ? tint : Color.primary)
            .background(tinted ? Color.brandFill.opacity(PhotoFixColors.onTint) : Color(.secondarySystemFill), in: shape)
            .contentShape(shape)
        }
        .buttonStyle(PressableButtonStyle())
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: tinted)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(fix == .restore ? "Restore photo" : "Colorize photo")
        .accessibilityValue(working?.spokenValue ?? (isOn ? "On" : "Off"))
        .accessibilityHint(fix == .restore ? "Removes dust and scratches and fixes fading."
                                           : "Adds color with on-device AI. Colors are a guess.")
        .accessibilityAddTraits(.isToggle)
    }

    @ViewBuilder
    private func leading(tint: Color) -> some View {
        if working != nil {
            ProgressView().controlSize(.small).tint(tint)
        } else if isOn {
            Image(systemName: "checkmark").font(.subheadline.weight(.bold))
        } else {
            Image(systemName: fix == .restore ? "bandage" : "paintpalette").font(.subheadline.weight(.semibold))
        }
    }
}
