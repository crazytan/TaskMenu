import AppKit

/// Settings > Account with two or more accounts: one row per account, in
/// the user's order, reordered by dragging a row. The rows themselves are
/// built by the Account pane so they match its other setting rows.
@MainActor
final class SettingsAccountsListView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    static let rowHeight: CGFloat = 84
    private static let dragType = NSPasteboard.PasteboardType("dev.crazytan.TaskMenu.account-row")

    private let accounts: [SignedInAccount]
    private let makeRow: (SignedInAccount) -> NSView
    private let onMove: (String, Int) -> Void
    private let tableView = NSTableView()

    init(
        accounts: [SignedInAccount],
        makeRow: @escaping (SignedInAccount) -> NSView,
        onMove: @escaping (String, Int) -> Void
    ) {
        self.accounts = accounts
        self.makeRow = makeRow
        self.onMove = onMove
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("account"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = Self.rowHeight
        tableView.intercellSpacing = .zero
        tableView.backgroundColor = .clear
        tableView.style = .plain
        tableView.selectionHighlightStyle = .none
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self
        tableView.registerForDraggedTypes([Self.dragType])
        tableView.setDraggingSourceOperationMask(.move, forLocal: true)
        tableView.draggingDestinationFeedbackStyle = .gap
        tableView.setAccessibilityLabel("Google accounts")

        // A table lays out inside a clip view; the scroll view never scrolls
        // because it is exactly as tall as its rows.
        let scrollView = NSScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.verticalScrollElasticity = .none
        scrollView.documentView = tableView
        addSubview(scrollView)
        TaskMenuAppKit.pin(scrollView, to: self)
        heightAnchor.constraint(equalToConstant: Self.rowHeight * CGFloat(accounts.count)).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        accounts.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        let content = makeRow(accounts[row])
        content.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(content)
        // Centered, not pinned to the top and bottom: the row keeps the
        // height its text needs.
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            content.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
        ])
        return cell
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        let item = NSPasteboardItem()
        item.setString(accounts[row].id, forType: Self.dragType)
        return item
    }

    func tableView(
        _ tableView: NSTableView,
        validateDrop info: any NSDraggingInfo,
        proposedRow row: Int,
        proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        guard info.draggingSource as? NSTableView === tableView, let from = draggedIndex(info) else { return [] }
        if dropOperation == .on {
            tableView.setDropRow(Self.dropRow(from: from, ontoRow: row), dropOperation: .above)
        }
        return .move
    }

    func tableView(
        _ tableView: NSTableView,
        acceptDrop info: any NSDraggingInfo,
        row: Int,
        dropOperation: NSTableView.DropOperation
    ) -> Bool {
        guard let from = draggedIndex(info) else { return false }
        let target = Self.destinationIndex(from: from, droppedAboveRow: row)
        guard target != from else { return false }
        onMove(accounts[from].id, target)
        return true
    }

    private func draggedIndex(_ info: any NSDraggingInfo) -> Int? {
        guard let accountID = info.draggingPasteboard.pasteboardItems?.first?.string(forType: Self.dragType)
        else { return nil }
        return accounts.firstIndex { $0.id == accountID }
    }

    /// The row to drop above when a row dragged from `from` is dropped onto
    /// `row`, so that it takes that row's place in either direction.
    nonisolated static func dropRow(from: Int, ontoRow row: Int) -> Int {
        row > from ? row + 1 : row
    }

    /// The index a row dragged from `from` lands at when dropped above
    /// `row`: rows below the dragged one shift up once it leaves.
    nonisolated static func destinationIndex(from: Int, droppedAboveRow row: Int) -> Int {
        row > from ? row - 1 : row
    }
}

/// A small "…" pull-down whose items run closures.
@MainActor
final class SettingsActionsMenuButton: NSPopUpButton {
    struct Action {
        let title: String
        var isEnabled = true
        var isDestructive = false
        let perform: () -> Void
    }

    private var actions: [Action?] = []

