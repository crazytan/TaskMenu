import SwiftUI

/// The title of the row being typed in. UIKit, because SwiftUI's fields let
/// go of the keyboard for a moment at Return, and lose what is typed in it.
struct RowTitleField: UIViewRepresentable {
    @Binding var title: String
    var placeholder = ""
    /// Return: true when something was added and the next one can be typed.
    let submit: () -> Bool
    /// Return with nothing to add, or Escape.
    let close: () -> Void

    func makeUIView(context: Context) -> RowTitleFieldView {
        let view = RowTitleFieldView(text: title, placeholder: placeholder)
        view.setContentHuggingPriority(.required, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: RowTitleFieldView, context: Context) {
        view.onChange = { title = $0 }
        view.onReturn = submit
        view.onClose = close
        // Only what was not typed here, such as a change from Google: setting
        // the text upsets the keyboard.
        if view.field.text != title, view.field.markedTextRange == nil { view.show(title) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: RowTitleFieldView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        return CGSize(width: width, height: uiView.height(for: width))
    }

    /// From the top to the baseline of the first line. SwiftUI doesn't ask a
    /// text view for it.
    static var firstBaseline: CGFloat { UIFont.preferredFont(forTextStyle: .body).ascender }
}

/// Two fields in one place, taking turns: after Return the empty one gets the
/// keyboard. Emptying the same field instead leaves the keyboard with the old
/// words in mind, and it corrects the next ones wrongly.
final class RowTitleFieldView: UIView, UITextViewDelegate {
    var onChange: (String) -> Void = { _ in }
    var onReturn: () -> Bool = { false }
    var onClose: () -> Void = {}
    private(set) var field = UITextView()
    private var spare = UITextView()
    private let placeholder = UILabel()

    init(text: String, placeholder: String = "") {
        super.init(frame: .zero)
        for field in [field, spare] {
            field.font = .preferredFont(forTextStyle: .body)
            field.adjustsFontForContentSizeCategory = true
            field.backgroundColor = .clear
            field.isScrollEnabled = false
            field.textContainerInset = .zero
            field.textContainer.lineFragmentPadding = 0
            field.returnKeyType = .next
            field.delegate = self
            field.accessibilityLabel = "Title"
            addSubview(field)
        }
        field.text = text
        spare.isHidden = true
        self.placeholder.text = placeholder
        self.placeholder.font = .preferredFont(forTextStyle: .body)
        self.placeholder.adjustsFontForContentSizeCategory = true
        self.placeholder.textColor = .placeholderText
        self.placeholder.isAccessibilityElement = false
        self.placeholder.isHidden = !text.isEmpty
        addSubview(self.placeholder)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        field.frame = bounds
        spare.frame = bounds
        placeholder.frame = CGRect(origin: .zero, size: placeholder.intrinsicContentSize)
    }

    func height(for width: CGFloat) -> CGFloat {
        let height = field.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return max(height, field.font?.lineHeight ?? 0).rounded(.up)
    }

    /// Takes the keyboard as soon as it is on screen, with the cursor at the
    /// end.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        takeKeyboard(triesLeft: 20)
    }

    /// Far down a list the row is made before it is scrolled to, and the
    /// keyboard is refused until it shows, so this asks again for a second.
    private func takeKeyboard(triesLeft: Int) {
        guard window != nil else { return }
        if field.becomeFirstResponder() {
            moveCursorToEnd()
        } else if triesLeft > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.takeKeyboard(triesLeft: triesLeft - 1)
            }
        }
    }

    /// Shows text that was not typed here.
    func show(_ text: String) {
        field.text = text
        moveCursorToEnd()
        textChanged()
    }

    private func moveCursorToEnd() {
        field.selectedRange = NSRange(location: (field.text as NSString).length, length: 0)
    }

    private func textChanged() {
        placeholder.isHidden = !field.text.isEmpty
        invalidateIntrinsicContentSize()
    }

    func textViewDidChange(_ textView: UITextView) {
        guard textView === field else { return }
        // Pasted lines: a title is one.
        if textView.markedTextRange == nil, textView.text.contains(where: \.isNewline) {
            textView.text = textView.text.split(whereSeparator: \.isNewline).joined(separator: " ")
        }
        textChanged()
        onChange(textView.text)
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText: String) -> Bool {
        // While Japanese or Chinese is composed, Return confirms it.
        guard replacementText == "\n", textView.markedTextRange == nil else { return true }
        // With the correction the keyboard made at Return.
        onChange(textView.text)
        if onReturn() { swapFields() } else { onClose() }
        return false
    }

    private func swapFields() {
        // First: letting go of the keyboard, the old field can still take a
        // correction, which must not reach the next title.
        swap(&field, &spare)
        field.text = ""
        field.isHidden = false
        textChanged()
        let hasKeyboard = field.becomeFirstResponder()
        spare.isHidden = true
        if !hasKeyboard { takeKeyboard(triesLeft: 20) }
    }

    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escape))]
    }

    @objc private func escape() { onClose() }
}
