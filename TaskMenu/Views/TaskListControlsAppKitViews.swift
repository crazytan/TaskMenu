import AppKit

@MainActor
final class TaskListHeaderView: NSView {
    var onSelectList: ((String) -> Void)?
    var onOpenSettings: (() -> Void)?
    var onRefresh: (() -> Void)?
    var onSignOut: (() -> Void)?
    var onSelectSortOrder: ((TaskSortOrder) -> Void)?
    /// "Reverse order" was chosen; the receiver flips the pane's reverse flag.
    var onToggleSortReversed: (() -> Void)?
    /// "New List…" was chosen from the list picker.
    var onBeginNewList: (() -> Void)?
    /// Enter in the inline new-list field with a trimmed, non-empty title.
    var onCommitNewList: ((String) -> Void)?
    /// Escape or an empty Enter in the inline new-list field.
    var onCancelNewList: (() -> Void)?
    /// "Rename List …" was chosen from the "…" menu.
    var onBeginRenameList: (() -> Void)?
    /// Enter in the rename field with a trimmed title that differs from the
    /// list's current one.
    var onCommitRenameList: ((String) -> Void)?
    /// Escape, or Enter with a blank or unchanged title, in the rename field.
    var onCancelRenameList: (() -> Void)?
    /// "Delete List …" was chosen from the "…" menu.
    var onRequestDeleteList: (() -> Void)?
    /// "Delete" in the header's confirmation.
    var onConfirmDeleteList: (() -> Void)?
    /// "Cancel", Return or Escape in the header's confirmation.
    var onCancelDeleteList: (() -> Void)?
    /// Retitles the sign-out item, which leaves the demo instead.
    var isDemoMode = false
    /// Selected state of the two-column layout button.
    var isSideBySideEnabled = false {
        didSet { updateLayoutButton() }
    }
    /// The two-column layout button was pressed.
    var onToggleSideBySide: (() -> Void)?
    /// Current sort, reflected as the checkmark in the sort button's menu.
    private var sortOrder: TaskSortOrder = .myOrder
    /// Current reverse flag, reflected as the "Reverse order" checkmark.
    private var isSortReversed = false

    private let listPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    /// Hosts both the list picker and the inline new-list field so hiding one
    /// never detaches it from the layout (an `NSStackView` drops hidden
    /// arranged subviews, which would change the header height).
    private let listSwitcherContainer = NSView()
    private let newListContainer = NSView()
    private let newListField = TaskMenuTextField(placeholder: "List name")
    private weak var newListMenuItem: NSMenuItem?
    /// Active while composing: asks for more width than the header has at a
    /// priority just above the picker's hugging, so the field grows to fill
    /// what the buttons leave instead of hugging the hidden picker's title.
    private var newListExpandConstraint: NSLayoutConstraint?
    /// What the inline field is for: naming a new list, or renaming the one
    /// shown.
    private enum ComposerMode: Equatable {
        case none
        case newList
        case rename(listID: String, originalTitle: String)

        /// Whether `other` is the same edit, though perhaps of a list that
        /// got another title meanwhile.
        func isSameEdit(as other: ComposerMode) -> Bool {
            if case let .rename(listID, _) = self, case let .rename(otherListID, _) = other {
                return listID == otherListID
            }
            return self == other
        }
    }

