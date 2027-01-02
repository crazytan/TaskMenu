import AppKit

/// The task editor's title field (#33). It wraps instead of scrolling
/// sideways: one line for a short title, growing a line at a time as the
/// text wraps (while typing too), up to `maximumLines`, past which it scrolls
/// inside itself. Titles stay one paragraph, as in Google Tasks: a pasted
/// line break becomes a space, and the editor saves on Return.
@MainActor
final class TaskTitleField: NSTextField {
    /// Most lines the field grows to before it scrolls inside itself.
    var maximumLines = 3 {
        didSet { invalidateIntrinsicContentSize() }
    }

    /// A completed task's title, grey and crossed out like its row.
    var isCrossedOut = false {
        didSet { if isCrossedOut || oldValue { showCrossedOut() } }
    }

    /// The width the height was last measured at.
    private var measuredWidth: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureWrapping()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureWrapping()
    }

    private func configureWrapping() {
        usesSingleLineMode = false
        lineBreakMode = .byWordWrapping
        cell?.wraps = true
        cell?.isScrollable = false
        // Not editing, a title past the cap ends in an ellipsis.
        cell?.truncatesLastVisibleLine = true
    }

    /// Line breaks become spaces, one for one, so a selection keeps its place.
    static func singleParagraph(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            scalars.append(CharacterSet.newlines.contains(scalar) ? " " : scalar)
        }
        return String(scalars)
    }

    override var intrinsicContentSize: NSSize {
        let width = bounds.width
        guard width > 0 else { return super.intrinsicContentSize }
        let text = currentText
        let oneLine = fittingHeight(of: "X", width: width)
        let lineHeight = fittingHeight(of: "X\nX", width: width) - oneLine
        let wanted = text.isEmpty ? oneLine : fittingHeight(of: text, width: width)
        let cap = oneLine + CGFloat(max(maximumLines, 1) - 1) * lineHeight
        return NSSize(width: NSView.noIntrinsicMetric, height: max(oneLine, min(wanted, cap)).rounded(.up))
    }

    override func layout() {
        super.layout()
        // Wrapping depends on the width the stack gives the field.
        if abs(bounds.width - measuredWidth) > 0.5 {
            measuredWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
    }

    override func textDidChange(_ notification: Notification) {
        if let editor = currentEditor() as? NSTextView {
            let flattened = Self.singleParagraph(editor.string)
            if flattened != editor.string {
                let selection = editor.selectedRanges
                editor.string = flattened
                editor.selectedRanges = selection
            }
        }
        if isCrossedOut { showCrossedOut() }
        super.textDidChange(notification)
        invalidateIntrinsicContentSize()
        // Typing keeps the caret in view past the cap on its own; text
        // inserted another way (dictation, accessibility) does not.
        DispatchQueue.main.async { [weak self] in
            guard let editor = self?.currentEditor() as? NSTextView else { return }
            editor.scrollRangeToVisible(editor.selectedRange())
        }
    }

    override var stringValue: String {
        didSet {
            invalidateIntrinsicContentSize()
            if isCrossedOut { showCrossedOut() }
        }
    }

    override var font: NSFont? {
        didSet { if isCrossedOut { showCrossedOut() } }
    }

    override func becomeFirstResponder() -> Bool {
        let accepts = super.becomeFirstResponder()
        if accepts, isCrossedOut { showCrossedOut() }
        return accepts
    }

    override func textDidEndEditing(_ notification: Notification) {
        if let editor = notification.object as? NSTextView {
            // The window's text fields share this editor.
            editor.typingAttributes[.strikethroughStyle] = nil
        }
        super.textDidEndEditing(notification)
        if isCrossedOut { showCrossedOut() }
    }

    private func showCrossedOut() {
        let color: NSColor = isCrossedOut ? .secondaryLabelColor : .labelColor
        if let editor = currentEditor() as? NSTextView {
            let all = NSRange(location: 0, length: (editor.string as NSString).length)
            editor.textStorage?.removeAttribute(.strikethroughStyle, range: all)
            editor.textStorage?.addAttribute(.foregroundColor, value: color, range: all)
            editor.typingAttributes[.foregroundColor] = color
            editor.typingAttributes[.strikethroughStyle] = nil
            if isCrossedOut {
                let line = NSUnderlineStyle.single.rawValue
                editor.textStorage?.addAttribute(.strikethroughStyle, value: line, range: all)
                editor.typingAttributes[.strikethroughStyle] = line
            }
            return
        }
        textColor = color
        let text = stringValue
        guard isCrossedOut else {
            cell?.stringValue = text
            needsDisplay = true
            return
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        cell?.attributedStringValue = NSAttributedString(string: text, attributes: [
            .font: font ?? .systemFont(ofSize: NSFont.systemFontSize),
            .foregroundColor: color,
            .strikethroughStyle: NSUnderlineStyle.single.rawValue,
            .paragraphStyle: paragraph
        ])
        needsDisplay = true
    }

    /// The text as typed so far, while editing.
    private var currentText: String {
        (currentEditor() as? NSTextView)?.string ?? stringValue
    }

    /// The field's full height for `text` at `width`, bezel included,
    /// measured on a copy of the cell so the field itself never changes.
    private func fittingHeight(of text: String, width: CGFloat) -> CGFloat {
        guard let measuring = cell?.copy() as? NSTextFieldCell else {
            return super.intrinsicContentSize.height
        }
        measuring.wraps = true
        measuring.isScrollable = false
        measuring.stringValue = text
        let bounds = NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)
        return measuring.cellSize(forBounds: bounds).height
    }
}
