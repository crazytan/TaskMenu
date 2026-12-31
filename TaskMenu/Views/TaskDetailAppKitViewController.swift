import AppKit

@MainActor
private enum TaskDetailViewMetrics {
    static let horizontalInset: CGFloat = 12
    /// The notes box: its height in Edit and for short notes, and the most
    /// View mode grows it to (#42).
    static let notesMinHeight: CGFloat = 62
    static let notesMaxHeight: CGFloat = 200
    /// Just taller than its controls, so three rows fit beside a tall title.
    static let metaRowHeight: CGFloat = 28
    static let subtaskRowHeight: CGFloat = 32
    static let maxVisibleSubtaskRows: CGFloat = 6
    /// Rows the subtask list keeps when the editor runs short of height (a
    /// wrapped title, the demo banner or error strip): it scrolls instead.
    static let minVisibleSubtaskRows: CGFloat = 2
    /// The subtask list's wanted height gives way below this, under the
    /// controls' compression resistance (750), so a tall title takes its
    /// rows rather than pushing the editor out of the popover.
    static let subtaskPreferredHeightPriority = NSLayoutConstraint.Priority(rawValue: 740)
    /// Above the notes' wanted height (745) and under the labels' compression
    /// resistance (750).
    static let metaRowPreferredHeightPriority = NSLayoutConstraint.Priority(rawValue: 747)
    /// At the popover's usual width.
    static var contentWidth: CGFloat {
        TaskMenuMetrics.popoverWidth - horizontalInset * 2
    }
}

@MainActor
final class TaskDetailAppKitViewController: NSViewController, NSTextViewDelegate, NSTextFieldDelegate {
    private let appState: AppState
    /// The pane this editor was pushed from; every read and mutation goes
    /// through it, so the second pane's editor never touches the first's list.
    private let pane: TaskListPane
    private var task: TaskItem
    private let onDismiss: () -> Void
    /// Back button label; defaults to the list title. A subtask editor pushed
    /// from its parent's editor names the parent instead.
    private let backTitle: String?
    /// Set by the host to push a subtask's editor when a subtask row is clicked.
    var onOpenSubtask: ((TaskItem) -> Void)?
    /// Set once Done, Delete or a list move has started: the editor closes
    /// when that lands, so no subtask editor may open over it meanwhile.
    private(set) var isClosing = false
    /// Set when Return in the title started the save that closes the
    /// editor. A subtask editor closed that way hands focus to its parent's
    /// editor, not its title, so a held Return does not save the parent too.
    private(set) var isClosingFromReturn = false

    private let rootStack = TaskDetailRootView()
    /// Internal so tests can type into it before a save or move.
    let titleField = TaskTitleField()
    /// Internal so tests can read and type into the notes.
    let notesTextView = MarkdownNotesTextView()
    /// Whether this editor formats notes as Markdown (#42), read once at
    /// load so a Settings change never swaps controls under the cursor.
    let formatsMarkdown: Bool
    /// View shows the formatted notes, Edit the raw text. Without Markdown
    /// formatting the editor is always in Edit.
    private(set) var notesMode: TaskDetailNotesMode = .edit
    /// The raw notes while the View mode shows their formatted copy.
    private var notesSource: String
    /// Internal so tests can switch modes and inspect the header.
    private(set) var notesModeControl: NSSegmentedControl?
    /// Shown in Edit only.
    private(set) var formatButtons: NSStackView?
    /// Heading, Bullet List, Link and Code: buttons only when the header has
    /// room for the whole set; otherwise they stay in the "Aa" menu.
    private var wideFormatButtons: [NSView] = []
    /// Whether the header shows every format button rather than B, I,
    /// checklist and "Aa" (#42). Follows the header's width.
    private(set) var showsAllFormatButtons = false
    private var defaultLinkTextAttributes: [NSAttributedString.Key: Any] = [:]
    private let notesPlaceholderLabel = TaskMenuAppKit.label(
        "Notes",
        font: .systemFont(ofSize: 13),
        color: .tertiaryLabelColor
    )
    /// The due date and deadline rows. Internal so tests can drive them.
    let dueDateField: TaskDetailDateField
    let deadlineField: TaskDetailDateField
    /// The deadline the editor opened with; see `changesDeadline`.
    private let originalDeadline: Date?
    /// The task as the fields were filled from it. `task` follows later
    /// refreshes and the fields don't, so what the user changed is judged
    /// against this.
    private let openedTask: TaskItem
    /// The notes this editor opened with or sent by ticking a box. Any
    /// other notes on the task were written elsewhere; see `savedBaseline`.
    private var ownNotes: Set<String?>
    /// The last of them known to be saved.
    private var savedNotes: String?
    /// Internal so tests can inspect the list picker's items and state.
    let listPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let subtaskScrollView = NSScrollView()
    private let subtaskDocumentView = TaskDetailFlippedDocumentView()
    let subtaskListStack = NSStackView()
    /// The subtask list's wanted height (up to six rows), its floor (up to
    /// two rows) and its cap (all of its rows); see `updateSubtaskScrollMetrics`.
    private var subtaskScrollHeightConstraint: NSLayoutConstraint?
    private var subtaskScrollMinHeightConstraint: NSLayoutConstraint?
    private var subtaskScrollMaxHeightConstraint: NSLayoutConstraint?
    private(set) var addSubtaskField: TaskMenuTextField?
    private(set) var addSubtaskRowView: NSView?
    private var addSubtaskFieldNeedsInitialFocus = false
    var dueDatePicker: NSDatePicker? { dueDateField.picker }
    var dueDateClearButton: NSButton? { dueDateField.clearButton }
    /// The open calendar, of either date row.
    private(set) weak var calendarPicker: NSDatePicker?
    private var calendarOverlay: NSView?
    private weak var calendarField: TaskDetailDateField?
    private(set) weak var backButton: NSButton?
    /// Internal so tests can press it and check where it sits.
    private(set) weak var deleteButton: NSButton?
    private(set) weak var doneButton: NSButton?
    /// The notes box's wanted height; View mode fits it to the notes.
    private(set) var notesHeightConstraint: NSLayoutConstraint?
    private let appStateObserver = TaskMenuAppStateObserver()
    private let textScaleObserver = TaskMenuAppStateObserver()
    /// The text size the editor is drawn at; see `applyTextScale`.
    private var textScale: CGFloat
    /// Resizes the labels and rows that are built once.
    private var textScaleUpdates: [(CGFloat) -> Void] = []
    private var subtaskRowHeight: CGFloat {
        (TaskDetailViewMetrics.subtaskRowHeight * textScale).rounded()
    }

    var taskID: String { task.id }
    var isCalendarOpen: Bool { calendarOverlay != nil }

    init(
        appState: AppState,
        pane: TaskListPane? = nil,
        task: TaskItem,
        backTitle: String? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.appState = appState
        self.pane = pane ?? appState.primaryPane
        self.task = task
        self.dueDateField = TaskDetailDateField(date: task.dueDate, calendarLabel: "Choose a scheduled date")
        self.deadlineField = TaskDetailDateField(date: task.deadlineDate, calendarLabel: "Choose a deadline")
        self.originalDeadline = task.deadlineDate
        self.openedTask = task
        self.ownNotes = [task.notes]
        self.savedNotes = task.notes
        self.backTitle = backTitle
        self.formatsMarkdown = appState.markdownNotesEnabled
        self.textScale = CGFloat(appState.taskTextScale)
        self.notesSource = task.notes ?? ""
        self.onDismiss = onDismiss
        linkOpener = .system(alerts: appState.alerts)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        rootStack.orientation = .vertical
        rootStack.alignment = .width
        rootStack.spacing = 0
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        view = rootStack

        rootStack.addArrangedSubview(header())
        rootStack.addArrangedSubview(TaskMenuAppKit.separator())
        rootStack.addArrangedSubview(content())
        // The stack's `.width` alignment gives way to the rows' own widths.
        for row in rootStack.arrangedSubviews {
            row.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
        }
        // The usual width where nothing else sets it.
        let usualWidth = rootStack.widthAnchor.constraint(equalToConstant: TaskMenuMetrics.popoverWidth)
        usualWidth.priority = .defaultLow
        usualWidth.isActive = true
    }

