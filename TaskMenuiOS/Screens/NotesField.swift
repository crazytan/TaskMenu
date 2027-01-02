import SwiftUI
import UIKit

/// The notes as typed, with format buttons above the keyboard. UIKit, because
/// SwiftUI's fields tell the selection only from iOS 18 on.
struct NotesField: UIViewRepresentable {
    @Binding var text: String
    let formatsMarkdown: Bool
    /// Set to start typing at the end of the notes; back to false once done.
    @Binding var takesFocus: Bool
    /// The typing starts.
    var began: () -> Void = {}
    /// The keyboard went elsewhere.
    var ended: () -> Void = {}

    func makeUIView(context: Context) -> NotesTextView {
        let view = NotesTextView()
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: NotesTextView, context: Context) {
        view.onChange = { text = $0 }
        view.onBegin = began
        view.onEnd = ended
        view.formatsMarkdown = formatsMarkdown
        if view.text != text { view.show(text) }
        view.onFocus = takesFocus ? { takesFocus = false } : nil
        view.focusIfAsked()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: NotesTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        // Three lines at least, so there is something to tap.
        return CGSize(width: width, height: max(height, 3 * (uiView.font?.lineHeight ?? 0)).rounded(.up))
    }
}

final class NotesTextView: UITextView, UITextViewDelegate {
    var onChange: (String) -> Void = { _ in }
    var onBegin: () -> Void = {}
    var onEnd: () -> Void = {}
    /// Set while the view should take the focus as soon as it is on screen.
    var onFocus: (() -> Void)?
    /// Opens a tapped address. Tests replace it to record URLs.
    var onOpenLink: (URL) -> Void = { UIApplication.shared.open($0) }
    var formatsMarkdown = false {
        didSet {
            guard formatsMarkdown != oldValue else { return }
            inputAccessoryView = formatsMarkdown ? formatBar : nil
            // "---" is a line and quotes belong to code.
            smartDashesType = formatsMarkdown ? .no : .default
            smartQuotesType = formatsMarkdown ? .no : .default
            reloadInputViews()
            markLinks()
        }
    }

    private let placeholder = UILabel()
    private lazy var formatBar = makeFormatBar()
    private var lineButtons: [(prefix: MarkdownLinePrefix, button: UIButton)] = []