    /// Last rendered composer state; visibility and the field's text only
    /// change on transitions so background re-renders never clear typing.
    private var composerMode = ComposerMode.none
    /// The list the "…" menu's Rename and Delete items name, nil without one.
    private var menuListTitle: String?
    private var canRenameList = true
    /// Off while lists can't be created (read-only); `newListNote` says why.
    private var canCreateList = true
    private var newListNote: String?
    private var canDeleteList = false
    private var isDefaultList = false
    /// Replaces the header row while a delete waits for confirmation.
    private let deleteConfirmationView = TaskListDeleteConfirmationView()
    private let mainRow = NSView()
    /// Selected list from the last render, restored after "New List…" moves
    /// the popup's selection onto itself.
    private var lastSelectedListID: String?
    private let refreshButton = TaskMenuActionButton(
        symbolName: "arrow.clockwise",
        pointSize: 14,
        weight: .medium,
        accessibilityDescription: "Refresh tasks"
    )
    private let sortButton = TaskMenuActionButton(
        symbolName: "arrow.up.arrow.down",
        pointSize: 13,
        weight: .medium,
        accessibilityDescription: "Sort tasks"
    )
    private let layoutButton = TaskMenuActionButton(
        symbolName: "rectangle.split.2x1",
        pointSize: 14,
        weight: .medium,
        accessibilityDescription: "Two lists side by side"
    )
    private let overflowButton = TaskMenuActionButton(
        symbolName: "ellipsis",
        pointSize: 15,
        weight: .semibold,
        accessibilityDescription: "More actions"
    )
    private let refreshSpinner = NSProgressIndicator()
    private var refreshSpinnerStopTask: Task<Void, Never>?
    private var representedListIDs: [Int: String] = [:]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func render(
        listTitle: String,
        taskLists: [TaskList],
        selectedListID: String?,
        sortOrder: TaskSortOrder,
        isSortReversed: Bool = false,
        isLoading: Bool,
        isComposingNewList: Bool = false,
        isRenamingList: Bool = false,
        canCreateList: Bool = true,
        newListNote: String? = nil,
        canRenameList: Bool = true,
        canDeleteList: Bool = false,
        isDefaultList: Bool = false,
        deleteConfirmation: TaskListDeletionSummary? = nil
    ) {
        self.sortOrder = sortOrder
        self.isSortReversed = isSortReversed
        updateSortButton()
        lastSelectedListID = selectedListID
        menuListTitle = taskLists.first { $0.id == selectedListID }?.title
        self.canRenameList = canRenameList
        self.canCreateList = canCreateList
        self.newListNote = newListNote
        self.canDeleteList = canDeleteList
        self.isDefaultList = isDefaultList
        rebuildListMenu(taskLists: taskLists, selectedListID: selectedListID)
        listPopup.attributedTitle = headerTitle(listTitle: listTitle)
        // The menu always ends with "New List…", so the picker stays usable
        // with one list, or none.
        listPopup.isEnabled = true
        let mode: ComposerMode = if isRenamingList, let selectedListID, let menuListTitle {
            .rename(listID: selectedListID, originalTitle: menuListTitle)
        } else if isComposingNewList {
            .newList
        } else {
            .none
        }
        if mode.isSameEdit(as: composerMode) {
            // Renamed elsewhere (the other pane) meanwhile: follow the new
            // title only while nothing was typed.
            if case let .rename(_, newTitle) = mode,
               case let .rename(_, oldTitle) = composerMode,
               newTitle != oldTitle,
               newListField.stringValue == oldTitle {
                newListField.stringValue = newTitle
            }
            composerMode = mode
        } else {
            composerMode = mode
            let isComposing = mode != .none
            listPopup.isHidden = isComposing
            newListContainer.isHidden = !isComposing
            newListExpandConstraint?.isActive = isComposing
            if case let .rename(_, originalTitle) = mode {
                newListField.stringValue = originalTitle
                newListField.setAccessibilityLabel("List name")
            } else {
                newListField.stringValue = ""
                newListField.setAccessibilityLabel("New list name")
            }
            if isComposing {
                focusNewListField(selectingAll: mode != .newList)
            }
        }
        renderDeleteConfirmation(deleteConfirmation)
        refreshButton.isEnabled = !isLoading
        if isLoading {
            showRefreshSpinner()
        } else {
            hideRefreshSpinnerAfterMinimumDelay()
        }
    }

    var isRefreshEnabled: Bool { refreshButton.isEnabled }
    /// For tests: the list picker's "New List…" item.
    var newListMenuItemForTesting: NSMenuItem? { newListMenuItem }
    /// For tests: what a click on the Refresh button does.
    func pressRefresh() { refreshButton.onPress?() }

