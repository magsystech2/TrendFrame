import SwiftUI
import UIKit

/// The editor's text field: a `UITextView` wrapper (spec §9.2).
///
/// **Why UIKit.** SwiftUI's `TextField` on iOS 17 doesn't expose `markedTextRange`, which
/// IME-safe limits need. While a Japanese, Chinese or Korean keyboard holds marked text (the
/// kana or pinyin still to be turned into characters), nothing is enforced and nothing is
/// rewritten: the model only hears about the text once the composition commits.
///
/// **The limits** are the model's (`shouldAccept`, `acceptablePrefix`):
/// - one keystroke that doesn't fit the caps and the current style is ignored;
/// - a paste or an autocorrect replacement is trimmed to the longest prefix that fits, which this
///   view inserts itself;
/// - either way the model announces "That's all that fits in this style".
/// Deleting is always allowed, so over-limit text can always be shortened.
///
/// It grows to 3 lines and then scrolls. `text` is the model's committed text: passing it in
/// is what makes SwiftUI update the field when the model clears it (⊗) without a keystroke.
struct CaptionTextView: UIViewRepresentable {
    let model: FinishEditorModel
    /// The model's committed text (`model.textDraft`).
    let text: String
    @Binding var isFocused: Bool

    /// Body text, in the field's own insets.
    private static let insets = UIEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
    private static let maxVisibleLines: CGFloat = 3

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textColor = .white
        view.tintColor = UIColor(Color.brandOnDark)
        view.keyboardAppearance = .dark
        view.autocorrectionType = .default
        view.textContainerInset = Self.insets
        view.textContainer.lineFragmentPadding = 0
        // Grows to 3 lines, then scrolls inside the field.
        view.isScrollEnabled = true
        view.showsVerticalScrollIndicator = false
        view.text = text
        view.accessibilityLabel = "Text on video"
        view.accessibilityHint = "Up to 80 characters, 3 lines."
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        // The placeholder: a label over the field, hidden while it holds text.
        let placeholder = UILabel()
        placeholder.text = "Add text…"
        placeholder.font = .preferredFont(forTextStyle: .body)
        placeholder.adjustsFontForContentSizeCategory = true
        placeholder.textColor = UIColor.white.withAlphaComponent(0.55)
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        placeholder.isAccessibilityElement = false
        placeholder.isUserInteractionEnabled = false
        view.addSubview(placeholder)
        NSLayoutConstraint.activate([
            placeholder.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Self.insets.left),
            placeholder.topAnchor.constraint(equalTo: view.topAnchor, constant: Self.insets.top),
        ])
        placeholder.isHidden = !text.isEmpty
        context.coordinator.placeholder = placeholder
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        // The model's text replaces the field's only when they differ and no IME composition is
        // in progress. It goes through `replace`, so the field's own undo brings it back.
        if view.markedTextRange == nil, view.text != text {
            coordinator.replace(NSRange(location: 0, length: (view.text as NSString).length), with: text, in: view)
        }
        coordinator.updatePlaceholder(in: view)
        // Focus follows the binding (the typing mode's Done key resigns it).
        if isFocused, !view.isFirstResponder {
            DispatchQueue.main.async { view.becomeFirstResponder() }
        } else if !isFocused, view.isFirstResponder {
            DispatchQueue.main.async { view.resignFirstResponder() }
        }
    }

    /// One to three lines of body text, then it scrolls. At least 44 pt.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? 280
        let lineHeight = uiView.font?.lineHeight ?? 20
        let chrome = Self.insets.top + Self.insets.bottom
        let content = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let height = min(max(content, lineHeight + chrome, 44), lineHeight * Self.maxVisibleLines + chrome)
        return CGSize(width: width, height: height)
    }

    // MARK: - Delegate

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: CaptionTextView
        weak var placeholder: UILabel?
        /// True while this view itself edits the text, so its own edits don't ask the model again.
        private var isApplying = false

        init(_ parent: CaptionTextView) { self.parent = parent }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText replacement: String) -> Bool {
            if isApplying { return true }
            // Never interfere with a composition in progress.
            if textView.markedTextRange != nil { return true }
            // Deleting is always fine, so over-limit text can be cut down.
            if replacement.isEmpty { return true }
            let current = textView.text ?? ""
            let model = parent.model
            if replacement.count == 1 {
                // One keystroke (a newline included): in only if it fits.
                let proposed = (current as NSString).replacingCharacters(in: range, with: replacement)
                if model.shouldAccept(proposed) { return true }
                model.announceLimitReached()
                return false
            }
            // A paste or an autocorrect replacement: as much of it as fits.
            let allowed = model.acceptablePrefix(of: replacement, replacing: range, in: current)
            if allowed == replacement { return true }
            model.announceLimitReached()
            if !allowed.isEmpty || range.length > 0 {
                replace(range, with: allowed, in: textView)
                textView.selectedRange = NSRange(location: range.location + (allowed as NSString).length, length: 0)
            }
            return false
        }

        func textViewDidChange(_ textView: UITextView) {
            updatePlaceholder(in: textView)
            // Marked text is not ours to read yet; the commit fires this again.
            guard textView.markedTextRange == nil, !isApplying else { return }
            parent.model.setText(textView.text ?? "")
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            if !parent.isFocused { parent.isFocused = true }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if parent.isFocused { parent.isFocused = false }
            // Whatever is left in the field is committed text now.
            if textView.markedTextRange == nil { parent.model.setText(textView.text ?? "") }
        }

        /// Replaces `range` through the text input, so it lands on the field's undo stack.
        func replace(_ range: NSRange, with string: String, in textView: UITextView) {
            isApplying = true
            defer { isApplying = false }
            if let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
               let end = textView.position(from: start, offset: range.length),
               let textRange = textView.textRange(from: start, to: end) {
                textView.replace(textRange, withText: string)
            } else {
                textView.text = (textView.text as NSString).replacingCharacters(in: range, with: string)
            }
            updatePlaceholder(in: textView)
            parent.model.setText(textView.text ?? "")
        }

        func updatePlaceholder(in textView: UITextView) {
            placeholder?.isHidden = !(textView.text ?? "").isEmpty || textView.markedTextRange != nil
        }
    }
}