    init() {
        super.init(frame: .zero, textContainer: nil)
        delegate = self
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        font = .preferredFont(forTextStyle: .body)
        adjustsFontForContentSizeCategory = true
        accessibilityLabel = "Notes"

        placeholder.text = "Notes"
        placeholder.font = font
        placeholder.adjustsFontForContentSizeCategory = true
        placeholder.textColor = .placeholderText
        placeholder.isAccessibilityElement = false
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        addSubview(placeholder)
        NSLayoutConstraint.activate([
            placeholder.topAnchor.constraint(equalTo: topAnchor),
            placeholder.leadingAnchor.constraint(equalTo: leadingAnchor)
        ])
        let linkTap = UITapGestureRecognizer(target: self, action: #selector(openTappedLink))
        linkTap.delegate = linkTapDelegate
        linkTapDelegate.hasLink = { [weak self] in self?.link(at: $0) != nil }
        addGestureRecognizer(linkTap)
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrollToCursor), name: UIResponder.keyboardDidShowNotification, object: nil
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Shows text that was not typed here.
    func show(_ text: String) {
        let cursor = selectedRange
        self.text = text
        let length = (text as NSString).length
        selectedRange = NSRange(location: min(cursor.location, length), length: 0)
        placeholder.isHidden = !text.isEmpty
        markLinks()
        invalidateIntrinsicContentSize()
    }

    // MARK: - Links

    private let linkTapDelegate = LinkTapDelegate()

    /// Plain notes show their addresses as links until the typing starts;
    /// Markdown notes have View for that.
    private var showsLinks: Bool { !formatsMarkdown && !isFirstResponder }

    private func markLinks() {
        let whole = NSRange(location: 0, length: textStorage.length)
        textStorage.beginEditing()
        textStorage.removeAttribute(.underlineStyle, range: whole)
        textStorage.addAttribute(.foregroundColor, value: UIColor.label, range: whole)
        if showsLinks {
            for link in taskTextLinks(in: text) {
                textStorage.addAttributes(
                    [.foregroundColor: UIColor.tintColor, .underlineStyle: NSUnderlineStyle.single.rawValue],
                    range: link.range
                )
            }
        }
        textStorage.endEditing()
        // What is typed next is no part of a link.
        typingAttributes = [.font: font ?? .preferredFont(forTextStyle: .body), .foregroundColor: UIColor.label]
        accessibilityCustomActions = showsLinks ? TaskLinks.addresses(in: text).map { address in
            UIAccessibilityCustomAction(name: "Open \(address.text)") { [weak self] _ in
                self?.onOpenLink(address.url)
                return true
            }
        } : nil
    }

    /// The address drawn at `point`; none while typing, when a tap places the
    /// cursor.
    func link(at point: CGPoint) -> URL? {
        guard showsLinks else { return nil }
        return taskTextLinks(in: text).first { link in
            guard let start = position(from: beginningOfDocument, offset: link.range.location),
                  let end = position(from: start, offset: link.range.length),
                  let range = textRange(from: start, to: end)
            else { return false }
            return selectionRects(for: range).contains { $0.rect.contains(point) }
        }?.url
    }

    @objc private func openTappedLink(_ tap: UITapGestureRecognizer) {
        if let url = link(at: tap.location(in: self)) { onOpenLink(url) }
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        markLinks()
        onBegin()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        markLinks()
        onEnd()
    }

    func focusIfAsked() {
        guard let onFocus, window != nil else { return }
        self.onFocus = nil
        // Not while SwiftUI is updating its views.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            becomeFirstResponder()
            selectedRange = NSRange(location: (text as NSString).length, length: 0)
            onFocus()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        focusIfAsked()
    }

    // MARK: - Editing

    /// What the line just started by Return begins with, until it is added.
    private var listMark: String?

    func textViewDidChange(_ textView: UITextView) {
        if let mark = listMark {
            listMark = nil
            insertText(mark)
        }
        placeholder.isHidden = !text.isEmpty
        invalidateIntrinsicContentSize()
        onChange(text)
        markLineButtons()
        // Once SwiftUI has given the field its new height.
        DispatchQueue.main.async { [weak self] in self?.scrollToCursor() }
    }

    /// The field does not scroll itself: the form around it does.
    @objc private func scrollToCursor() {
        guard isFirstResponder, let cursor = selectedTextRange?.end else { return }
        var view = superview
        while let current = view, !(current is UIScrollView) { view = current.superview }
        guard let form = view as? UIScrollView else { return }
        form.layoutIfNeeded()
        form.scrollRectToVisible(convert(caretRect(for: cursor).insetBy(dx: 0, dy: -12), to: form), animated: false)
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        markLineButtons()
        // Arrow keys can move the cursor off the screen.
        if selectedRange.length == 0 { DispatchQueue.main.async { [weak self] in self?.scrollToCursor() } }
    }

    /// Return in a list starts the next item, or ends the list on an empty one.
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText: String) -> Bool {
        listMark = nil
        // While Japanese or Chinese is composed, Return confirms it.
        guard formatsMarkdown, replacementText == "\n", markedTextRange == nil,
              let edit = MarkdownEditing.continueList(in: text, selection: range)
        else { return true }
        if edit.range == range, edit.replacement.hasPrefix("\n") {
            // The keyboard adds the new line itself, `textViewDidChange` the
            // rest. When the field added both, words typed fast after it were
            // lost: the keyboard didn't know that a line had started.
            listMark = String(edit.replacement.dropFirst())
            return true
        }
        apply(edit)
        return false
    }

    func applyFormat(_ format: TaskDetailNotesFormat) {
        unmarkText()
        apply(MarkdownEditing.edit(for: format, in: text, selection: selectedRange))
    }

    /// Changes the text as typing would, so it can be undone.
    private func apply(_ edit: MarkdownTextEdit) {
        guard let start = position(from: beginningOfDocument, offset: edit.range.location),
              let end = position(from: start, offset: edit.range.length),
              let range = textRange(from: start, to: end)
        else { return }
        replace(range, withText: edit.replacement)
        selectedRange = edit.selection
        textViewDidChange(self)
    }

    // MARK: - Format buttons

