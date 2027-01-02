import AppKit

@MainActor
final class TaskListHeaderView: NSView, NSMenuDelegate {
    var onSelectList: ((String) -> Void)?
    var onSelectView: ((UUID) -> Void)?
    /// How many open tasks a list or a view has, for the picker; nil while
    /// that is not known.
    var openTaskCountOfList: ((String) -> Int?)?
    var openTaskCountOfView: ((UUID) -> Int?)?
    /// The picker opened. Refreshes what these two count.
    var onRefreshCounts: (() async -> Void)?
    var onOpenSettings: (() -> Void)?
    /// "Support TaskMenu…" was chosen from the "…" menu.
    var onOpenSupport: (() -> Void)?
    var onRefresh: (() -> Void)?
    var onSelectSortOrder: ((TaskSortOrder) -> Void)?
    /// "Reverse order" was chosen; the receiver flips the pane's reverse flag.
    var onToggleSortReversed: (() -> Void)?
    /// "New List…" was chosen from the list picker.
    var onBeginNewList: (() -> Void)?
    /// The account a "New List in …" item chose; nil with a single account.
    private(set) var newListAccountID: String?
    /// Enter in the inline new-list field with a trimmed, non-empty title.
    var onCommitNewList: ((String) -> Void)?
    /// Escape or an empty Enter in the inline new-list field.
    var onCancelNewList: (() -> Void)?
    /// "Rename List…" was chosen from the list picker.
    var onBeginRenameList: (() -> Void)?
    /// Enter in the rename field with a trimmed title that differs from the
    /// list's current one.
    var onCommitRenameList: ((String) -> Void)?
    /// Escape, or Enter with a blank or unchanged title, in the rename field.
    var onCancelRenameList: (() -> Void)?
    /// Asks before something typed is dropped; unset, it is dropped at once.
    var confirmDiscard: AlertService.ConfirmDiscard = { _, discard in discard() }
    /// "Delete List…" was chosen from the list picker.
    var onRequestDeleteList: (() -> Void)?
    /// Selected state of the two-column layout button.
    var isSideBySideEnabled = false {
        didSet { updateLayoutButton() }
    }
    /// The two-column layout button was pressed.
    var onToggleSideBySide: (() -> Void)?
    /// Whether the popover is pinned open.
    var isPinned = false {
        didSet { updatePinButton() }
    }
    /// The pin button was pressed.
    var onTogglePin: (() -> Void)?
    /// Current sort, reflected as the checkmark in the sort button's menu.
    private var sortOrder: TaskSortOrder = .myOrder
    /// Current reverse flag, reflected as the "Reverse order" checkmark.
    private var isSortReversed = false

