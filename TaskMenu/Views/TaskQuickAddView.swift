import AppKit

/// What the add field hands over when it adds a task.
struct TaskQuickAddDraft: Equatable {
    var title: String
    var notes: String?
    var dueDate: Date?
}

/// The quick choices of the add field's date menu.
enum TaskQuickAddDateChoice: CaseIterable {
    case today, tomorrow, nextWeek

    var title: String {
        switch self {
        case .today: "Today"
        case .tomorrow: "Tomorrow"
        case .nextWeek: "Next Week"
        }
    }

    func date(from now: Date = Date(), calendar: Calendar = .current) -> Date {
        let days = switch self {
        case .today: 0
        case .tomorrow: 1
        case .nextWeek: 7
        }
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: days, to: today) ?? today
    }
}

/// The field at the bottom of a list that adds a task. Once something is
/// typed it offers a scheduled date and notes.
@MainActor
final class TaskQuickAddView: NSView, NSTextViewDelegate {
    var onCommit: ((TaskQuickAddDraft) -> Void)?
    var onEscapeWithEmptyField: (() -> Void)?
    /// The view the calendar opens over: the whole list page, not this row.
    var calendarHost: (() -> NSView?)?

    private let container = NSView()
    private let field = TaskMenuTextField(placeholder: "")

    // Internal (read-only) so tests can press them and read them.
    let dateButton = TaskMenuActionButton(
        symbolName: "calendar",
        pointSize: 12,
        weight: .medium,
        accessibilityDescription: "Scheduled date"
    )
    /// The chosen date, in place of `dateButton`.
    let dateChip = TaskQuickAddDateChip()
    let notesButton = TaskMenuActionButton(
        symbolName: "text.alignleft",
        pointSize: 12,
        weight: .medium,
        accessibilityDescription: "Notes"
    )
    let notesTextView = TaskQuickAddNotesTextView(frame: .zero)
    private let notesScrollView = NSScrollView()
    private(set) var dueDate: Date?
    private(set) var calendarOverlay: TaskCalendarOverlay?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func render(listTitle: String) {
        field.placeholderString = "Add a task to \(listTitle)"
    }

    var placeholder: String { field.placeholderString ?? "" }
    var isFieldEnabled: Bool { field.isEnabled }

    /// Puts the caret after what is typed, so the next key doesn't replace
    /// it. A field that already has focus keeps its caret.
    func focusField() {
        DispatchQueue.main.async { [weak self] in
            guard let self, field.currentEditor() == nil else { return }
            focusFieldNow()
        }
    }

    private func focusFieldNow() {
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
    }

    // MARK: - Date