    /// The fields follow the popover's width through constraints; what the
    /// scroll views hold has frames, and follows here.
    override func viewDidLayout() {
        super.viewDidLayout()
        // Else the scroll views still have the width of the pass before.
        rootStack.arrangedSubviews.forEach { $0.layoutSubtreeIfNeeded() }
        if let scrollView = notesTextView.enclosingScrollView,
           abs(notesTextView.frame.width - scrollView.contentSize.width) > 0.5 {
            notesTextView.setFrameSize(NSSize(width: scrollView.contentSize.width, height: notesTextView.frame.height))
            if notesMode == .view { fitNotesHeightToRenderedText() }
        }
        if abs(subtaskDocumentView.frame.width - subtaskDocumentWidth) > 0.5 {
            updateSubtaskScrollMetrics()
        }
    }

    private var subtaskDocumentWidth: CGFloat {
        let width = subtaskScrollView.contentSize.width
        return width > 0 ? width : TaskDetailViewMetrics.contentWidth
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        configureDateFields()
        renderSubtasks()
        observeAppState()
        observeTextScale()
        // Notes open formatted when there are any; new or empty notes open
        // ready to type.
        let hasNotes = !notesSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        setNotesMode(formatsMarkdown && hasNotes ? .view : .edit, focus: false)
    }

    override func cancelOperation(_ sender: Any?) {
        // Escape closes the calendar first so it does not also discard the edit.
        if isCalendarOpen {
            closeCalendar()
            return
        }
        onDismiss()
    }

    /// Opens a link clicked in the notes (or pressed with VoiceOver), asking
    /// first for an app link. Tests inject one that records instead of opening.
    var linkOpener: TaskLinkOpener

    func textDidChange(_ notification: Notification) {
        guard notesMode == .edit else { return }
        notesPlaceholderLabel.isHidden = !notesTextView.string.isEmpty
        TaskLinkText.applyLinks(to: notesTextView, appResolver: linkOpener.appResolver)
    }