    private func setup() {
        translatesAutoresizingMaskIntoConstraints = false

        // The header row and the delete confirmation stack vertically; the
        // stack view drops whichever is hidden, so the header takes the
        // height of the one showing.
        let outerStack = NSStackView()
        outerStack.orientation = .vertical
        outerStack.alignment = .width
        outerStack.spacing = 0
        addSubview(outerStack)
        TaskMenuAppKit.pin(outerStack, to: self)

        mainRow.translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        mainRow.addSubview(stack)
        TaskMenuAppKit.pin(
            stack,
            to: mainRow,
            insets: NSEdgeInsets(top: 9, left: 10, bottom: 8, right: 10)
        )
        outerStack.addArrangedSubview(mainRow)
        deleteConfirmationView.isHidden = true
        deleteConfirmationView.onCancel = { [weak self] in
            self?.onCancelDeleteList?()
        }
        deleteConfirmationView.onConfirm = { [weak self] in
            self?.onConfirmDeleteList?()
        }
        outerStack.addArrangedSubview(deleteConfirmationView)
        // `.width` alignment alone lets the question hug its text and sit
        // flush right, so both rows are pinned to the header's full width.
        NSLayoutConstraint.activate([
            mainRow.widthAnchor.constraint(equalTo: outerStack.widthAnchor),
            deleteConfirmationView.widthAnchor.constraint(equalTo: outerStack.widthAnchor)
        ])

        listPopup.isBordered = false
        listPopup.font = .systemFont(ofSize: 14)
        listPopup.controlSize = .regular
        listPopup.target = self
        listPopup.action = #selector(listSelectionChanged(_:))
        listPopup.translatesAutoresizingMaskIntoConstraints = false
        listPopup.setContentHuggingPriority(.defaultLow, for: .horizontal)
        listPopup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        listPopup.toolTip = "Switch task list"
        listPopup.setAccessibilityLabel("Task list")

        listSwitcherContainer.translatesAutoresizingMaskIntoConstraints = false
        listSwitcherContainer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        listSwitcherContainer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        listSwitcherContainer.addSubview(listPopup)
        TaskMenuAppKit.pin(listPopup, to: listSwitcherContainer)
        let expand = listSwitcherContainer.widthAnchor.constraint(equalToConstant: 10_000)
        expand.priority = .defaultLow + 10
        newListExpandConstraint = expand
        setupNewListComposer()
        stack.addArrangedSubview(listSwitcherContainer)

        stack.addArrangedSubview(TaskMenuAppKit.spacer())
        stack.addArrangedSubview(refreshControlContainer())
        stack.addArrangedSubview(headerIconContainer(layoutButton))
        stack.addArrangedSubview(headerIconContainer(sortButton))
        stack.addArrangedSubview(headerIconContainer(overflowButton))

        refreshButton.onPress = { [weak self] in
            self?.showRefreshSpinner()
            self?.onRefresh?()
        }
        layoutButton.setButtonType(.pushOnPushOff)
        layoutButton.setAccessibilityLabel("Two lists side by side")
        updateLayoutButton()
        layoutButton.onPress = { [weak self] in
            self?.onToggleSideBySide?()
        }
        sortButton.setAccessibilityLabel("Sort tasks")
        sortButton.onPress = { [weak self] in
            self?.showSortMenu()
        }
        overflowButton.onPress = { [weak self] in
            self?.showOverflowMenu()
        }
    }

    private func updateLayoutButton() {
        layoutButton.state = isSideBySideEnabled ? .on : .off
        layoutButton.image = TaskMenuAppKit.symbol(
            isSideBySideEnabled ? "rectangle.split.2x1.fill" : "rectangle.split.2x1",
            pointSize: 14,
            weight: .medium,
            accessibilityDescription: "Two lists side by side"
        )
        layoutButton.contentTintColor = isSideBySideEnabled ? .controlAccentColor : .secondaryLabelColor
        layoutButton.toolTip = isSideBySideEnabled ? "Show one list" : "Show two lists side by side"
    }