    /// Built separately from `popUpDateMenu(from:)` so tests can read it.
    func dateMenu(now: Date = Date()) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for choice in TaskQuickAddDateChoice.allCases {
            let date = choice.date(from: now)
            let item = ClosureMenuItem(title: choice.title) { [weak self] in
                self?.setDueDate(date)
                self?.focusField()
            }
            item.state = date == dueDate ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Pick a Date…") { [weak self] in
            self?.openCalendar()
        })
        return menu
    }

    private func popUpDateMenu(from anchor: NSView) {
        dateMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.height + 4), in: anchor)
    }

    func setDueDate(_ date: Date?) {
        dueDate = date
        refreshDateTitle()
        updateDetails()
    }

    /// Also called when the day changes: "Tomorrow" is then "Today".
    func refreshDateTitle() {
        dateChip.title = dueDate.map { DateFormatting.relativeString(from: $0) } ?? ""
    }

    func openCalendar() {
        guard calendarOverlay == nil, let host = calendarHost?() else { return }
        calendarOverlay = TaskCalendarOverlay(
            date: dueDate ?? Calendar.current.startOfDay(for: Date()),
            anchor: dueDate == nil ? dateButton : dateChip,
            host: host,
            opensAbove: true
        ) { [weak self] date in
            self?.setDueDate(Calendar.current.startOfDay(for: date))
        } onClose: { [weak self] in
            guard let self, calendarOverlay != nil else { return }
            calendarOverlay = nil
            focusField()
        }
    }

    /// For when the popover closes. The field takes the focus before the
    /// calendar goes: after a calendar removed with the focus, reopening would
    /// leave no field to type in.
    func closeCalendar() {
        let overlay = calendarOverlay
        calendarOverlay = nil
        if overlay != nil {
            focusFieldNow()
        }
        overlay?.close()
    }

    // MARK: - Notes

    var isShowingNotes: Bool { !notesScrollView.isHidden }

    /// Opens the notes, or goes to them. Closes them only while empty, so
    /// that nothing typed is ever out of sight.
    func toggleNotes() {
        if isShowingNotes, notesTextView.string.isEmpty {
            notesScrollView.isHidden = true
            focusField()
        } else {
            notesScrollView.isHidden = false
            window?.makeFirstResponder(notesTextView)
        }
    }

    private func setNotes(_ notes: String) {
        notesTextView.string = notes
        notesScrollView.isHidden = notes.isEmpty
    }

    func textDidChange(_ notification: Notification) {
        updateDetails()
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.cancelOperation(_:)),
             #selector(NSResponder.insertTab(_:)),
             #selector(NSResponder.insertBacktab(_:)):
            focusField()
            return true
        default:
            return false
        }
    }

    // MARK: - Draft

    /// Whether nothing is typed or chosen for the next task.
    var isEmpty: Bool {
        field.stringValue.isEmpty && dueDate == nil && notesTextView.string.isEmpty
    }

    /// Puts back a task Google refused, unless the next one is started.
    func restore(_ draft: TaskQuickAddDraft) {
        guard isEmpty else { return }
        field.stringValue = draft.title
        setNotes(draft.notes ?? "")
        setDueDate(draft.dueDate)
    }

    private func clear() {
        field.stringValue = ""
        setNotes("")
        setDueDate(nil)
    }

    private func commit() {
        let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        let notes = notesTextView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = TaskQuickAddDraft(title: title, notes: notes.isEmpty ? nil : notes, dueDate: dueDate)
        clear()
        onCommit?(draft)
        focusField()
    }

    private func handleEscape() {
        if isEmpty {
            onEscapeWithEmptyField?()
        } else {
            clear()
        }
    }

    private func updateDetails() {
        let isOffered = !isEmpty || isShowingNotes
        dateButton.isHidden = !isOffered || dueDate != nil
        dateChip.isHidden = dueDate == nil
        notesButton.isHidden = !isOffered
    }

    // MARK: - Setup

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBackgroundColors()
    }

    /// Layer colors are resolved CGColors; reapply them when the effective
    /// appearance changes so light/dark switches don't leave stale colors.
    private func applyBackgroundColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.28).cgColor
            container.layer?.borderColor = NSColor.separatorColor.cgColor
            container.layer?.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.62).cgColor
        }
    }

    private func setup() {
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true

        container.wantsLayer = true
        container.layer?.cornerRadius = 7
        container.layer?.borderWidth = 1
        container.translatesAutoresizingMaskIntoConstraints = false
        applyBackgroundColors()

        let plus = NSImageView(image: TaskMenuAppKit.symbol("plus", pointSize: 12, weight: .medium) ?? NSImage())
        plus.contentTintColor = .tertiaryLabelColor
        plus.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            plus.widthAnchor.constraint(equalToConstant: 12),
            plus.heightAnchor.constraint(equalToConstant: 12)
        ])
        configureField()
        configureDetails()

        let row = NSStackView(views: [plus, field, dateButton, dateChip, notesButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 7
        let column = NSStackView(views: [row, notesScrollView])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 5
        container.addSubview(column)
        TaskMenuAppKit.pin(
            column,
            to: container,
            insets: NSEdgeInsets(top: 5, left: 9, bottom: 5, right: 8)
        )
        NSLayoutConstraint.activate([
            row.widthAnchor.constraint(equalTo: column.widthAnchor),
            notesScrollView.widthAnchor.constraint(equalTo: column.widthAnchor)
        ])

        addSubview(container)
        TaskMenuAppKit.pin(
            container,
            to: self,
            insets: NSEdgeInsets(top: 9, left: 10, bottom: 9, right: 10)
        )
        updateDetails()
    }

    private func configureField() {
        field.font = .systemFont(ofSize: 13)
        field.setAccessibilityLabel("Add a task")
        field.onChange = { [weak self] _ in
            self?.updateDetails()
        }
        field.onCommit = { [weak self] _ in
            self?.commit()
        }
        field.onEscape = { [weak self] in
            self?.handleEscape()
        }
    }

    private func configureDetails() {
        for button in [dateButton, notesButton] {
            button.contentTintColor = .secondaryLabelColor
            button.refusesFirstResponder = true
        }
        dateButton.onPress = { [weak self] in
            guard let self else { return }
            popUpDateMenu(from: dateButton)
        }
        dateChip.onPress = { [weak self] in
            guard let self else { return }
            popUpDateMenu(from: dateChip)
        }
        dateChip.onRemove = { [weak self] in
            self?.setDueDate(nil)
            self?.focusField()
        }
        notesButton.onPress = { [weak self] in
            self?.toggleNotes()
        }

        notesTextView.font = .systemFont(ofSize: 12)
        notesTextView.textColor = .labelColor
        notesTextView.isRichText = false
        notesTextView.allowsUndo = true
        notesTextView.drawsBackground = false
        // Lines the text up with the title, which starts after the plus.
        notesTextView.textContainerInset = NSSize(width: 14, height: 2)
        notesTextView.isVerticallyResizable = true
        notesTextView.isHorizontallyResizable = false
        notesTextView.autoresizingMask = [.width]
        notesTextView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        notesTextView.textContainer?.widthTracksTextView = true
        notesTextView.delegate = self
        notesTextView.setAccessibilityLabel("Notes for the new task")
        notesTextView.onCommandReturn = { [weak self] in
            self?.commit()
        }

        notesScrollView.documentView = notesTextView
        notesScrollView.drawsBackground = false
        notesScrollView.borderType = .noBorder
        notesScrollView.hasVerticalScroller = true
        notesScrollView.autohidesScrollers = true
        notesScrollView.translatesAutoresizingMaskIntoConstraints = false
        notesScrollView.heightAnchor.constraint(equalToConstant: 50).isActive = true
        notesScrollView.isHidden = true
    }
}

