import SwiftUI

/// LineCut's two finishing touches, each on or off.
struct FilmPills: View {
    @Binding var grain: Bool
    @Binding var light: Bool

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { pills }
            VStack(spacing: 10) { pills }
        }
    }

    @ViewBuilder private var pills: some View {
        pill("Grain", "circle.dotted", $grain, hint: "Fine film grain over the picture")
        pill("Light", "sun.max", $light, hint: "A warm light at the edge")
    }

    private func pill(_ title: String, _ symbol: String, _ isOn: Binding<Bool>, hint: String) -> some View {
        Button { isOn.wrappedValue.toggle() } label: {
            Label(title, systemImage: isOn.wrappedValue ? "checkmark" : symbol)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .foregroundStyle(isOn.wrappedValue ? Color.onBrand : Color.ink)
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(isOn.wrappedValue ? Color.brandFill : Color.lift, in: .rect(cornerRadius: Radius.control))
                .contentShape(.rect(cornerRadius: Radius.control))
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel(title)
        .accessibilityHint(hint)
        .accessibilityAddTraits(isOn.wrappedValue ? .isSelected : [])
    }
}