    /// `nil` entries are separators.
    init(accessibilityLabel: String, actions: [Action?]) {
        super.init(frame: .zero, pullsDown: true)
        self.actions = actions
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        controlSize = .small
        setContentHuggingPriority(.required, for: .horizontal)
        setAccessibilityLabel(accessibilityLabel)
        toolTip = accessibilityLabel

        let menu = NSMenu()
        menu.autoenablesItems = false
        // A pull-down shows its first item as the button's face.
        let face = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        face.image = TaskMenuAppKit.symbol("ellipsis.circle", pointSize: 14)
        menu.addItem(face)
        for (index, action) in actions.enumerated() {
            guard let action else {
                menu.addItem(.separator())
                continue
            }
            let item = NSMenuItem(title: action.title, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.isEnabled = action.isEnabled
            if action.isDestructive {
                item.attributedTitle = NSAttributedString(
                    string: action.title,
                    attributes: [.foregroundColor: NSColor.systemRed]
                )
            }
            menu.addItem(item)
        }
        self.menu = menu
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func choose(_ sender: NSMenuItem) {
        guard actions.indices.contains(sender.tag), let action = actions[sender.tag] else { return }
        action.perform()
    }
}

/// Settings > Account, under each email: the account's icon, color and short
/// name.
@MainActor
final class SettingsAccountLookView: NSStackView {
    private let iconButton: AccountIconButton
    private let colorWell = NSColorWell(style: .minimal)
    private let nameField = NSTextField()
    private let onChooseColor: (String) -> Void
    private let onNameChange: (String) -> Void

    init(
        account: SignedInAccount,
        onChooseIcon: @escaping (String) -> Void,
        onChooseColor: @escaping (String) -> Void,
        onNameChange: @escaping (String) -> Void
    ) {
        self.iconButton = AccountIconButton(onChoose: onChooseIcon)
        self.onChooseColor = onChooseColor
        self.onNameChange = onNameChange
        super.init(frame: .zero)
        spacing = 6
        translatesAutoresizingMaskIntoConstraints = false

        iconButton.toolTip = "Account icon"
        iconButton.setAccessibilityLabel("Icon for \(account.emailName)")

        colorWell.translatesAutoresizingMaskIntoConstraints = false
        // Colors are saved without opacity, so none can be chosen.
        colorWell.supportsAlpha = false
        colorWell.target = self
        colorWell.action = #selector(colorChanged)
        colorWell.toolTip = "Account color"
        colorWell.setAccessibilityLabel("Color for \(account.emailName)")

        nameField.placeholderString = "Short name"
        nameField.controlSize = .small
        nameField.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        nameField.translatesAutoresizingMaskIntoConstraints = false
        nameField.target = self
        nameField.action = #selector(nameChanged)
        nameField.cell?.sendsActionOnEndEditing = true
        nameField.toolTip = "Shown instead of the email, up to \(AccountShortName.maxLength) characters"
        nameField.setAccessibilityLabel("Short name for \(account.emailName)")

        [iconButton, colorWell, nameField].forEach(addArrangedSubview)
        NSLayoutConstraint.activate([
            colorWell.widthAnchor.constraint(equalToConstant: 26),
            colorWell.heightAnchor.constraint(equalToConstant: 16),
            nameField.widthAnchor.constraint(equalToConstant: 110)
        ])
        show(account)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var isEditingName: Bool { nameField.currentEditor() != nil }

    /// Leaves alone what the user is changing right now.
    func show(_ account: SignedInAccount) {
        iconButton.show(iconName: AccountIcon.resolved(account.iconName), colorHex: account.colorHex)
        if let hex = account.colorHex, colorWell.color.accountHex != hex, let color = NSColor(accountHex: hex) {
            colorWell.color = color
        }
        if !isEditingName { nameField.stringValue = account.shortName ?? "" }
    }

    @objc private func colorChanged() {
        onChooseColor(colorWell.color.accountHex)
    }

    @objc private func nameChanged() {
        let name = nameField.stringValue
        // As it is saved: trimmed and cut.
        nameField.stringValue = AccountShortName.normalized(name) ?? ""
        onNameChange(name)
    }
}

/// The account's icon, which opens a grid of presets.
@MainActor
final class AccountIconButton: NSButton {
    private(set) var iconName = AccountIcon.defaultName
    private var colorHex: String?
    private let onChoose: (String) -> Void
    private var popover: NSPopover?

    init(onChoose: @escaping (String) -> Void) {
        self.onChoose = onChoose
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        bezelStyle = .regularSquare
        imagePosition = .imageOnly
        target = self
        action = #selector(showGrid(_:))
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 22),
            heightAnchor.constraint(equalToConstant: 18)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(iconName: String, colorHex: String?) {
        self.iconName = iconName
        self.colorHex = colorHex
        image = AccountBadge.icon(iconName, colorHex: colorHex, pointSize: 13)
        setAccessibilityValue(AccountIcon.label(iconName))
    }

    func makePresetGrid() -> AccountIconGridViewController {
        let grid = AccountIconGridViewController(selected: iconName, colorHex: colorHex) { [weak self] name in
            self?.popover?.close()
            self?.onChoose(name)
        }
        grid.loadViewIfNeeded()
        return grid
    }

    @objc private func showGrid(_ sender: Any?) {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = makePresetGrid()
        self.popover = popover
        popover.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
    }
}

/// The 12 presets in a 6×2 grid, in a popover.
@MainActor
final class AccountIconGridViewController: NSViewController {
    private(set) var presetButtons: [NSButton] = []
    private let selected: String
    private let colorHex: String?
    private let onChoose: (String) -> Void

    init(selected: String, colorHex: String?, onChoose: @escaping (String) -> Void) {
        self.selected = selected
        self.colorHex = colorHex
        self.onChoose = onChoose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let rows = stride(from: 0, to: AccountIcon.presets.count, by: 6).map { start in
            Array(AccountIcon.presets[start..<min(start + 6, AccountIcon.presets.count)])
        }
        presetButtons = []
        let grid = NSGridView(views: rows.map { names in
            names.map { name -> NSView in
                let button = NSButton()
                button.bezelStyle = .regularSquare
                button.setButtonType(.pushOnPushOff)
                button.isBordered = name == selected
                button.state = name == selected ? .on : .off
                // The selected one is on the accent color, where the account's
                // own color could disappear.
                button.image = name == selected
                    ? TaskMenuAppKit.symbol(name, pointSize: 16)
                    : AccountBadge.icon(name, colorHex: colorHex, pointSize: 16)
                button.imagePosition = .imageOnly
                button.identifier = NSUserInterfaceItemIdentifier(name)
                button.setAccessibilityLabel(AccountIcon.label(name))
                button.toolTip = AccountIcon.label(name)
                button.target = self
                button.action = #selector(choose(_:))
                button.translatesAutoresizingMaskIntoConstraints = false
                button.widthAnchor.constraint(equalToConstant: 30).isActive = true
                button.heightAnchor.constraint(equalToConstant: 28).isActive = true
                presetButtons.append(button)
                return button
            }
        })
        grid.rowSpacing = 4
        grid.columnSpacing = 4
        grid.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        container.addSubview(grid)
        TaskMenuAppKit.pin(grid, to: container, insets: NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10))
        view = container
    }

    @objc private func choose(_ sender: NSButton) {
        guard let name = sender.identifier?.rawValue else { return }
        onChoose(name)
    }
}