/// The add field's notes. Return starts a new line, so ⌘Return adds the task.
@MainActor
final class TaskQuickAddNotesTextView: NSTextView {
    var onCommandReturn: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        // AppKit offers key equivalents to every view in the window.
        guard window?.firstResponder === self,
              modifiers == .command,
              ["\r", "\u{3}"].contains(event.charactersIgnoringModifiers)
        else {
            return super.performKeyEquivalent(with: event)
        }
        onCommandReturn?()
        return true
    }
}

/// The date chosen for the next task: a click changes it, its ✕ removes it.
@MainActor
final class TaskQuickAddDateChip: NSView {
    var onPress: (() -> Void)?
    var onRemove: (() -> Void)?

    private let button = TaskMenuActionButton()
    let removeButton = TaskMenuActionButton(
        symbolName: "xmark",
        pointSize: 8,
        weight: .semibold,
        accessibilityDescription: "Remove scheduled date"
    )

    var title: String {
        get { button.title }
        set {
            button.title = newValue
            button.setAccessibilityLabel("Scheduled \(newValue)")
        }
    }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8

        button.font = .systemFont(ofSize: 11)
        button.toolTip = "Change the scheduled date"
        button.onPress = { [weak self] in self?.onPress?() }
        removeButton.contentTintColor = .secondaryLabelColor
        removeButton.onPress = { [weak self] in self?.onRemove?() }

        for button in [button, removeButton] {
            button.refusesFirstResponder = true
        }

        let stack = NSStackView(views: [button, removeButton])
        stack.spacing = 4
        addSubview(stack)
        TaskMenuAppKit.pin(stack, to: self, insets: NSEdgeInsets(top: 1, left: 7, bottom: 1, right: 6))
        // As wide as the date: the title takes the rest, and gives way first.
        stack.setHuggingPriority(.required, for: .horizontal)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        applyBackgroundColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBackgroundColor()
    }

    private func applyBackgroundColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
        }
    }
}