    /// A capsule with every button in it, however narrow the screen is.
    private func makeFormatBar() -> UIView {
        func button(_ title: String, _ symbol: String, _ format: TaskDetailNotesFormat) -> UIButton {
            let button = barButton(title, image: UIImage(systemName: symbol))
            button.addAction(action(title, format), for: .primaryActionTriggered)
            if case .line(let prefix) = format { lineButtons.append((prefix, button)) }
            return button
        }
        let more = barButton("More formatting", image: UIImage(systemName: "ellipsis"))
        more.menu = UIMenu(children: [
            action("Numbered List", .line(.numbered)),
            action("Quote", .line(.quote)),
            action("Code", .code),
            action("Strikethrough", .strikethrough)
        ])
        more.showsMenuAsPrimaryAction = true
        let buttons = UIStackView(arrangedSubviews: [
            button("Bold", "bold", .bold),
            button("Italic", "italic", .italic),
            button("Heading", "textformat.size", .line(.heading)),
            button("Bullet List", "list.bullet", .line(.bullet)),
            button("Checklist", "checklist", .line(.checklist)),
            button("Link", "link", .link),
            more
        ])
        buttons.distribution = .fillEqually
        buttons.isLayoutMarginsRelativeArrangement = true
        buttons.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8)
        buttons.backgroundColor = .tertiarySystemBackground
        buttons.layer.cornerRadius = 22
        buttons.layer.shadowOpacity = 0.18
        buttons.layer.shadowRadius = 10
        buttons.layer.shadowOffset = CGSize(width: 0, height: 3)

        let bar = UIInputView(frame: CGRect(x: 0, y: 0, width: 320, height: 56), inputViewStyle: .default)
        // Taller with a hardware keyboard, where it sits above the home indicator.
        bar.allowsSelfSizing = true
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.addInteraction(UILargeContentViewerInteraction())
        bar.addSubview(buttons)
        buttons.translatesAutoresizingMaskIntoConstraints = false
        let fullWidth = buttons.widthAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.widthAnchor, constant: -20)
        fullWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            fullWidth,
            buttons.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
            buttons.centerXAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.centerXAnchor),
            buttons.heightAnchor.constraint(equalToConstant: 44),
            buttons.topAnchor.constraint(equalTo: bar.topAnchor, constant: 4),
            buttons.bottomAnchor.constraint(equalTo: bar.safeAreaLayoutGuide.bottomAnchor, constant: -8)
        ])
        return bar
    }

    private func barButton(_ title: String, image: UIImage?) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = image
        configuration.baseForegroundColor = .label
        configuration.contentInsets = .zero
        let button = UIButton(configuration: configuration)
        button.accessibilityLabel = title
        // The bar keeps its size; at large text sizes a long press shows the button big.
        button.maximumContentSizeCategory = .extraExtraLarge
        button.showsLargeContentViewer = true
        button.largeContentTitle = title
        button.largeContentImage = image
        return button
    }

    private func action(_ title: String, _ format: TaskDetailNotesFormat) -> UIAction {
        UIAction(title: title) { [weak self] _ in self?.applyFormat(format) }
    }

    /// The button of the kind of line the cursor is in looks pressed.
    private func markLineButtons() {
        guard formatsMarkdown else { return }
        let cursor = selectedRange.location
        let kind = MarkdownNotesParser.lines(in: text).last {
            $0.range.location <= cursor && cursor <= NSMaxRange($0.range)
        }?.kind
        for (prefix, button) in lineButtons {
            button.isSelected = switch (prefix, kind) {
            case (.heading, .heading), (.bullet, .bullet), (.checklist, .task): true
            default: false
            }
        }
    }

    // MARK: - Keyboard shortcuts

    override var keyCommands: [UIKeyCommand]? {
        guard formatsMarkdown else { return super.keyCommands }
        let commands = [
            UIKeyCommand(title: "Bold", action: #selector(makeBold), input: "b", modifierFlags: .command),
            UIKeyCommand(title: "Italic", action: #selector(makeItalic), input: "i", modifierFlags: .command),
            UIKeyCommand(title: "Link", action: #selector(makeLink), input: "k", modifierFlags: .command),
            UIKeyCommand(
                title: "Strikethrough", action: #selector(strikeThrough), input: "x", modifierFlags: [.command, .shift]
            )
        ]
        commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
        return commands + (super.keyCommands ?? [])
    }

    @objc private func makeBold() { applyFormat(.bold) }
    @objc private func makeItalic() { applyFormat(.italic) }
    @objc private func makeLink() { applyFormat(.link) }
    @objc private func strikeThrough() { applyFormat(.strikethrough) }
}

/// Lets the tap on a link go first; every other touch belongs to the text
/// view, whose own recognizers place the cursor. Not the view itself, which
/// already is the delegate of recognizers UIKit gave it.
@MainActor
private final class LinkTapDelegate: NSObject, UIGestureRecognizerDelegate {
    var hasLink: (CGPoint) -> Bool = { _ in false }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        hasLink(touch.location(in: recognizer.view))
    }

    func gestureRecognizer(
        _ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
    ) -> Bool {
        // The form's scrolling goes on as usual.
        other.view === recognizer.view
    }
}