    private let listPopup = ListPickerButton(frame: .zero, pullsDown: false)
    /// Hosts both the list picker and the inline new-list field so hiding one
    /// never detaches it from the layout (an `NSStackView` drops hidden
    /// arranged subviews, which would change the header height).
    private let listSwitcherContainer = NSView()
    private let newListContainer = NSView()
    private let newListField = TaskMenuTextField(placeholder: "List name")
    /// The picker's items that act instead of switching lists.
    private var newListMenuItems: [NSMenuItem] = []
    /// The picker's menu while its counts are being fetched.
    private weak var countingMenu: NSMenu?
    private weak var renameListMenuItem: NSMenuItem?
    private weak var deleteListMenuItem: NSMenuItem?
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
    /// Names still being typed when their field closed without an answer
    /// (another list, a task opened): back when it opens again. By the ID of
    /// the list being renamed, "" for a new one.
    private var unfinishedNames: [String: String] = [:]
    private var canRenameList = true
    private var canDeleteList = false
    private var isDefaultList = false
    /// Selected list from the last render, restored after "New List…",
    /// "Rename List…" or "Delete List…" moves the popup's selection onto itself.
    private var lastSelectedListID: String?
    private var lastSelectedViewID: UUID?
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
    private let pinButton = TaskMenuActionButton(
        symbolName: "pin",
        pointSize: 13,
        weight: .medium,
        accessibilityDescription: "Keep open"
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
        selectedViewID: UUID? = nil,
        views: [SavedView] = SettingsDefaults.views,
        sortOrder: TaskSortOrder,
        isSortReversed: Bool = false,
        isLoading: Bool,
        isComposingNewList: Bool = false,
        isRenamingList: Bool = false,
        canRenameList: Bool = true,
        canDeleteList: Bool = false,
        isDefaultList: Bool = false,
        pendingListIDs: Set<String> = [],
        accounts: [SignedInAccount] = []
    ) {
        self.sortOrder = sortOrder
        self.isSortReversed = isSortReversed
        updateSortButton()
        lastSelectedListID = selectedListID
        lastSelectedViewID = selectedViewID
        // A view has its own order.
        sortButton.superview?.isHidden = selectedViewID != nil
        let selectedTitle = taskLists.first { $0.id == selectedListID }?.title
        self.canRenameList = canRenameList
        self.canDeleteList = canDeleteList
        self.isDefaultList = isDefaultList
        rebuildListMenu(
            taskLists: taskLists,
            selectedListID: selectedListID,
            selectedViewID: selectedViewID,
            views: views,
            pendingListIDs: pendingListIDs,
            accounts: accounts
        )
        listPopup.attributedTitle = headerTitle(listTitle: listTitle)
        // The menu always offers "New List…", so the picker stays usable
        // with one list, or none.
        listPopup.isEnabled = true
        let mode: ComposerMode = if isRenamingList, let selectedListID, let selectedTitle {
            .rename(listID: selectedListID, originalTitle: selectedTitle)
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
            if hasTypedName { unfinishedNames[Self.key(of: composerMode)] = newListField.stringValue }
            composerMode = mode
            let unfinished = mode == .none ? nil : unfinishedNames.removeValue(forKey: Self.key(of: mode))
            let isComposing = mode != .none
            listPopup.isHidden = isComposing
            newListContainer.isHidden = !isComposing
            newListExpandConstraint?.isActive = isComposing
            newListField.placeholderString = mode == .newList
                ? TaskListPickerSection.newListPlaceholder(accountID: newListAccountID, accounts: accounts)
                : "List name"
            newListField.toolTip = mode == .newList && accounts.count > 1
                ? accounts.first { $0.id == newListAccountID }?.email
                : nil
            if case let .rename(_, originalTitle) = mode {
                newListField.stringValue = unfinished ?? originalTitle
                newListField.setAccessibilityLabel("List name")
            } else {
                newListField.stringValue = unfinished ?? ""
                newListField.setAccessibilityLabel("New list name")
            }
            if isComposing {
                focusNewListField(selectingAll: mode != .newList && unfinished == nil)
            }
        }
        refreshButton.isEnabled = !isLoading
        if isLoading {
            showRefreshSpinner()
        } else {
            hideRefreshSpinnerAfterMinimumDelay()
        }
    }

    /// Whether the inline field holds a name that closing it would lose.
    var hasTypedName: Bool {
        let name = newListField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return switch composerMode {
        case .none: false
        case .newList: !name.isEmpty
        case let .rename(_, originalTitle): !name.isEmpty && name != originalTitle
        }
    }

    private static func key(of mode: ComposerMode) -> String {
        if case let .rename(listID, _) = mode { listID } else { "" }
    }

    var isRefreshEnabled: Bool { refreshButton.isEnabled }
    /// For tests: the list picker's menu, as it would pop up now.
    var listPickerMenu: NSMenu? { listPopup.menu }
    /// For tests: what a click on the Refresh button does.
    func pressRefresh() { refreshButton.onPress?() }