    /// Return in a Markdown list starts the next item (or ends the list on
    /// an empty one).
    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard textView === notesTextView, formatsMarkdown, notesMode == .edit,
              commandSelector == #selector(NSResponder.insertNewline(_:)),
              let edit = MarkdownEditing.continueList(in: textView.string, selection: textView.selectedRange())
        else { return false }
        applyNotesEdit(edit)
        return true
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard textView === notesTextView else { return false }
        if let boxLocation = MarkdownNotesRenderer.checkboxLocation(from: link) {
            toggleChecklistItem(atBoxLocation: boxLocation)
            return true
        }
        let url = (link as? URL) ?? (link as? String).flatMap { URL(string: $0) }
        guard let url else { return false }
        // Handled either way: a cancelled app link must not fall through to
        // NSTextView's own opening.
        linkOpener.openAfterCurrentEvent(url)
        return true
    }

    private func header() -> NSView {
        let container = TaskDetailHeaderView()
        container.onLayout = { [weak self] width in
            self?.fitFormatButtons(toHeaderWidth: width)
        }
        container.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = formatsMarkdown ? Self.markdownHeaderSpacing : 8
        container.addSubview(stack)
        TaskMenuAppKit.pin(
            stack,
            to: container,
            insets: NSEdgeInsets(top: 9, left: formatsMarkdown ? Self.markdownHeaderLeftInset : 10, bottom: 8, right: 10)
        )

        let backName = backTitle ?? appState.selectedList(in: pane)?.title ?? "Tasks"
        let backButton = TaskMenuActionButton(title: formatsMarkdown ? "" : backName, symbolName: "chevron.left", pointSize: 12, weight: .medium, accessibilityDescription: "Back") { [weak self] in
            self?.onDismiss()
        }
        backButton.imagePosition = .imageLeading
        backButton.contentTintColor = .controlAccentColor
        // Keep long list names from colliding with the centered title.
        backButton.cell?.lineBreakMode = .byTruncatingTail
        backButton.widthAnchor.constraint(lessThanOrEqualToConstant: 110).isActive = true
        stack.addArrangedSubview(backButton)
        self.backButton = backButton

        let spacer = TaskMenuAppKit.spacer()
        stack.addArrangedSubview(spacer)

        // An icon, because the 320 pt header also holds Back, the View / Edit
        // switch and Done. It sits right beside Done, so it asks first.
        let deleteButton = TaskMenuActionButton(
            symbolName: "trash",
            pointSize: 13,
            accessibilityDescription: "Delete Task"
        ) { [weak self] in
            self?.askToDeleteTask()
        }
        deleteButton.setAccessibilityLabel("Delete Task")
        deleteButton.contentTintColor = .systemRed
        NSLayoutConstraint.activate([
            deleteButton.widthAnchor.constraint(equalToConstant: 24),
            deleteButton.heightAnchor.constraint(equalToConstant: 22)
        ])
        stack.addArrangedSubview(deleteButton)
        self.deleteButton = deleteButton

        let doneButton = NSButton(title: "Done", target: self, action: #selector(saveTask))
        doneButton.bezelStyle = .rounded
        doneButton.controlSize = .small
        stack.addArrangedSubview(doneButton)
        self.doneButton = doneButton

        guard formatsMarkdown else {
            let title = TaskMenuAppKit.label(
                "Edit Task",
                font: .boldSystemFont(ofSize: 13),
                color: .labelColor
            )
            container.addSubview(title)
            NSLayoutConstraint.activate([
                title.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                title.centerYAnchor.constraint(equalTo: stack.centerYAnchor)
            ])
            return container
        }

        // The View / Edit switch takes the title's place (#42), right after
        // Back, and stays put in both modes: the formatting buttons appear
        // to its right in Edit. Back is its arrow alone (the list or parent
        // name is its tooltip) so all of it fits the 320 pt popover.
        backButton.imagePosition = .imageOnly
        backButton.toolTip = backName
        backButton.setAccessibilityLabel("Back to \(backName)")
        NSLayoutConstraint.activate([
            backButton.widthAnchor.constraint(equalToConstant: Self.markdownBackWidth),
            backButton.heightAnchor.constraint(equalToConstant: Self.headerIconHeight)
        ])
        // One gap between the spacer's neighbours, not two.
        stack.setCustomSpacing(0, after: spacer)

        let modeControl = NSSegmentedControl(
            labels: ["View", "Edit"],
            trackingMode: .selectOne,
            target: self,
            action: #selector(notesModeChanged(_:))
        )
        modeControl.controlSize = .small
        modeControl.segmentStyle = .rounded
        modeControl.setAccessibilityLabel("Notes mode")
        modeControl.setToolTip("Show the notes formatted", forSegment: 0)
        modeControl.setToolTip("Edit the notes as Markdown text", forSegment: 1)
        stack.insertArrangedSubview(modeControl, at: 1)

        let formatButtons = makeFormatButtons()
        // Before the trash and Done.
        stack.insertArrangedSubview(formatButtons, at: stack.arrangedSubviews.count - 2)
        self.formatButtons = formatButtons
        notesModeControl = modeControl
        return container
    }

    private func makeFormatButtons() -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 2
        // The Bool marks the buttons shown only when the header is wide.
        let buttons: [(String, String, Bool, () -> Void)] = [
            ("bold", "Bold (⌘B)", false, { [weak self] in self?.applyNotesFormat(.bold) }),
            ("italic", "Italic (⌘I)", false, { [weak self] in self?.applyNotesFormat(.italic) }),
            ("textformat.size", "Heading", true, { [weak self] in self?.applyNotesFormat(.line(.heading)) }),
            ("list.bullet", "Bullet List", true, { [weak self] in self?.applyNotesFormat(.line(.bullet)) }),
            ("checklist", "Checklist", false, { [weak self] in self?.applyNotesFormat(.line(.checklist)) }),
            ("link", "Link (⌘K)", true, { [weak self] in self?.applyNotesFormat(.link) }),
            ("chevron.left.forwardslash.chevron.right", "Code", true, { [weak self] in self?.applyNotesFormat(.code) })
        ]
        for (symbol, label, wideOnly, action) in buttons {
            let button = TaskMenuActionButton(
                symbolName: symbol,
                pointSize: 12,
                weight: .medium,
                accessibilityDescription: label,
                onPress: action
            )
            button.contentTintColor = .labelColor
            button.toolTip = label
            button.widthAnchor.constraint(equalToConstant: 22).isActive = true
            button.heightAnchor.constraint(equalToConstant: Self.headerIconHeight).isActive = true
            stack.addArrangedSubview(button)
            if wideOnly {
                button.isHidden = true
                wideFormatButtons.append(button)
            }
        }
        // "Aa" with a small chevron: it opens a menu.
        let more = TaskMenuActionButton(
            title: "Aa",
            symbolName: "chevron.down",
            pointSize: 7,
            weight: .bold,
            accessibilityDescription: "More formatting"
        )
        more.imagePosition = .imageTrailing
        more.font = .systemFont(ofSize: 12, weight: .medium)
        more.onPress = { [weak self, weak more] in
            guard let self, let more else { return }
            self.formatMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: more.bounds.maxY + 4), in: more)
        }
        more.contentTintColor = .labelColor
        more.widthAnchor.constraint(equalToConstant: 32).isActive = true
        more.heightAnchor.constraint(equalToConstant: Self.headerIconHeight).isActive = true
        stack.addArrangedSubview(more)
        return stack
    }

    /// Between the header's groups. With 8 pt, Edit with the trash is wider
    /// than the popover.
    private static let markdownHeaderSpacing: CGFloat = 5

    /// Back's arrow is only about 10 pt wide. Its button takes some of the
    /// header's left margin, for a bigger click area in the same space.
    private static let markdownHeaderLeftInset: CGFloat = 4
    private static let markdownBackWidth: CGFloat = 16

    /// The icons are about 10 pt tall; the buttons are as tall as the trash,
    /// so a click just above or below an icon counts.
    private static let headerIconHeight: CGFloat = 22

    /// Room the whole button set needs beyond the narrow one: four more
    /// 22 pt buttons and their 2 pt spacing.
    static let wideFormatButtonsExtraWidth: CGFloat = 4 * (22 + 2)

    /// Shows the whole format set when the header has room for it next to
    /// Back, View / Edit and Done; B, I, checklist and "Aa" otherwise.
    /// Internal so tests can call it with a width.
    func fitFormatButtons(toHeaderWidth width: CGFloat) {
        guard let formatButtons, let modeControl = notesModeControl else { return }
        let backWidth = Self.markdownBackWidth + Self.markdownHeaderSpacing
        let doneWidth = doneButton?.fittingSize.width ?? 50
        let narrowFormatsWidth = showsAllFormatButtons
            ? formatButtons.fittingSize.width - Self.wideFormatButtonsExtraWidth
            : formatButtons.fittingSize.width
        // Header insets (left and 10), the 24 pt trash, and the gaps after View /
        // Edit, the formats and the trash.
        let needed = Self.markdownHeaderLeftInset + 10 + 24 + backWidth + modeControl.fittingSize.width + 3 * Self.markdownHeaderSpacing
            + narrowFormatsWidth + Self.wideFormatButtonsExtraWidth + doneWidth
        let showsAll = width >= needed
        guard showsAll != showsAllFormatButtons else { return }
        showsAllFormatButtons = showsAll
        wideFormatButtons.forEach { $0.isHidden = !showsAll }
    }

    /// The "Aa" menu: the formats without a button of their own (Checklist
    /// always has one; Heading, Bullet List, Link and Code when the header
    /// is wide).
    func formatMenu() -> NSMenu {
        let menu = NSMenu()
        let buttonFormats: Set<String> = showsAllFormatButtons ? ["Heading", "Bullet List", "Link…", "Code"] : []
        let items: [(String, String, NSEvent.ModifierFlags, TaskDetailNotesFormat)] = [
            ("Heading", "", [], .line(.heading)),
            ("Bullet List", "", [], .line(.bullet)),
            ("Numbered List", "", [], .line(.numbered)),
            ("Quote", "", [], .line(.quote)),
            ("Link…", "k", [.command], .link),
            ("Code", "", [], .code),
            ("Strikethrough", "x", [.command, .shift], .strikethrough)
        ]
        for (title, key, modifiers, format) in items where !buttonFormats.contains(title) {
            let item = NSMenuItem(title: title, action: #selector(formatMenuItemChosen(_:)), keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = self
            item.representedObject = TaskDetailNotesFormatBox(format)
            menu.addItem(item)
        }
        return menu
    }

    @objc private func formatMenuItemChosen(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? TaskDetailNotesFormatBox else { return }
        applyNotesFormat(box.format)
    }

    @objc private func notesModeChanged(_ sender: NSSegmentedControl) {
        setNotesMode(sender.selectedSegment == 0 ? .view : .edit, focus: true)
    }

    /// Switches the notes between the formatted View and the raw Edit text.
    /// Internal so tests can drive it.
    func setNotesMode(_ mode: TaskDetailNotesMode, focus: Bool) {
        let mode: TaskDetailNotesMode = formatsMarkdown ? mode : .edit
        if notesMode == .edit {
            notesSource = notesTextView.string
        }
        notesMode = mode
        notesModeControl?.selectedSegment = mode == .view ? 0 : 1
        formatButtons?.isHidden = mode == .view

        // Undo history belongs to the raw text; the formatted copy is not an edit.
        notesTextView.undoManager?.removeAllActions(withTarget: notesTextView)
        if let storage = notesTextView.textStorage {
            notesTextView.undoManager?.removeAllActions(withTarget: storage)
        }
        switch mode {
        case .view:
            renderNotesView()
            if focus, view.window?.firstResponder === notesTextView {
                view.window?.makeFirstResponder(nil)
            }
        case .edit:
            let attributes = plainNotesAttributes
            notesTextView.isEditable = true
            notesTextView.linkTextAttributes = defaultLinkTextAttributes
            notesTextView.textStorage?.setAttributedString(NSAttributedString(string: notesSource, attributes: attributes))
            notesTextView.typingAttributes = attributes
            TaskLinkText.applyLinks(to: notesTextView, appResolver: linkOpener.appResolver)
            notesPlaceholderLabel.isHidden = !notesSource.isEmpty
            if focus {
                view.window?.makeFirstResponder(notesTextView)
                notesTextView.setSelectedRange(NSRange(location: (notesSource as NSString).length, length: 0))
            }
        }
    }

    private var plainNotesAttributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: 13 * textScale), .foregroundColor: NSColor.labelColor]
    }

    private func renderNotesView() {
        notesTextView.isEditable = false
        notesTextView.isSelectable = true
        // Rendered links carry their own color and underline; the view adds
        // only the pointing hand, so checkboxes don't turn blue.
        notesTextView.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        notesTextView.textStorage?.setAttributedString(MarkdownNotesRenderer.render(
            notesSource,
            font: .systemFont(ofSize: 13 * textScale),
            color: .labelColor,
            appResolver: linkOpener.appResolver
        ))
        notesPlaceholderLabel.isHidden = !notesSource.isEmpty
        fitNotesHeightToRenderedText()
    }

    /// Grows the notes box to show the formatted notes without scrolling,
    /// between `notesMinHeight` and `notesMaxHeight`. Edit mode keeps the
    /// height View gave it, so switching modes doesn't make the editor jump.
    private func fitNotesHeightToRenderedText() {
        guard let storage = notesTextView.textStorage else { return }
        let inset = notesTextView.textContainerInset
        let padding = notesTextView.textContainer?.lineFragmentPadding ?? 5
        // Bezel border (1 pt each side) and the text container's insets.
        let boxWidth = notesTextView.enclosingScrollView?.frame.width ?? 0
        let textWidth = (boxWidth > 0 ? boxWidth : TaskDetailViewMetrics.contentWidth) - 2 - inset.width * 2 - padding * 2
        let bounds = storage.boundingRect(
            with: NSSize(width: textWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        let wanted = ceil(bounds.height) + inset.height * 2 + 2
        notesHeightConstraint?.constant = min(
            max(wanted, TaskDetailViewMetrics.notesMinHeight),
            TaskDetailViewMetrics.notesMaxHeight
        )
    }

    /// The notes as they would be saved, whichever mode shows them.
    var currentNotesText: String {
        notesMode == .edit ? notesTextView.string : notesSource
    }

    /// Ticks or unticks a checklist item clicked in View and saves the notes
    /// right away, like a completion; other unsaved fields wait for Done.
    /// Internal so tests can click a box without a mouse.
    func toggleChecklistItem(atBoxLocation boxLocation: Int) {
        guard notesMode == .view, !isClosing,
              let updated = MarkdownEditing.toggleCheckbox(in: notesSource, boxLocation: boxLocation)
        else { return }
        notesSource = updated
        renderNotesView()
        let baseline = savedBaseline()
        var edited = baseline
        let notes = updated.trimmingCharacters(in: .whitespacesAndNewlines)
        edited.notes = notes.isEmpty ? nil : notes
        ownNotes.insert(edited.notes)
        Task { [weak self, appState, pane, edited] in
            let outcome = await appState.updateTask(edited, openedAs: baseline, in: pane)
            if outcome == .saved { self?.savedNotes = edited.notes }
        }
    }

    /// What a save compares against: the task as it was opened, but with the
    /// notes a ticked box has saved since. Otherwise typing in the notes after
    /// a tick would look like a conflict with another device.
    private func savedBaseline() -> TaskItem {
        var baseline = openedTask
        baseline.notes = savedNotes
        // A tick may still be on its way, or have failed: then what the list
        // shows is what the next save starts from.
        if let current = pane.tasks.first(where: { $0.id == task.id }), ownNotes.contains(current.notes) {
            baseline.notes = current.notes
        }
        return baseline
    }

    /// Applies a formatting button, menu item or shortcut to the notes.
    /// Internal so tests can drive it. Switches to Edit first if needed.
    func applyNotesFormat(_ format: TaskDetailNotesFormat) {
        guard formatsMarkdown else { return }
        if notesMode != .edit {
            setNotesMode(.edit, focus: true)
        }
        if view.window != nil, view.window?.firstResponder !== notesTextView {
            view.window?.makeFirstResponder(notesTextView)
        }
        let text = notesTextView.string
        let selection = notesTextView.selectedRange()
        applyNotesEdit(MarkdownEditing.edit(for: format, in: text, selection: selection))
    }

    /// Replaces text through the text view so the change is undoable and
    /// reaches the delegate like typing does.
    private func applyNotesEdit(_ edit: MarkdownTextEdit) {
        guard notesTextView.shouldChangeText(in: edit.range, replacementString: edit.replacement) else { return }
        notesTextView.textStorage?.replaceCharacters(
            in: edit.range,
            with: NSAttributedString(string: edit.replacement, attributes: plainNotesAttributes)
        )
        notesTextView.didChangeText()
        notesTextView.setSelectedRange(edit.selection)
        notesTextView.scrollRangeToVisible(edit.selection)
    }

    /// ⌘B, ⌘I, ⌘K and ⇧⌘X while typing in the notes.
    private func handleNotesShortcut(_ event: NSEvent) -> Bool {
        guard formatsMarkdown, notesMode == .edit else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let format: TaskDetailNotesFormat
        switch (flags, key) {
        case ([.command], "b"): format = .bold
        case ([.command], "i"): format = .italic
        case ([.command], "k"): format = .link
        case ([.command, .shift], "x"): format = .strikethrough
        default: return false
        }
        applyNotesFormat(format)
        return true
    }

    private func content() -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 10
        container.addSubview(stack)
        TaskMenuAppKit.pin(
            stack,
            to: container,
            insets: NSEdgeInsets(
                top: 12,
                left: TaskDetailViewMetrics.horizontalInset,
                bottom: 8,
                right: TaskDetailViewMetrics.horizontalInset
            )
        )

        configureTitleField()
        var fields: [NSView] = [titleField, notesFieldContainer(), metaGroup()]
        fields.forEach(stack.addArrangedSubview)

        if task.parent == nil {
            let subtasksLabel = TaskMenuAppKit.label(
                "Subtasks",
                font: .boldSystemFont(ofSize: 11 * textScale),
                color: .secondaryLabelColor
            )
            textScaleUpdates.append { subtasksLabel.font = .boldSystemFont(ofSize: 11 * $0) }
            stack.addArrangedSubview(subtasksLabel)
            let subtasks = subtaskSection()
            stack.addArrangedSubview(subtasks)
            fields.append(subtasks)
        }

        // The spacer is empty, so a gap above it would only take height the
        // rows need.
        if let lastRow = stack.arrangedSubviews.last {
            stack.setCustomSpacing(0, after: lastRow)
        }
        let spacer = detailContentSpacer()
        stack.addArrangedSubview(spacer)
        fields.append(spacer)
        NSLayoutConstraint.activate(fields.map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor) })

        // Fills the editor when nothing else sets its height. In the popover
        // the pane's height wins, so a wrapped title or a strip above the
        // list never pushes the last rows out of view.
        let minimumHeight = container.heightAnchor.constraint(greaterThanOrEqualToConstant: 386)
        minimumHeight.priority = .defaultLow
        minimumHeight.isActive = true
        return container
    }

    private func configureTitleField() {
        titleField.stringValue = task.title
        titleField.placeholderString = "Title"
        titleField.font = .systemFont(ofSize: 13 * textScale, weight: .medium)
        titleField.bezelStyle = .roundedBezel
        titleField.translatesAutoresizingMaskIntoConstraints = false
        titleField.delegate = self
        // Grows with the title, so it keeps its own height over the stack's.
        titleField.setContentHuggingPriority(.required, for: .vertical)
        titleField.setContentCompressionResistancePriority(.required, for: .vertical)
    }

    private func notesFieldContainer() -> NSView {
        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .bezelBorder
        scrollView.drawsBackground = false

        defaultLinkTextAttributes = notesTextView.linkTextAttributes ?? [:]
        notesTextView.onKeyEquivalent = { [weak self] event in
            self?.handleNotesShortcut(event) ?? false
        }
        notesTextView.string = task.notes ?? ""
        notesTextView.font = .systemFont(ofSize: 13 * textScale)
        notesPlaceholderLabel.font = .systemFont(ofSize: 13 * textScale)
        notesTextView.textColor = .labelColor
        notesTextView.isRichText = false
        notesTextView.allowsUndo = true
        notesTextView.delegate = self
        notesTextView.textContainerInset = NSSize(width: 6, height: 5)
        notesTextView.backgroundColor = .textBackgroundColor
        notesTextView.setAccessibilityLabel("Notes")
        notesTextView.isVerticallyResizable = true
        notesTextView.isHorizontallyResizable = false
        notesTextView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        notesTextView.textContainer?.widthTracksTextView = true
        TaskLinkText.applyLinks(to: notesTextView, appResolver: linkOpener.appResolver)
        scrollView.documentView = notesTextView

        notesPlaceholderLabel.isHidden = !notesTextView.string.isEmpty
        notesTextView.addSubview(notesPlaceholderLabel)
        NSLayoutConstraint.activate([
            notesPlaceholderLabel.leadingAnchor.constraint(equalTo: notesTextView.leadingAnchor, constant: 11),
            notesPlaceholderLabel.topAnchor.constraint(equalTo: notesTextView.topAnchor, constant: 5)
        ])

        // View mode grows the box to fit the formatted notes, up to
        // `notesMaxHeight`; it gives way to the title but only after the
        // subtask list's preferred height (740).
        let height = scrollView.heightAnchor.constraint(equalToConstant: TaskDetailViewMetrics.notesMinHeight)
        height.priority = NSLayoutConstraint.Priority(rawValue: 745)
        NSLayoutConstraint.activate([
            scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: TaskDetailViewMetrics.notesMinHeight),
            scrollView.heightAnchor.constraint(lessThanOrEqualToConstant: TaskDetailViewMetrics.notesMaxHeight),
            height
        ])
        notesHeightConstraint = height
        return scrollView
    }

    private func metaGroup() -> NSView {
        let group = TaskDetailGroupBoxView()
        group.orientation = .vertical
        group.alignment = .width
        group.spacing = 0
        group.setContentHuggingPriority(.required, for: .vertical)
        group.setContentCompressionResistancePriority(.required, for: .vertical)

        group.addArrangedSubview(metaRow(label: "Scheduled", control: dueDateField.controls))
        group.addArrangedSubview(TaskMenuAppKit.separator())
        group.addArrangedSubview(metaRow(label: "Deadline", control: deadlineField.controls))
        group.addArrangedSubview(TaskMenuAppKit.separator())
        group.addArrangedSubview(metaRow(label: "List", control: configuredListPopup()))
        return group
    }

    private func metaRow(label: String, control: NSView) -> NSView {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false

        let titleLabel = TaskMenuAppKit.label(label, font: .systemFont(ofSize: 13 * textScale))
        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(TaskMenuAppKit.spacer())
        stack.addArrangedSubview(control)

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        TaskMenuAppKit.pin(
            stack,
            to: container,
            insets: NSEdgeInsets(top: 3, left: 10, bottom: 3, right: 10)
        )
        // A row grown for larger text gives the extra height back before the
        // title does, down to what its label and controls need.
        let height = container.heightAnchor.constraint(equalToConstant: Self.metaRowHeight(scale: textScale))
        height.priority = TaskDetailViewMetrics.metaRowPreferredHeightPriority
        NSLayoutConstraint.activate([
            height,
            container.heightAnchor.constraint(greaterThanOrEqualToConstant: TaskDetailViewMetrics.metaRowHeight)
        ])
        textScaleUpdates.append { scale in
            titleLabel.font = .systemFont(ofSize: 13 * scale)
            height.constant = Self.metaRowHeight(scale: scale)
        }
        return container
    }

    /// Smaller text doesn't shrink the row: its controls keep their size.
    private static func metaRowHeight(scale: CGFloat) -> CGFloat {
        (TaskDetailViewMetrics.metaRowHeight * max(scale, 1)).rounded()
    }

    private func detailContentSpacer() -> NSView {
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .vertical)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        spacer.translatesAutoresizingMaskIntoConstraints = false
        // Short of height, the subtask list gives way, not this (it would go negative).
        spacer.heightAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
        return spacer
    }

    /// The List row: every task list of the account keyed by ID (two lists may share a
    /// title), built once at load like the rest of the meta rows. Enabled for
    /// top-level tasks when there is somewhere else to go; subtasks travel
    /// with their parent, so theirs stays disabled.
    private func configuredListPopup() -> NSPopUpButton {
        let menu = NSMenu()
        menu.autoenablesItems = false
        // Google can't move a task to another account's list.
        let destinationIDs = Set(appState.moveDestinationLists(in: pane).map(\.id))
        let lists = appState.taskLists.filter { $0.id == pane.selectedListId || destinationIDs.contains($0.id) }
        for list in lists {
            let item = NSMenuItem(title: list.title, action: nil, keyEquivalent: "")
            item.representedObject = list.id
            menu.addItem(item)
        }
        listPopup.menu = menu
        if let index = lists.firstIndex(where: { $0.id == pane.selectedListId }) {
            listPopup.selectItem(at: index)
        }
        listPopup.controlSize = .small
        listPopup.target = self
        listPopup.action = #selector(listPopupChanged(_:))
        listPopup.setAccessibilityLabel("List")
        let isTopLevel = task.parent == nil
        listPopup.isEnabled = isTopLevel && lists.count > 1
        listPopup.toolTip = isTopLevel ? "Move to another list" : "Subtasks move with their parent task"
        return listPopup
    }

    @objc private func listPopupChanged(_ sender: NSPopUpButton) {
        guard let listID = sender.selectedItem?.representedObject as? String,
              listID != pane.selectedListId
        else { return }
        moveTask(toList: listID)
    }

    /// Saves pending edits the way "Done" would, then moves the task and pops
    /// back to the list. Internal so tests can drive it without a menu.
    func moveTask(toList destinationListID: String) {
        closeCalendar()
        let edited = editedTaskFromFields()
        let baseline = savedBaseline()
        let hasUnsavedEdits = !PendingEditQueue.hasSameFields(edited, baseline)
        isClosing = true
        Task { [appState, pane, onDismiss, changesDeadline, baseline] in
            if hasUnsavedEdits {
                let outcome = await appState.updateTask(
                    edited,
                    openedAs: baseline,
                    changesDeadline: changesDeadline,
                    in: pane
                )
                if outcome == .deadlineRefused {
                    self.keepEditingAfterRefusedDeadline()
                    return
                }
            }
            await appState.moveTask(edited, toList: destinationListID, from: pane)
            onDismiss()
        }
    }

    private func subtaskSection() -> NSView {
        subtaskScrollView.translatesAutoresizingMaskIntoConstraints = false
        subtaskScrollView.borderType = .noBorder
        subtaskScrollView.drawsBackground = false
        subtaskScrollView.hasHorizontalScroller = false
        TaskMenuAppKit.configureTaskListScrollIndicators(subtaskScrollView)

        subtaskDocumentView.frame = NSRect(
            x: 0,
            y: 0,
            width: TaskDetailViewMetrics.contentWidth,
            height: subtaskRowHeight
        )
        subtaskListStack.orientation = .vertical
        subtaskListStack.alignment = .leading
        subtaskListStack.spacing = 0
        subtaskDocumentView.addSubview(subtaskListStack)
        TaskMenuAppKit.pin(subtaskListStack, to: subtaskDocumentView)
        subtaskScrollView.documentView = subtaskDocumentView

        // Up to six rows when there is room. The title grows to three lines
        // and the panes can lose a strip's height, so the list may shrink to
        // two rows and scroll, keeping the editor inside the popover.
        let rowHeight = subtaskRowHeight
        let heightConstraint = subtaskScrollView.heightAnchor.constraint(equalToConstant: rowHeight)
        heightConstraint.priority = TaskDetailViewMetrics.subtaskPreferredHeightPriority
        let minHeightConstraint = subtaskScrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: rowHeight)
        let maxHeightConstraint = subtaskScrollView.heightAnchor.constraint(lessThanOrEqualToConstant: rowHeight)
        subtaskScrollHeightConstraint = heightConstraint
        subtaskScrollMinHeightConstraint = minHeightConstraint
        subtaskScrollMaxHeightConstraint = maxHeightConstraint
        NSLayoutConstraint.activate([
            heightConstraint,
            minHeightConstraint,
            maxHeightConstraint
        ])
        return subtaskScrollView
    }

    func renderSubtasks() {
        // The add-subtask row is kept alive across renders so an open field's
        // typing and focus survive background task mutations.
        let addRow = currentAddSubtaskRow()
        for view in subtaskListStack.arrangedSubviews where view !== addRow {
            subtaskListStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        if addRow.superview == nil {
            insertSubtaskRow(addRow, at: 0)
        }

        // The add row leads the section, so existing subtasks start below it.
        var index = 1
        for child in subtasksWithCompletedLast(appState.subtasks(of: task.id, in: pane)) {
            insertSubtaskRow(subtaskRow(for: child), at: index)
            index += 1
        }
        updateSubtaskScrollMetrics()
    }

    private func insertSubtaskRow(_ row: NSView, at index: Int) {
        subtaskListStack.insertArrangedSubview(row, at: index)
        row.widthAnchor.constraint(equalTo: subtaskListStack.widthAnchor).isActive = true
    }

    private func updateSubtaskScrollMetrics() {
        let rowCount = max(subtaskListStack.arrangedSubviews.count, 1)
        let documentHeight = CGFloat(rowCount) * subtaskRowHeight
        let visibleHeight = min(documentHeight, subtaskRowHeight * TaskDetailViewMetrics.maxVisibleSubtaskRows)
        // Bigger rows keep the floor of normal ones, so the larger text above
        // them still fits the popover.
        let minimumHeight = min(
            documentHeight,
            min(subtaskRowHeight, TaskDetailViewMetrics.subtaskRowHeight) * TaskDetailViewMetrics.minVisibleSubtaskRows
        )

        let previousOffset = subtaskScrollView.contentView.bounds.origin.y
        // The list may be laid out shorter than it wants (see `subtaskSection`).
        let shownHeight = subtaskScrollView.contentView.bounds.height
        let clampHeight = shownHeight > 0 ? min(shownHeight, visibleHeight) : visibleHeight

        subtaskScrollHeightConstraint?.constant = visibleHeight
        subtaskScrollMinHeightConstraint?.constant = minimumHeight
        subtaskScrollMaxHeightConstraint?.constant = visibleHeight
        subtaskDocumentView.frame = NSRect(
            x: 0,
            y: 0,
            width: subtaskDocumentWidth,
            height: documentHeight
        )
        // The scroller stays on and hides itself (`autohidesScrollers`)
        // whenever the rows fit the height the list was actually given.

        let restoredOffset = TaskDetailEditing.clampedScrollOffset(
            previousOffset,
            documentHeight: documentHeight,
            visibleHeight: clampHeight
        )
        subtaskScrollView.contentView.scroll(to: NSPoint(x: 0, y: restoredOffset))
        subtaskScrollView.reflectScrolledClipView(subtaskScrollView.contentView)
    }

    private func subtaskRow(for child: TaskItem) -> NSView {
        let row = TaskDetailSubtaskRow(task: child, textScale: textScale) { [weak self] in
            Task {
                guard let self else { return }
                await self.appState.toggleTask(child, in: self.pane)
            }
        } onOpen: { [weak self] in
            self?.openSubtask(child)
        }
        return row
    }

    /// Opens a subtask's own editor, as clicking it in the task list does.
    /// This editor stays alive underneath, so unsaved edits here survive the
    /// round trip.
    func openSubtask(_ child: TaskItem) {
        guard !isClosing else { return }
        closeCalendar()
        onOpenSubtask?(child)
    }

    private func currentAddSubtaskRow() -> NSView {
        if let addSubtaskRowView {
            return addSubtaskRowView
        }
        let row = makeAddSubtaskRow()
        addSubtaskRowView = row
        return row
    }

    private func makeAddSubtaskRow() -> NSView {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8

        if let addSubtaskField {
            addSubtaskField.font = .systemFont(ofSize: 13 * textScale)
            stack.addArrangedSubview(addSubtaskPlusIcon(onPress: nil))
            stack.addArrangedSubview(addSubtaskField)
            addSubtaskField.onCommit = { [weak self] _ in
                self?.addSubtask()
            }
            addSubtaskField.onEscape = { [weak self] in
                self?.closeAddSubtaskField()
            }
            focusAddSubtaskFieldIfNeeded()
            return paddedRow(stack)
        }

        let button = TaskMenuActionButton(title: "Add subtask") { [weak self] in
            self?.openAddSubtaskField()
        }
        button.alignment = .left
        button.font = .systemFont(ofSize: 13 * textScale)
        button.contentTintColor = .tertiaryLabelColor
        button.toolTip = "Add subtask"
        stack.addArrangedSubview(addSubtaskPlusIcon { [weak self] in
            self?.openAddSubtaskField()
        })
        stack.addArrangedSubview(button)
        stack.addArrangedSubview(TaskMenuAppKit.spacer())
        return paddedRow(stack)
    }

    /// Leading icon column for the add-subtask row. It matches the toggle
    /// slot in `TaskDetailSubtaskRow` so the plus lines up with the subtask
    /// circles and the title lines up with the subtask labels. The icon is
    /// hidden from accessibility because the row's button already carries the
    /// "Add subtask" label.
    private func addSubtaskPlusIcon(onPress: (() -> Void)?) -> NSView {
        let icon = TaskMenuActionButton(
            symbolName: "plus",
            pointSize: 13 * textScale,
            weight: .medium,
            accessibilityDescription: "Add subtask",
            onPress: onPress
        )
        icon.contentTintColor = .tertiaryLabelColor
        icon.setAccessibilityElement(false)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 22 * textScale),
            icon.heightAnchor.constraint(equalToConstant: 22 * textScale)
        ])
        return icon
    }

    func openAddSubtaskField() {
        addSubtaskField = TaskMenuTextField(placeholder: "Add subtask")
        addSubtaskField?.setAccessibilityLabel("Add subtask")
        addSubtaskFieldNeedsInitialFocus = true
        rebuildAddSubtaskRow()
    }

    private func closeAddSubtaskField() {
        addSubtaskField = nil
        addSubtaskFieldNeedsInitialFocus = false
        rebuildAddSubtaskRow()
    }

    private func rebuildAddSubtaskRow() {
        if let row = addSubtaskRowView {
            subtaskListStack.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        addSubtaskRowView = nil
        renderSubtasks()
    }

    /// Focus is requested only when the field was just opened, never from a
    /// re-render, so background task updates cannot steal first responder or
    /// restart (and select-all) an in-progress editing session.
    private func focusAddSubtaskFieldIfNeeded() {
        guard addSubtaskFieldNeedsInitialFocus, let field = addSubtaskField else { return }
        addSubtaskFieldNeedsInitialFocus = false
        DispatchQueue.main.async { [weak field] in
            guard let field, let window = field.window else { return }
            if let editor = field.currentEditor(), window.firstResponder === editor {
                return
            }
            window.makeFirstResponder(field)
        }
    }

    private func paddedRow(_ child: NSView) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(child)
        TaskMenuAppKit.pin(
            child,
            to: container,
            insets: NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        )
        container.heightAnchor.constraint(equalToConstant: subtaskRowHeight).isActive = true
        return container
    }

    private func observeAppState() {
        appStateObserver.observe { [appState, pane, task] in
            _ = pane.tasks
            _ = appState.subtasks(of: task.id, in: pane)
        } onChange: { [weak self] in
            self?.syncTaskFromAppState()
            self?.renderSubtasks()
        }
    }

    private func observeTextScale() {
        textScaleObserver.observe { [appState] in
            _ = appState.taskTextScale
        } onChange: { [weak self] in
            guard let self else { return }
            applyTextScale(CGFloat(appState.taskTextScale))
        }
    }

    /// Redraws the open editor at another text size without losing what was
    /// typed, the undo history or the caret.
    private func applyTextScale(_ scale: CGFloat) {
        guard scale != textScale else { return }
        textScale = scale
        titleField.font = .systemFont(ofSize: 13 * scale, weight: .medium)
        (titleField.currentEditor() as? NSTextView)?.font = titleField.font
        titleField.invalidateIntrinsicContentSize()
        notesPlaceholderLabel.font = .systemFont(ofSize: 13 * scale)
        if notesMode == .view {
            renderNotesView()
        } else {
            notesTextView.font = .systemFont(ofSize: 13 * scale)
        }
        textScaleUpdates.forEach { $0(scale) }
        resizeAddSubtaskRow()
    }

    /// The add-subtask row is rebuilt, which takes an open field out of the
    /// window for a moment, so its caret is put back.
    private func resizeAddSubtaskRow() {
        let selection = addSubtaskField?.currentEditor()?.selectedRange
        if selection != nil {
            view.window?.makeFirstResponder(nil)
        }
        rebuildAddSubtaskRow()
        guard let selection, let field = addSubtaskField, view.window?.makeFirstResponder(field) == true else { return }
        field.currentEditor()?.selectedRange = selection
    }

    private func syncTaskFromAppState() {
        guard let updated = pane.tasks.first(where: { $0.id == task.id }) else { return }
        task = updated
    }

    private func configureDateFields() {
        deadlineField.defaultDate = { [weak self] in
            TaskDetailDeadline.defaultDate(dueDate: self?.dueDateField.date)
        }
        for field in [dueDateField, deadlineField] {
            field.onToggleCalendar = { [weak self] field in
                guard let self else { return }
                if isCalendarOpen {
                    closeCalendar()
                } else {
                    openCalendar(for: field)
                }
            }
            field.onRebuild = { [weak self] in
                self?.closeCalendar()
            }
        }
    }

    /// Shows the graphical calendar inside the detail view rather than in an
    /// `NSPopover`. A nested popover would live in its own window, which both
    /// the status item's `.transient` popover and its outside-click monitors
    /// treat as a click elsewhere, closing the whole task detail mid-edit.
    func openCalendar(for field: TaskDetailDateField) {
        guard !isCalendarOpen, let date = field.date, let anchor = field.calendarButton else { return }

        let scrim = TaskDetailCalendarScrimView()
        scrim.translatesAutoresizingMaskIntoConstraints = false
        scrim.onClickOutside = { [weak self] in
            self?.closeCalendar()
        }

        let panel = NSVisualEffectView()
        panel.material = .popover
        panel.blendingMode = .withinWindow
        panel.state = .active
        panel.wantsLayer = true
        panel.layer?.cornerRadius = 8
        panel.layer?.borderWidth = 1
        panel.layer?.borderColor = NSColor.separatorColor.cgColor
        panel.translatesAutoresizingMaskIntoConstraints = false

        let calendar = NSDatePicker()
        calendar.datePickerElements = .yearMonthDay
        calendar.datePickerStyle = .clockAndCalendar
        calendar.drawsBackground = false
        calendar.isBordered = false
        calendar.dateValue = date
        calendar.target = self
        calendar.action = #selector(calendarChanged(_:))
        calendar.translatesAutoresizingMaskIntoConstraints = false

        panel.addSubview(calendar)
        scrim.addSubview(panel)
        view.addSubview(scrim, positioned: .above, relativeTo: nil)

        NSLayoutConstraint.activate([
            scrim.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrim.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrim.topAnchor.constraint(equalTo: view.topAnchor),
            scrim.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            calendar.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 10),
            calendar.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -10),
            calendar.topAnchor.constraint(equalTo: panel.topAnchor, constant: 10),
            calendar.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -10),

            panel.topAnchor.constraint(equalTo: anchor.bottomAnchor, constant: 6),
            panel.trailingAnchor.constraint(
                lessThanOrEqualTo: view.trailingAnchor,
                constant: -TaskDetailViewMetrics.horizontalInset
            ),
            panel.leadingAnchor.constraint(
                greaterThanOrEqualTo: view.leadingAnchor,
                constant: TaskDetailViewMetrics.horizontalInset
            )
        ])

        // Prefer right-alignment with the calendar button, but let the
        // inset constraints above win if that would overflow the popover.
        let preferredTrailing = panel.trailingAnchor.constraint(equalTo: anchor.trailingAnchor)
        preferredTrailing.priority = .defaultHigh
        preferredTrailing.isActive = true

        calendarOverlay = scrim
        calendarPicker = calendar
        calendarField = field
        view.window?.makeFirstResponder(calendar)
    }

    func closeCalendar() {
        guard let overlay = calendarOverlay else { return }
        overlay.removeFromSuperview()
        calendarOverlay = nil
        calendarPicker = nil
        calendarField = nil
    }

    @objc private func calendarChanged(_ sender: NSDatePicker) {
        calendarField?.choose(sender.dateValue)
        closeCalendar()
    }

    /// Whether the user set, moved or cleared the deadline. An untouched one
    /// is not saved, so a change made elsewhere meanwhile survives.
    private var changesDeadline: Bool {
        TaskDetailDeadline.isChanged(from: originalDeadline, to: deadlineField.date)
    }

    /// Google refused the deadline, and the error strip says why: nothing was
    /// saved, so the editor stays open with every edit in it.
    private func keepEditingAfterRefusedDeadline() {
        isClosing = false
        isClosingFromReturn = false
        // A move that was waiting for the save did not happen.
        if let index = listPopup.itemArray.firstIndex(where: {
            $0.representedObject as? String == pane.selectedListId
        }) {
            listPopup.selectItem(at: index)
        }
    }

    /// The task as "Done" would save it: as it was opened, with the title,
    /// notes, and dates in the fields. Shared by save and move so the two
    /// cannot drift.
    private func editedTaskFromFields() -> TaskItem {
        var edited = openedTask
        edited.title = TaskDetailEditing.effectiveTitle(
            fieldText: titleField.stringValue,
            existingTitle: openedTask.title
        )
        let notes = currentNotesText.trimmingCharacters(in: .whitespacesAndNewlines)
        if notes != (openedTask.notes ?? "").trimmingCharacters(in: .whitespacesAndNewlines) {
            edited.notes = notes.isEmpty ? nil : notes
        }
        if dueDateField.date != openedTask.dueDate {
            edited = TaskDetailDueDateState(date: dueDateField.date).applying(to: edited)
        }
        if changesDeadline {
            edited.deadlineDate = deadlineField.date
        }
        return edited
    }

    /// The title stays one paragraph (#33): Return is Done, and the
    /// line-break commands that would put a newline in it do nothing.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard control === titleField else { return false }
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            // A second Return (or a held key's repeat) while the save is in
            // flight is swallowed rather than sent as a second save.
            if !isClosing {
                isClosingFromReturn = true
                saveTask()
            }
            return true
        case #selector(NSResponder.insertLineBreak(_:)),
             #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
             #selector(NSResponder.insertParagraphSeparator(_:)):
            return true
        default:
            return false
        }
    }

    /// Internal so tests can save without clicking Done. Does nothing once
    /// Done, Return, Delete or a move has started closing the editor, so a
    /// second press never sends a second, out-of-order save.
    @objc func saveTask() {
        guard !isClosing else { return }
        let updatedTask = editedTaskFromFields()
        let baseline = savedBaseline()
        isClosing = true
        Task { [appState, pane, onDismiss, changesDeadline, baseline] in
            let outcome = await appState.updateTask(
                updatedTask,
                openedAs: baseline,
                changesDeadline: changesDeadline,
                in: pane
            )
            if outcome == .deadlineRefused {
                self.keepEditingAfterRefusedDeadline()
                return
            }
            onDismiss()
        }
    }

    /// The trash button: asks on the popover's question card, because a
    /// deleted task can't be brought back.
    private func askToDeleteTask() {
        guard !isClosing else { return }
        closeCalendar()
        let listID = pane.selectedListId
        let alert = TaskDetailEditing.deleteAlert(
            title: TaskDetailEditing.effectiveTitle(fieldText: titleField.stringValue, existingTitle: task.title),
            subtaskCount: appState.subtasks(of: task.id, in: pane).count
        )
        appState.alerts.present(alert) { [weak self] button in
            // A refresh can move the pane to another list meanwhile, where
            // this task isn't.
            guard let self, button.role == .destructive, pane.selectedListId == listID else { return }
            deleteTask()
        }
    }

    /// Deletes without asking: Delete was pressed on the card. Internal so
    /// tests can start a delete directly.
    func deleteTask() {
        guard !isClosing else { return }
        let task = task
        isClosing = true
        Task { [appState, pane, onDismiss] in
            await appState.deleteTask(task, in: pane)
            onDismiss()
        }
    }

    private func addSubtask() {
        guard let field = addSubtaskField else { return }
        let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        field.stringValue = ""
        Task { [appState, pane, task] in
            await appState.addSubtask(title: title, parentId: task.id, in: pane)
        }
    }
}