    /// Tints the sort button whenever the list is not in plain My order, so a
    /// reordered list is recognizable without opening the menu, and names the
    /// current sort in its tooltip.
    private func updateSortButton() {
        let isDefault = sortOrder == .myOrder && !isSortReversed
        // nil keeps the same tint as the neighbouring header buttons.
        sortButton.contentTintColor = isDefault ? nil : .controlAccentColor
        sortButton.toolTip = isSortReversed
            ? "Sorted by \(sortOrder.displayName), reversed"
            : "Sorted by \(sortOrder.displayName)"
    }

    /// The inline field that replaces the picker while a list is being named.
    /// It sits inside `listSwitcherContainer` at a fixed height so the header
    /// keeps the picker's height whichever of the two is showing.
    private func setupNewListComposer() {
        newListContainer.wantsLayer = true
        newListContainer.layer?.cornerRadius = 7
        newListContainer.layer?.borderWidth = 1
        newListContainer.translatesAutoresizingMaskIntoConstraints = false
        newListContainer.isHidden = true
        applyBackgroundColors()

        newListField.font = .systemFont(ofSize: 13)
        newListField.setAccessibilityLabel("New list name")
        newListField.onCommit = { [weak self] _ in
            self?.commitNewList()
        }
        newListField.onEscape = { [weak self] in
            self?.cancelComposer()
        }
        newListContainer.addSubview(newListField)
        TaskMenuAppKit.pin(
            newListField,
            to: newListContainer,
            insets: NSEdgeInsets(top: 2, left: 8, bottom: 2, right: 8)
        )

        listSwitcherContainer.addSubview(newListContainer)
        NSLayoutConstraint.activate([
            newListContainer.leadingAnchor.constraint(equalTo: listSwitcherContainer.leadingAnchor),
            newListContainer.trailingAnchor.constraint(equalTo: listSwitcherContainer.trailingAnchor),
            newListContainer.centerYAnchor.constraint(equalTo: listSwitcherContainer.centerYAnchor),
            newListContainer.heightAnchor.constraint(equalToConstant: 24)
        ])
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBackgroundColors()
    }

