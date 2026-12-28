import SwiftUI

/// The words a scene sets in the video: the cover's word, or the print's caption.
struct HeadlineField: View {
    let prompt: String
    let limit: Int
    @Binding var headline: String

    @FocusState private var isFocused: Bool

    private var text: Binding<String> {
        Binding { headline } set: { headline = String($0.prefix(limit)) }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "textformat")
                .foregroundStyle(Color.muted)
                .accessibilityHidden(true)
            TextField(prompt, text: text)
                .font(.body.weight(.medium))
                .focused($isFocused)
                .submitLabel(.done)
                .autocorrectionDisabled()
                .accessibilityLabel(prompt)
            if isFocused, !headline.isEmpty {
                Button { headline = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.muted)
                        .frame(width: 44, height: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, isFocused ? 0 : 14)
        .frame(minHeight: 48)
        .background(Color.lift, in: .rect(cornerRadius: Radius.control))
        .contentShape(.rect(cornerRadius: Radius.control))
        .onTapGesture { isFocused = true }
    }
}