/// The controls of one date row in the editor: Set, or a typed date with a
/// calendar button and Clear. The due date and the deadline each have one.
@MainActor
final class TaskDetailDateField: NSObject {
    let controls = NSStackView()
    private(set) weak var picker: NSDatePicker?
    private(set) weak var calendarButton: NSButton?
    private(set) weak var clearButton: NSButton?
    /// The day Set starts from.
    var defaultDate: () -> Date = { Date() }
    var onToggleCalendar: ((TaskDetailDateField) -> Void)?
    /// Called before the controls are replaced, which an open calendar is
    /// anchored to.
    var onRebuild: (() -> Void)?

    private var state: TaskDetailDueDateState
    private let calendarLabel: String

    /// The chosen day, including one typed but not committed yet. Nil when unset.
    var date: Date? {
        guard state.isEnabled else { return nil }
        return picker?.dateValue ?? state.selection
    }

    init(date: Date?, calendarLabel: String) {
        state = TaskDetailDueDateState(date: date)
        self.calendarLabel = calendarLabel
        super.init()
        controls.orientation = .horizontal
        controls.alignment = .centerY
        controls.spacing = 6
        render()
    }

    /// Writes into the existing picker instead of rebuilding the row, so the
    /// picker instance and first-responder status survive.
    func choose(_ date: Date) {
        state.selection = date
        picker?.dateValue = date
    }