    /// Layer colors are resolved CGColors; reapply them when the effective
    /// appearance changes so light/dark switches don't leave stale colors.
    private func applyBackgroundColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            newListContainer.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.7).cgColor
            newListContainer.layer?.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.62).cgColor
        }
    }

    /// Deferred so the field is in the window before it claims first responder.
    /// Re-entering an active editing session would select the existing text,
    /// and a composer closed again before this runs must not take focus while
    /// hidden. A rename starts with the whole title selected, so typing
    /// replaces it.
    private func focusNewListField(selectingAll: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.composerMode != .none, let window = self.window else { return }
            if let editor = self.newListField.currentEditor(), window.firstResponder === editor {
                return
            }
            window.makeFirstResponder(self.newListField)
            if selectingAll {
                self.newListField.currentEditor()?.selectAll(nil)
            } else {
                // Typing goes after anything already there.
                let end = self.newListField.stringValue.utf16.count
                self.newListField.currentEditor()?.selectedRange = NSRange(location: end, length: 0)
            }
        }
    }

    /// Enter in the inline field. A blank title, or a rename that keeps the
    /// current one, cancels instead.
    private func commitNewList() {
        let title = newListField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        switch composerMode {
        case .none:
            return
        case .newList:
            guard !title.isEmpty else {
                onCancelNewList?()
                return
            }
            onCommitNewList?(title)
        case let .rename(_, originalTitle):
            guard !title.isEmpty, title != originalTitle else {
                onCancelRenameList?()
                return
            }
            onCommitRenameList?(title)
        }
    }

    private func cancelComposer() {
        switch composerMode {
        case .none:
            return
        case .newList:
            onCancelNewList?()
        case .rename:
            onCancelRenameList?()
        }
    }

    /// Swaps the header row for the confirmation, or back. The confirmation
    /// takes focus so Return and Escape reach it rather than the quick-add
    /// field.
    private func renderDeleteConfirmation(_ summary: TaskListDeletionSummary?) {
        let wasShowing = !deleteConfirmationView.isHidden
        if let summary {
            deleteConfirmationView.render(summary)
        }
        guard (summary != nil) != wasShowing else { return }
        mainRow.isHidden = summary != nil
        deleteConfirmationView.isHidden = summary == nil
        deleteConfirmationView.setDefaultButtonEnabled(summary != nil)
        if summary != nil {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.deleteConfirmationView.isHidden else { return }
                self.window?.makeFirstResponder(self.deleteConfirmationView)
            }
        }
    }

    private func rebuildListMenu(
        taskLists: [TaskList],
        selectedListID: String?
    ) {
        representedListIDs = [:]
        let menu = NSMenu()
        menu.autoenablesItems = false

        for list in taskLists {
            let item = NSMenuItem(title: list.title, action: nil, keyEquivalent: "")
            item.target = self
            item.action = #selector(listMenuItemSelected(_:))
            item.state = list.id == selectedListID ? .on : .off
            item.representedObject = list.id
            menu.addItem(item)
        }

        if !taskLists.isEmpty {
            menu.addItem(.separator())
        }
        // `representedObject` stays nil so `listSelectionChanged(_:)` never
        // treats it as a list; it is matched by identity instead.
        let newListItem = NSMenuItem(title: "New List…", action: #selector(newListMenuItemSelected(_:)), keyEquivalent: "")
        newListItem.target = self
        newListItem.isEnabled = canCreateList
        if !canCreateList {
            newListItem.subtitle = newListNote
        }
        menu.addItem(newListItem)
        newListMenuItem = newListItem

        listPopup.menu = menu
        if let selectedIndex = taskLists.firstIndex(where: { $0.id == selectedListID }) {
            listPopup.selectItem(at: selectedIndex)
        }
    }

    private func headerTitle(listTitle: String) -> NSAttributedString {
        NSAttributedString(
            string: listTitle,
            attributes: [
                .font: NSFont.systemFont(ofSize: 14),
                .foregroundColor: NSColor.labelColor
            ]
        )
    }

    private func headerIconContainer(_ button: NSButton) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(button)
        NSLayoutConstraint.activate([
            container.widthAnchor.constraint(equalToConstant: 26),
            container.heightAnchor.constraint(equalToConstant: 24),
            button.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            button.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            button.widthAnchor.constraint(equalToConstant: 26),
            button.heightAnchor.constraint(equalToConstant: 24)
        ])
        return container
    }

    private func refreshControlContainer() -> NSView {
        refreshSpinner.style = .spinning
        refreshSpinner.controlSize = .small
        refreshSpinner.setAccessibilityLabel("Refreshing tasks")
        refreshSpinner.isDisplayedWhenStopped = false
        refreshSpinner.isHidden = true
        refreshSpinner.translatesAutoresizingMaskIntoConstraints = false

        let container = headerIconContainer(refreshButton)
        container.addSubview(refreshSpinner)
        NSLayoutConstraint.activate([
            refreshSpinner.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            refreshSpinner.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])
        return container
    }

    private func showRefreshSpinner() {
        refreshSpinnerStopTask?.cancel()
        refreshSpinnerStopTask = nil
        refreshButton.isHidden = true
        refreshSpinner.isHidden = false
        refreshSpinner.startAnimation(nil)
    }

    private func hideRefreshSpinnerAfterMinimumDelay() {
        guard !refreshSpinner.isHidden else { return }
        refreshSpinnerStopTask?.cancel()
        refreshSpinnerStopTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard let self, !Task.isCancelled else { return }
            self.refreshSpinner.stopAnimation(nil)
            self.refreshSpinner.isHidden = true
            self.refreshButton.isHidden = false
            self.refreshSpinnerStopTask = nil
        }
    }

    /// Builds the sort button's menu. Kept separate from `showSortMenu()` so
    /// tests can inspect the items without popping a tracking menu.
    func sortMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for order in TaskSortOrder.allCases {
            let item = ClosureMenuItem(title: order.displayName) { [weak self] in
                self?.onSelectSortOrder?(order)
            }
            item.state = order == sortOrder ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let reverseItem = ClosureMenuItem(title: "Reverse order") { [weak self] in
            self?.onToggleSortReversed?()
        }
        reverseItem.state = isSortReversed ? .on : .off
        menu.addItem(reverseItem)
        return menu
    }

    private func showSortMenu() {
        let menu = sortMenu()
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sortButton.bounds.height + 4), in: sortButton)
    }

    /// Builds the "…" menu. Kept separate from `showOverflowMenu()` so tests can
    /// inspect the items without popping a tracking menu.
    func overflowMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        menu.addItem(ClosureMenuItem(title: "Settings…") { [weak self] in
            self?.onOpenSettings?()
        })
        if let menuListTitle {
            menu.addItem(.separator())
            let renameItem = ClosureMenuItem(
                title: TaskListManagementPresentation.renameMenuTitle(listTitle: menuListTitle)
            ) { [weak self] in
                self?.onBeginRenameList?()
            }
            // Off while the list is read-only (saved tasks shown offline).
            renameItem.isEnabled = canRenameList
            menu.addItem(renameItem)
            let deleteItem = ClosureMenuItem(
                title: TaskListManagementPresentation.deleteMenuTitle(listTitle: menuListTitle)
            ) { [weak self] in
                self?.onRequestDeleteList?()
            }
            deleteItem.isEnabled = canDeleteList && !isDefaultList
            if isDefaultList {
                deleteItem.subtitle = TaskListManagementPresentation.defaultListDeleteNote
            }
            menu.addItem(deleteItem)
            menu.addItem(.separator())
        }
        menu.addItem(ClosureMenuItem(title: isDemoMode ? "Exit demo" : "Sign out") { [weak self] in
            self?.onSignOut?()
        })
        menu.addItem(ClosureMenuItem(title: "Quit") {
            NSApplication.shared.terminate(nil)
        })
        return menu
    }

    private func showOverflowMenu() {
        let menu = overflowMenu()
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: overflowButton.bounds.height + 4), in: overflowButton)
    }

    @objc private func listSelectionChanged(_ sender: NSPopUpButton) {
        if let listID = sender.selectedItem?.representedObject as? String {
            onSelectList?(listID)
        } else if let selectedItem = sender.selectedItem, selectedItem === newListMenuItem {
            // AppKit may dispatch through the item's action, the popup's
            // action, or both; the controller side is idempotent.
            beginNewList()
        }
    }

    @objc private func listMenuItemSelected(_ sender: NSMenuItem) {
        guard let listID = sender.representedObject as? String else { return }
        onSelectList?(listID)
    }

    @objc private func newListMenuItemSelected(_ sender: NSMenuItem) {
        beginNewList()
    }

    private func beginNewList() {
        // The popup just moved its selection to "New List…"; put it back on
        // the current list so nothing flashes when the picker returns.
        if let lastSelectedListID,
           let index = listPopup.itemArray.firstIndex(where: { ($0.representedObject as? String) == lastSelectedListID }) {
            listPopup.selectItem(at: index)
        } else {
            listPopup.select(nil)
        }
        guard canCreateList else { return }
        onBeginNewList?()
    }
}

