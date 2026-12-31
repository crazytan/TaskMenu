import AppKit

/// Settings > Account with two or more accounts: one row per account, in
/// the user's order, reordered by dragging a row. The rows themselves are
/// built by the Account pane so they match its other setting rows.
@MainActor
final class SettingsAccountsListView: NSView, NSTableViewDataSource, NSTableViewDelegate {
    static let rowHeight: CGFloat = 56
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