    /// Rebuilt only at load and when the user sets or clears the date. Task
    /// updates must not reach these controls so the picker instance,
    /// in-progress typing, and first-responder status survive background
    /// refreshes.
    private func render() {
        onRebuild?()
        controls.arrangedSubviews.forEach { view in
            controls.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        guard state.isEnabled else {
            picker = nil
            calendarButton = nil
            clearButton = nil
            let setButton = NSButton(title: "Set", target: self, action: #selector(setDate))
            setButton.controlSize = .small
            setButton.bezelStyle = .rounded
            controls.addArrangedSubview(setButton)
            return
        }

        let picker = NSDatePicker()
        picker.datePickerElements = .yearMonthDay
        picker.datePickerStyle = .textFieldAndStepper
        picker.controlSize = .small
        picker.dateValue = state.selection
        picker.target = self
        picker.action = #selector(pickerChanged(_:))
        controls.addArrangedSubview(picker)
        self.picker = picker

        let calendarButton = NSButton(
            image: NSImage(systemSymbolName: "calendar", accessibilityDescription: calendarLabel) ?? NSImage(),
            target: self,
            action: #selector(toggleCalendar)
        )
        calendarButton.bezelStyle = .texturedRounded
        calendarButton.controlSize = .small
        calendarButton.imagePosition = .imageOnly
        calendarButton.setAccessibilityLabel(calendarLabel)
        calendarButton.toolTip = calendarLabel
        controls.addArrangedSubview(calendarButton)
        self.calendarButton = calendarButton

        let clearButton = NSButton(title: "Clear", target: self, action: #selector(clearDate))
        clearButton.isBordered = false
        clearButton.controlSize = .small
        clearButton.contentTintColor = .controlAccentColor
        controls.addArrangedSubview(clearButton)
        self.clearButton = clearButton
    }

    /// Internal so tests can press Set.
    @objc func setDate() {
        state.enable(defaultDate: defaultDate())
        render()
    }

    @objc private func clearDate() {
        state.clear()
        render()
    }

    @objc private func pickerChanged(_ sender: NSDatePicker) {
        state.selection = sender.dateValue
    }

    @objc private func toggleCalendar() {
        onToggleCalendar?(self)
    }
}

/// Transparent full-bleed layer behind the date rows' calendar. It stays inside
/// the detail view's own window so dismissing the calendar never reads as a
/// click outside the status item popover. Clicks that the calendar itself does
/// not consume land here and close it.
@MainActor
final class TaskDetailCalendarScrimView: NSView {
    var onClickOutside: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onClickOutside?()
    }

    override func rightMouseDown(with event: NSEvent) {
        onClickOutside?()
    }
}

/// One subtask in the editor. The circle toggles completion; a click
/// anywhere else on the row opens the subtask's own editor (#15).
@MainActor
final class TaskDetailSubtaskRow: NSView {
    let taskID: String
    let title: String
    private let onOpen: () -> Void
    private weak var toggle: NSButton?

    private let textScale: CGFloat

    init(
        task: TaskItem,
        textScale: CGFloat = 1,
        onToggle: @escaping () -> Void,
        onOpen: @escaping () -> Void
    ) {
        self.textScale = textScale
        self.taskID = task.id
        self.title = task.title
        self.onOpen = onOpen
        super.init(frame: .zero)
        setup(task: task, onToggle: onToggle)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func performOpen() {
        onOpen()
    }

    /// VoiceOver's press (VO+Space) opens the subtask, like a click. The row
    /// stays a group so VoiceOver still reaches its completion toggle.
    override func accessibilityPerformPress() -> Bool {
        performOpen()
        return true
    }

    /// Clicks on the title or the empty space land on the row itself rather
    /// than the label, so the whole row reads as one target. The toggle keeps
    /// its own clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if let toggle, hit === toggle || hit.isDescendant(of: toggle) {
            return hit
        }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        // Handled on mouse up so a press dragged off the row cancels.
    }

    override func mouseUp(with event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        guard bounds.contains(location) else { return }
        performOpen()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    private func setup(task: TaskItem, onToggle: @escaping () -> Void) {
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = "Edit subtask"
        // A group, so VoiceOver still reaches the toggle; opening the editor
        // is offered as a custom action on the row.
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(task.title)
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "Edit subtask") { [weak self] in
                self?.performOpen()
                return self != nil
            }
        ])
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: (TaskDetailViewMetrics.subtaskRowHeight * textScale).rounded())
        ])

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        addSubview(stack)
        TaskMenuAppKit.pin(
            stack,
            to: self,
            insets: NSEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        )

        let toggle = TaskMenuActionButton(
            symbolName: task.isCompleted ? "checkmark.circle.fill" : "circle",
            pointSize: 16 * textScale,
            accessibilityDescription: task.isCompleted ? "Mark incomplete" : "Mark complete",
            onPress: onToggle
        )
        self.toggle = toggle
        toggle.contentTintColor = task.isCompleted ? .controlAccentColor : .secondaryLabelColor
        toggle.usesPointingHandCursor = true
        NSLayoutConstraint.activate([
            toggle.widthAnchor.constraint(equalToConstant: 22 * textScale),
            toggle.heightAnchor.constraint(equalToConstant: 22 * textScale)
        ])
        stack.addArrangedSubview(toggle)

        let label = TaskMenuAppKit.label(
            task.title,
            font: .systemFont(ofSize: 12.5 * textScale),
            color: task.isCompleted ? .tertiaryLabelColor : .labelColor
        )
        if task.isCompleted {
            let attributed = NSMutableAttributedString(
                string: task.title,
                attributes: [.font: NSFont.systemFont(ofSize: 12.5 * textScale)]
            )
            attributed.addAttribute(
                .strikethroughStyle,
                value: NSUnderlineStyle.single.rawValue,
                range: NSRange(location: 0, length: attributed.length)
            )
            attributed.addAttribute(
                .foregroundColor,
                value: NSColor.tertiaryLabelColor,
                range: NSRange(location: 0, length: attributed.length)
            )
            label.attributedStringValue = attributed
        }
        // The row's label already names the subtask; don't read it twice.
        label.setAccessibilityElement(false)
        stack.addArrangedSubview(label)
        stack.addArrangedSubview(TaskMenuAppKit.spacer())

        let chevron = NSImageView()
        chevron.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        chevron.contentTintColor = .tertiaryLabelColor
        chevron.setAccessibilityElement(false)
        stack.addArrangedSubview(chevron)
    }
}