/// The header's "Delete …?" question: what the list holds, Cancel as the
/// default button, and a destructive Delete. Return and Escape cancel; only a
/// click on Delete deletes.
@MainActor
final class TaskListDeleteConfirmationView: NSView {
    var onCancel: (() -> Void)?
    var onConfirm: (() -> Void)?

    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let deleteButton = NSButton(title: "Delete", target: nil, action: nil)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    func render(_ summary: TaskListDeletionSummary) {
        titleLabel.stringValue = TaskListManagementPresentation.deleteConfirmationTitle(for: summary)
        detailLabel.stringValue = TaskListManagementPresentation.deleteConfirmationDetail(for: summary)
        setAccessibilityLabel(titleLabel.stringValue)
    }

    /// Return belongs to Cancel only while the question shows, so a hidden
    /// confirmation never claims the key from the rest of the window.
    func setDefaultButtonEnabled(_ enabled: Bool) {
        cancelButton.keyEquivalent = enabled ? "\r" : ""
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53, 36, 76: // Escape, Return, keypad Enter
            onCancel?()
        default:
            super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    private func setup() {
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.maximumNumberOfLines = 2
        detailLabel.font = .systemFont(ofSize: 12)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.maximumNumberOfLines = 2
        for label in [titleLabel, detailLabel] {
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            // Below the page stack's 260 edge constraints: a label hugging
            // its text at 250 would otherwise pull the whole header in from
            // the leading edge.
            label.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        }

        cancelButton.bezelStyle = .push
        cancelButton.controlSize = .small
        cancelButton.target = self
        cancelButton.action = #selector(cancelPressed)
        deleteButton.bezelStyle = .push
        deleteButton.controlSize = .small
        deleteButton.hasDestructiveAction = true
        deleteButton.bezelColor = .systemRed
        deleteButton.target = self
        deleteButton.action = #selector(deletePressed)

        let buttons = NSStackView(views: [TaskMenuAppKit.spacer(), cancelButton, deleteButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8

        let stack = NSStackView(views: [titleLabel, detailLabel, buttons])
        stack.orientation = .vertical
        // Full width, so the labels wrap instead of widening the popover.
        stack.alignment = .width
        stack.spacing = 4
        stack.setCustomSpacing(8, after: detailLabel)
        addSubview(stack)
        TaskMenuAppKit.pin(stack, to: self, insets: NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12))
        NSLayoutConstraint.activate([
            titleLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            detailLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        applyBackgroundColor()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBackgroundColor()
    }

    /// A light red wash marks the header as asking about something
    /// destructive; resolved per appearance like the other layer colors.
    private func applyBackgroundColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.systemRed.withAlphaComponent(0.08).cgColor
        }
    }

    @objc private func cancelPressed() {
        onCancel?()
    }

    @objc private func deletePressed() {
        onConfirm?()
    }
}

@MainActor
final class TaskQuickAddView: NSView {
    var onCommit: ((String) -> Void)?
    var onEscapeWithEmptyField: (() -> Void)?

    private let container = NSView()
    private let field = TaskMenuTextField(placeholder: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// `offlineHint`, when set, replaces the prompt and disables the field
    /// (saved tasks shown offline can't be changed).
    func render(listTitle: String, offlineHint: String? = nil, isEnabled: Bool = true) {
        field.placeholderString = offlineHint ?? "Add a task to \(listTitle)"
        field.isEnabled = isEnabled
    }

    var placeholder: String { field.placeholderString ?? "" }
    var isFieldEnabled: Bool { field.isEnabled }

    func focusField() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.field)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBackgroundColors()
    }

    /// Layer colors are resolved CGColors; reapply them when the effective
    /// appearance changes so light/dark switches don't leave stale colors.
    private func applyBackgroundColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.28).cgColor
            container.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.7).cgColor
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

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 7
        container.addSubview(stack)
        TaskMenuAppKit.pin(
            stack,
            to: container,
            insets: NSEdgeInsets(top: 5, left: 9, bottom: 5, right: 8)
        )

        let plus = NSImageView(image: TaskMenuAppKit.symbol("plus", pointSize: 12, weight: .medium) ?? NSImage())
        plus.contentTintColor = .tertiaryLabelColor
        plus.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            plus.widthAnchor.constraint(equalToConstant: 12),
            plus.heightAnchor.constraint(equalToConstant: 12)
        ])
        stack.addArrangedSubview(plus)

        field.font = .systemFont(ofSize: 13)
        field.setAccessibilityLabel("Add a task")
        field.onCommit = { [weak self] _ in
            self?.commit()
        }
        field.onEscape = { [weak self] in
            self?.handleEscape()
        }
        stack.addArrangedSubview(field)

        addSubview(container)
        TaskMenuAppKit.pin(
            container,
            to: self,
            insets: NSEdgeInsets(top: 9, left: 10, bottom: 9, right: 10)
        )
    }

    private func commit() {
        let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        field.stringValue = ""
        onCommit?(title)
        focusField()
    }

    private func handleEscape() {
        if field.stringValue.isEmpty {
            onEscapeWithEmptyField?()
        } else {
            field.stringValue = ""
        }
    }
}