    private func setup() {
        translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        addSubview(stack)
        TaskMenuAppKit.pin(
            stack,
            to: self,
            insets: NSEdgeInsets(top: 9, left: 10, bottom: 8, right: 10)
        )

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
        stack.addArrangedSubview(headerIconContainer(pinButton))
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
        pinButton.setButtonType(.pushOnPushOff)
        pinButton.setAccessibilityLabel("Keep open")
        updatePinButton()
        pinButton.onPress = { [weak self] in
            self?.onTogglePin?()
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

    private func updatePinButton() {
        pinButton.state = isPinned ? .on : .off
        pinButton.image = TaskMenuAppKit.symbol(
            isPinned ? "pin.fill" : "pin",
            pointSize: 13,
            weight: .medium,
            accessibilityDescription: "Keep open"
        )
        pinButton.contentTintColor = isPinned ? .controlAccentColor : .secondaryLabelColor
        pinButton.toolTip = isPinned ? "Close when you click elsewhere" : "Keep open"
    }

    /// Presses the pin, as a click would. For tests.
    func pressPin() { pinButton.performClick(nil) }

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
        newListField.cell?.usesSingleLineMode = true
        newListField.cell?.lineBreakMode = .byTruncatingTail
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
            newListContainer.layer?.borderColor = NSColor.separatorColor.cgColor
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
            newListField.stringValue = ""
            onCommitNewList?(title)
        case let .rename(_, originalTitle):
            guard !title.isEmpty, title != originalTitle else {
                onCancelRenameList?()
                return
            }
            newListField.stringValue = originalTitle
            onCommitRenameList?(title)
        }
    }

    private func cancelComposer() {
        guard hasTypedName else {
            closeComposer()
            return
        }
        confirmDiscard(.discardListName) { [weak self] in
            self?.newListField.stringValue = ""
            self?.closeComposer()
        }
    }

    private func closeComposer() {
        switch composerMode {
        case .none:
            return
        case .newList:
            onCancelNewList?()
        case .rename:
            onCancelRenameList?()
        }
    }