@MainActor
private final class TaskDetailFlippedDocumentView: NSView {
    override var isFlipped: Bool {
        true
    }
}

/// Rounded inset background for the detail meta rows; reapplies its
/// layer colors on appearance changes so light/dark switches stay correct.
@MainActor
final class TaskDetailGroupBoxView: NSStackView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        applyBackgroundColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBackgroundColors()
    }

    /// Layer colors are resolved CGColors; reapply them when the effective
    /// appearance changes so light/dark switches don't leave stale colors.
    private func applyBackgroundColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.cgColor
            layer?.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.42).cgColor
        }
    }
}

enum TaskDetailEditing {
    /// The question asked before deleting a task. Google deletes its subtasks
    /// with it, so it says how many there are, completed ones included.
    static func deleteAlert(title: String, subtaskCount: Int) -> InAppAlert {
        let noUndo = "This can't be undone."
        let subtasks = switch subtaskCount {
        case 0: ""
        case 1: "Its subtask will be deleted too. "
        default: "Its \(subtaskCount) subtasks will be deleted too. "
        }
        return InAppAlert(
            icon: .warning,
            title: title.isEmpty ? "Delete this task?" : "Delete “\(title)”?",
            message: subtasks + noUndo,
            buttons: [.cancel, InAppAlert.Button(title: "Delete", role: .destructive)]
        )
    }