@MainActor
final class TaskSearchBarView: NSView {
    var onSearchTextChange: ((String) -> Void)?
    var onEscapeWithEmptyField: (() -> Void)?

    private let container = NSView()
    private let field = TaskMenuTextField(placeholder: "Filter tasks…")
    private let resultCountLabel = TaskMenuAppKit.label(
        "",
        font: .systemFont(ofSize: 11),
        color: .secondaryLabelColor
    )
    private let clearButton = TaskMenuActionButton(
        symbolName: "xmark.circle.fill",
        pointSize: 11,
        weight: .regular,
        accessibilityDescription: "Clear filter"
    )

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func render(searchText: String, isSearching: Bool, resultCount: Int) {
        if field.stringValue != searchText {
            field.stringValue = searchText
        }
        clearButton.isHidden = searchText.isEmpty
        resultCountLabel.isHidden = !isSearching
        resultCountLabel.stringValue = searchResultCountText(resultCount)
    }

    /// Mirrors `TaskQuickAddView.focusField()`. Making the field first responder
    /// selects any existing filter text, which is the expected ⌘F behavior.
    func focusField() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.field)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBackgroundColors()
    }

    /// Layer colors are resolved CGColors; reapply them when the effective
    /// appearance changes so light/dark switches don't leave stale colors.
    private func applyBackgroundColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            container.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.7).cgColor
            container.layer?.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.62).cgColor
        }
    }

    private func setup() {
        translatesAutoresizingMaskIntoConstraints = false

        container.wantsLayer = true
        container.layer?.cornerRadius = 7
        container.layer?.borderWidth = 1
        container.translatesAutoresizingMaskIntoConstraints = false
        applyBackgroundColors()

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 7
        container.addSubview(stack)
        TaskMenuAppKit.pin(
            stack,
            to: container,
            insets: NSEdgeInsets(top: 5, left: 9, bottom: 5, right: 8)
        )

        let magnifier = NSImageView(
            image: TaskMenuAppKit.symbol("magnifyingglass", pointSize: 12, weight: .medium) ?? NSImage()
        )
        magnifier.contentTintColor = .tertiaryLabelColor
        magnifier.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            magnifier.widthAnchor.constraint(equalToConstant: 12),
            magnifier.heightAnchor.constraint(equalToConstant: 12)
        ])
        stack.addArrangedSubview(magnifier)

        field.font = .systemFont(ofSize: 13)
        field.setAccessibilityLabel("Filter tasks")
        field.onChange = { [weak self] text in
            self?.onSearchTextChange?(text)
        }
        field.onEscape = { [weak self] in
            self?.handleEscape()
        }
        stack.addArrangedSubview(field)

        resultCountLabel.isHidden = true
        stack.addArrangedSubview(resultCountLabel)

        clearButton.refusesFirstResponder = true
        clearButton.contentTintColor = .secondaryLabelColor
        clearButton.isHidden = true
        clearButton.onPress = { [weak self] in
            self?.clear()
        }
        NSLayoutConstraint.activate([
            clearButton.widthAnchor.constraint(equalToConstant: 16),
            clearButton.heightAnchor.constraint(equalToConstant: 16)
        ])
        stack.addArrangedSubview(clearButton)

        addSubview(container)
        TaskMenuAppKit.pin(
            container,
            to: self,
            insets: NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        )
    }

    private func clear() {
        field.stringValue = ""
        onSearchTextChange?("")
    }

    private func handleEscape() {
        if field.stringValue.isEmpty {
            onEscapeWithEmptyField?()
        } else {
            clear()
        }
    }
}