    private func rebuildListMenu(
        taskLists: [TaskList],
        selectedListID: String?,
        selectedViewID: UUID?,
        views: [SavedView],
        pendingListIDs: Set<String>,
        accounts: [SignedInAccount]
    ) {
        representedListIDs = [:]
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self

        if !taskLists.isEmpty {
            for view in views {
                let symbolName = FixedView(id: view.id)?.symbolName ?? "square.stack"
                let item = NSMenuItem(title: view.name, action: #selector(viewMenuItemSelected(_:)), keyEquivalent: "")
                item.target = self
                item.state = view.id == selectedViewID ? .on : .off
                item.representedObject = view.id
                item.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)
                Self.showImage(of: item)
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }

        let sections = TaskListPickerSection.sections(taskLists: taskLists, accounts: accounts)
        for (list, header, headerToolTip) in sections.flatMap(\.rows) {
            if let header {
                let item = NSMenuItem.sectionHeader(title: header)
                item.toolTip = headerToolTip
                menu.addItem(item)
            }
            let item = NSMenuItem(title: list.title, action: nil, keyEquivalent: "")
            item.target = self
            item.action = #selector(listMenuItemSelected(_:))
            item.state = list.id == selectedListID ? .on : .off
            item.representedObject = list.id
            if pendingListIDs.contains(list.id) {
                // Created offline; Google has not created it yet.
                item.image = NSImage(
                    systemSymbolName: PendingEditPresentation.pendingMarkerSymbol,
                    accessibilityDescription: PendingEditPresentation.pendingMarkerLabel
                )
                Self.showImage(of: item)
                item.toolTip = PendingEditPresentation.pendingMarkerLabel
            }
            menu.addItem(item)
        }

        if !taskLists.isEmpty {
            menu.addItem(.separator())
        }
        // `representedObject` is never a list's id, so `listSelectionChanged(_:)` never
        // treats one as a list; they are matched by identity instead.
        newListMenuItems = TaskListPickerSection.newListItems(accounts: accounts).map { title, accountID, toolTip in
            let item = NSMenuItem(title: title, action: #selector(newListMenuItemSelected(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = accountID.map(NewListAccount.init)
            item.toolTip = toolTip
            menu.addItem(item)
            return item
        }
        if taskLists.contains(where: { $0.id == selectedListID }) {
            addListActions(to: menu)
        }

        listPopup.menu = menu
        if let selectedIndex = indexOfShownItem(in: menu.items) {
            listPopup.selectItem(at: selectedIndex)
        }
    }

    /// macOS 27 hides menu item images unless asked. The older SDKs don't
    /// have the property.
    private static func showImage(of item: NSMenuItem) {
        #if compiler(>=6.4)
        if #available(macOS 27.0, *) { item.preferredImageVisibility = .visible }
        #endif
    }

    /// The item of the list or view on screen.
    private func indexOfShownItem(in items: [NSMenuItem]) -> Int? {
        if let lastSelectedViewID {
            return items.firstIndex { $0.representedObject as? UUID == lastSelectedViewID }
        }
        guard let lastSelectedListID else { return nil }
        return items.firstIndex { $0.representedObject as? String == lastSelectedListID }
    }

    /// Counted as the picker opens, so it isn't redrawn whenever tasks change.
    func menuNeedsUpdate(_ menu: NSMenu) {
        updateCounts(in: menu, isFetching: onRefreshCounts != nil)
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard onRefreshCounts != nil else { return }
        countingMenu = menu
        showCountsAsTheyArrive()
        Task { [weak self, weak menu] in
            await self?.onRefreshCounts?()
            guard let self, let menu else { return }
            if countingMenu === menu { countingMenu = nil }
            updateCounts(in: menu, isFetching: false)
        }
    }

    /// So that one slow list doesn't hold back the others.
    private func showCountsAsTheyArrive() {
        guard let countingMenu else { return }
        withObservationTracking {
            updateCounts(in: countingMenu, isFetching: true)
        } onChange: { [weak self] in
            Task { @MainActor in self?.showCountsAsTheyArrive() }
        }
    }

    /// No number for an empty list, or one that could not be fetched. "…"
    /// holds the place of one still on its way: AppKit doesn't draw a badge
    /// added to an item while the menu is open, only a change to one.
    private func updateCounts(in menu: NSMenu, isFetching: Bool) {
        for item in menu.items {
            let count: Int?
            switch item.representedObject {
            case let listID as String: count = openTaskCountOfList?(listID)
            // None on Completed, whose number only grows.
            case let viewID as UUID where viewID != FixedView.completed.id: count = openTaskCountOfView?(viewID)
            default: continue
            }
            switch count {
            case let count? where count > 0: item.badge = NSMenuItemBadge(count: count)
            case nil where isFetching: item.badge = NSMenuItemBadge(string: "…")
            default: item.badge = nil
            }
        }
    }

    /// Rename and Delete act on the list shown.
    private func addListActions(to menu: NSMenu) {
        let renameItem = NSMenuItem(
            title: TaskListManagementPresentation.renameMenuTitle,
            action: #selector(renameListMenuItemSelected(_:)),
            keyEquivalent: ""
        )
        renameItem.target = self
        // Off while the list is read-only (saved tasks shown offline).
        renameItem.isEnabled = canRenameList
        menu.addItem(renameItem)
        renameListMenuItem = renameItem

        let deleteItem = NSMenuItem(
            title: TaskListManagementPresentation.deleteMenuTitle,
            action: #selector(deleteListMenuItemSelected(_:)),
            keyEquivalent: ""
        )
        deleteItem.target = self
        deleteItem.isEnabled = canDeleteList && !isDefaultList
        if isDefaultList {
            deleteItem.subtitle = TaskListManagementPresentation.defaultListDeleteNote
        }
        menu.addItem(deleteItem)
        deleteListMenuItem = deleteItem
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

    /// Builds the "…" menu, kept as short as possible: leaving an account is in
    /// Settings > Account, leaving the demo in its banner. Kept separate from `showOverflowMenu()` so tests can
    /// inspect the items without popping a tracking menu.
    func overflowMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        menu.addItem(ClosureMenuItem(title: "Settings…") { [weak self] in
            self?.onOpenSettings?()
        })
        menu.addItem(ClosureMenuItem(title: "Support TaskMenu…") { [weak self] in
            self?.onOpenSupport?()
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
        } else if let viewID = sender.selectedItem?.representedObject as? UUID {
            onSelectView?(viewID)
        } else if let selectedItem = sender.selectedItem {
            // AppKit may dispatch through the item's action, the popup's
            // action, or both; the controller side is idempotent.
            if newListMenuItems.contains(where: { $0 === selectedItem }) {
                beginNewList(selectedItem)
            } else if selectedItem === renameListMenuItem {
                beginRenameList()
            } else if selectedItem === deleteListMenuItem {
                requestDeleteList()
            }
        }
    }

    @objc private func listMenuItemSelected(_ sender: NSMenuItem) {
        guard let listID = sender.representedObject as? String else { return }
        onSelectList?(listID)
    }

    @objc private func viewMenuItemSelected(_ sender: NSMenuItem) {
        guard let viewID = sender.representedObject as? UUID else { return }
        onSelectView?(viewID)
    }

    @objc private func newListMenuItemSelected(_ sender: NSMenuItem) {
        beginNewList(sender)
    }

    @objc private func renameListMenuItemSelected(_ sender: NSMenuItem) {
        beginRenameList()
    }

    @objc private func deleteListMenuItemSelected(_ sender: NSMenuItem) {
        requestDeleteList()
    }

    private func beginNewList(_ item: NSMenuItem) {
        newListAccountID = (item.representedObject as? NewListAccount)?.id
        restoreSelectedList()
        onBeginNewList?()
    }

    private func beginRenameList() {
        restoreSelectedList()
        onBeginRenameList?()
    }

    private func requestDeleteList() {
        restoreSelectedList()
        onRequestDeleteList?()
    }

    /// The popup just moved its selection to an action item; put it back on
    /// the current list so the picker keeps naming it.
    private func restoreSelectedList() {
        if let index = indexOfShownItem(in: listPopup.itemArray) {
            listPopup.selectItem(at: index)
        } else {
            listPopup.select(nil)
        }
    }
}

/// Opens its menu below itself. A pop-up button puts the chosen item over
/// itself, and right under the menu bar the items above it, such as Today,
/// then start out of sight.
@MainActor
final class ListPickerButton: NSPopUpButton {
    /// Replaced in tests, where an open menu would wait for a click.
    var popUpMenu: (_ menu: NSMenu, _ point: NSPoint, _ view: NSView) -> Void = { menu, point, view in
        menu.popUp(positioning: nil, at: point, in: view)
    }

    override func mouseDown(with event: NSEvent) {
        showMenu()
    }

    override func keyDown(with event: NSEvent) {
        if event.specialKey == .upArrow || event.specialKey == .downArrow {
            showMenu()
        } else {
            super.keyDown(with: event)
        }
    }

    /// Space comes here too.
    override func performClick(_ sender: Any?) {
        showMenu()
    }

    override func accessibilityPerformPress() -> Bool {
        showMenu()
        return isEnabled
    }

    override func accessibilityPerformShowMenu() -> Bool {
        showMenu()
        return isEnabled
    }

    private func showMenu() {
        guard isEnabled, let menu else { return }
        popUpMenu(menu, NSPoint(x: 0, y: isFlipped ? bounds.maxY + 4 : bounds.minY - 4), self)
    }
}

/// Marks a "New List in …" item with its account, which must not be taken
/// for the id of a list.
private final class NewListAccount: NSObject {
    let id: String

    init(_ id: String) {
        self.id = id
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
            container.layer?.borderColor = NSColor.separatorColor.cgColor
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