    /// Returns the title to save: the trimmed field text, or the existing title
    /// when the field trims to empty (matching the quick-add field's no-empty rule).
    static func effectiveTitle(fieldText: String, existingTitle: String) -> String {
        let trimmed = fieldText.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? existingTitle : trimmed
    }

    /// Clamps a scroll offset to the valid range for the current document,
    /// where the max offset is `documentHeight - visibleHeight` with a floor of 0.
    static func clampedScrollOffset(
        _ offset: CGFloat,
        documentHeight: CGFloat,
        visibleHeight: CGFloat
    ) -> CGFloat {
        let maxOffset = max(documentHeight - visibleHeight, 0)
        return min(max(offset, 0), maxOffset)
    }
}

/// The editor's root view. A click on empty space takes focus here, off any
/// field, so Escape still reaches the editor (its controller follows this
/// view in the responder chain) and goes back.
@MainActor
final class TaskDetailRootView: NSStackView {
    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
    }
}

/// How the editor shows the notes (#42).
enum TaskDetailNotesMode: Equatable, Sendable {
    case view
    case edit
}

/// Carries a format through `NSMenuItem.representedObject`.
private final class TaskDetailNotesFormatBox: NSObject {
    let format: TaskDetailNotesFormat
    init(_ format: TaskDetailNotesFormat) {
        self.format = format
    }
}

/// The notes text view: formatting shortcuts reach it before the menu bar.
@MainActor
final class MarkdownNotesTextView: NSTextView {
    var onKeyEquivalent: ((NSEvent) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, isEditable, onKeyEquivalent?(event) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// The editor's header row; reports its width after each layout so the
/// format buttons can fit it.
@MainActor
final class TaskDetailHeaderView: NSView {
    var onLayout: ((CGFloat) -> Void)?

    override func layout() {
        super.layout()
        onLayout?(bounds.width)
    }
}
