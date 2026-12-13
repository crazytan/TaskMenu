import AppKit
import XCTest
@testable import TaskMenu

/// The "…" menu's Rename and Delete items, the inline rename field and the
/// header's delete confirmation, plus their wording. Keyboard tests host the
/// header in a window and send real key events to whatever holds focus.
@MainActor
final class TaskListManagementViewTests: XCTestCase {
    private var window: NSWindow?

    override func tearDown() async throws {
        window?.close()
        window = nil
    }

    // MARK: - Helpers

    private let lists = [
        TaskList(id: "list-default", title: "My Tasks", selfLink: nil, updated: nil),
        TaskList(id: "list-groceries", title: "Groceries", selfLink: nil, updated: nil)
    ]

    private func summary(total: Int, completed: Int, title: String = "Groceries") -> TaskListDeletionSummary {
        TaskListDeletionSummary(listID: "list-groceries", listTitle: title, taskCount: total, completedTaskCount: completed)
    }

    private func makeHostedHeader() -> TaskListHeaderView {
        let header = TaskListHeaderView()
        let host = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 140),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        host.isReleasedWhenClosed = false
        host.contentView?.addSubview(header)
        header.frame = NSRect(x: 0, y: 0, width: 360, height: 120)
        window = host
        return header
    }

    private func render(
        _ header: TaskListHeaderView,
        selected listID: String? = "list-groceries",
        isRenamingList: Bool = false,
        isDefaultList: Bool = false,
        deleteConfirmation: TaskListDeletionSummary? = nil
    ) {
        header.render(
            listTitle: lists.first { $0.id == listID }?.title ?? "Tasks",
            taskLists: listID == nil ? [] : lists,
            selectedListID: listID,
            sortOrder: .myOrder,
            isLoading: false,
            isRenamingList: isRenamingList,
            canDeleteList: !isDefaultList && listID != nil,
            isDefaultList: isDefaultList,
            deleteConfirmation: deleteConfirmation
        )
    }

    /// Lets the header's deferred focus changes run.
    private func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

    private func keyEvent(_ characters: String, keyCode: UInt16) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window?.windowNumber ?? 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )!
    }

    private var returnKey: NSEvent { keyEvent("\r", keyCode: 36) }
    private var escapeKey: NSEvent { keyEvent("\u{1b}", keyCode: 53) }

    /// Sends a key press to the window's first responder, as typing would.
    private func press(_ event: NSEvent) throws {
        let responder = try XCTUnwrap(window?.firstResponder, "something should hold focus")
        if window?.performKeyEquivalent(with: event) == true { return }
        responder.keyDown(with: event)
    }

    private func perform(_ item: NSMenuItem) throws {
        let action = try XCTUnwrap(item.action)
        _ = item.target?.perform(action, with: item)
    }

    private func allSubviews(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { allSubviews(of: $0) }
    }

    private func visibleButton(_ title: String, in view: NSView) -> NSButton? {
        allSubviews(of: view).compactMap { $0 as? NSButton }.first { $0.title == title && !$0.isHiddenOrHasHiddenAncestor }
    }

    private func visibleLabels(in view: NSView) -> [String] {
        allSubviews(of: view)
            .compactMap { $0 as? NSTextField }
            .filter { !$0.isEditable && !$0.isHiddenOrHasHiddenAncestor }
            .map(\.stringValue)
    }

    private func renameField(in view: NSView) -> TaskMenuTextField? {
        allSubviews(of: view).compactMap { $0 as? TaskMenuTextField }.first { $0.accessibilityLabel() == "List name" }
    }

    // MARK: - Wording

    func testMenuTitlesNameTheList() {
        XCTAssertEqual(TaskListManagementPresentation.renameMenuTitle(listTitle: "Groceries"), "Rename List “Groceries”…")
        XCTAssertEqual(TaskListManagementPresentation.deleteMenuTitle(listTitle: "Groceries"), "Delete List “Groceries”…")
        XCTAssertEqual(TaskListManagementPresentation.defaultListDeleteNote, "The default list can't be deleted")
    }

    func testConfirmationWordingCountsTasks() {
        let title = TaskListManagementPresentation.deleteConfirmationTitle
        let detail = TaskListManagementPresentation.deleteConfirmationDetail

        XCTAssertEqual(title(summary(total: 14, completed: 5)), "Delete “Groceries” and its 14 tasks?")
        XCTAssertEqual(detail(summary(total: 14, completed: 5)), "Includes 5 completed tasks. This can't be undone.")

        XCTAssertEqual(title(summary(total: 1, completed: 0)), "Delete “Groceries” and its 1 task?")
        XCTAssertEqual(detail(summary(total: 1, completed: 0)), "This can't be undone.")

        XCTAssertEqual(title(summary(total: 2, completed: 1)), "Delete “Groceries” and its 2 tasks?")
        XCTAssertEqual(detail(summary(total: 2, completed: 1)), "Includes 1 completed task. This can't be undone.")

        XCTAssertEqual(title(summary(total: 0, completed: 0)), "Delete “Groceries”?")
        XCTAssertEqual(detail(summary(total: 0, completed: 0)), "It has no tasks. This can't be undone.")
    }

    // MARK: - "…" menu

    func testOverflowMenuOffersRenameAndDeleteForTheListShown() throws {
        let header = makeHostedHeader()
        render(header)
        var renames = 0
        var deletes = 0
        header.onBeginRenameList = { renames += 1 }
        header.onRequestDeleteList = { deletes += 1 }

        let menu = header.overflowMenu()

        #if DEBUG
        // Debug builds add the Force Offline switch; Release and AppStore do not.
        let expected = ["Settings…", "", "Rename List “Groceries”…", "Delete List “Groceries”…", "", "Sign out", "Force Offline", "Quit"]
        #else
        let expected = ["Settings…", "", "Rename List “Groceries”…", "Delete List “Groceries”…", "", "Sign out", "Quit"]
        #endif
        XCTAssertEqual(menu.items.map(\.title), expected)
        guard menu.items.count == expected.count else { return }
        XCTAssertTrue(menu.items[1].isSeparatorItem)
        XCTAssertTrue(menu.items[4].isSeparatorItem)
        XCTAssertTrue(menu.items[2].isEnabled)
        XCTAssertTrue(menu.items[3].isEnabled)
        XCTAssertNil(menu.items[3].subtitle)

        try perform(menu.items[2])
        try perform(menu.items[3])
        XCTAssertEqual(renames, 1)
        XCTAssertEqual(deletes, 1)
    }

    func testDeleteIsGreyedOutWithANoteForTheDefaultList() throws {
        let header = makeHostedHeader()
        render(header, selected: "list-default", isDefaultList: true)

        let menu = header.overflowMenu()

        let rename = try XCTUnwrap(menu.items.first { $0.title == "Rename List “My Tasks”…" })
        let delete = try XCTUnwrap(menu.items.first { $0.title == "Delete List “My Tasks”…" })
        XCTAssertTrue(rename.isEnabled, "the default list can still be renamed")
        XCTAssertFalse(delete.isEnabled)
        XCTAssertEqual(delete.subtitle, "The default list can't be deleted")
    }

    func testOverflowMenuHasNoListItemsWithoutAList() {
        let header = makeHostedHeader()
        render(header, selected: nil)

        #if DEBUG
        let expected = ["Settings…", "Sign out", "Force Offline", "Quit"]
        #else
        let expected = ["Settings…", "Sign out", "Quit"]
        #endif
        XCTAssertEqual(header.overflowMenu().items.map(\.title), expected)
    }

    // MARK: - Rename field

    func testRenameFieldReplacesThePickerWithTheTitleSelected() throws {
        let header = makeHostedHeader()
        render(header)
        let popup = try XCTUnwrap(allSubviews(of: header).compactMap { $0 as? NSPopUpButton }.first)

        render(header, isRenamingList: true)
        settle()

        let field = try XCTUnwrap(renameField(in: header))
        XCTAssertTrue(popup.isHidden)
        XCTAssertFalse(field.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(field.stringValue, "Groceries")
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, "the field takes focus")
        XCTAssertTrue(window?.firstResponder === editor)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 9), "the whole title is selected")

        render(header)
        XCTAssertFalse(popup.isHidden)
        XCTAssertTrue(field.isHiddenOrHasHiddenAncestor)
    }

    func testReturnInTheRenameFieldCommitsTheTrimmedTitle() throws {
        let header = makeHostedHeader()
        var committed: [String] = []
        var cancels = 0
        header.onCommitRenameList = { committed.append($0) }
        header.onCancelRenameList = { cancels += 1 }
        render(header, isRenamingList: true)
        settle()
        let editor = try XCTUnwrap(renameField(in: header)?.currentEditor() as? NSTextView)

        editor.string = "  Errands "
        try press(returnKey)

        XCTAssertEqual(committed, ["Errands"])
        XCTAssertEqual(cancels, 0)
    }

    func testReturnWithABlankOrUnchangedTitleCancels() throws {
        let header = makeHostedHeader()
        var committed: [String] = []
        var cancels = 0
        header.onCommitRenameList = { committed.append($0) }
        header.onCancelRenameList = { cancels += 1 }
        render(header, isRenamingList: true)
        settle()
        let field = try XCTUnwrap(renameField(in: header))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)

        editor.string = "   "
        try press(returnKey)
        XCTAssertEqual(cancels, 1)

        window?.makeFirstResponder(field)
        let editorAgain = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editorAgain.string = " Groceries "
        try press(returnKey)
        XCTAssertEqual(cancels, 2)
        XCTAssertTrue(committed.isEmpty)
    }

    func testEscapeInTheRenameFieldCancels() throws {
        let header = makeHostedHeader()
        var committed: [String] = []
        var cancels = 0
        header.onCommitRenameList = { committed.append($0) }
        header.onCancelRenameList = { cancels += 1 }
        render(header, isRenamingList: true)
        settle()
        let editor = try XCTUnwrap(renameField(in: header)?.currentEditor() as? NSTextView)

        editor.string = "Errands"
        try press(escapeKey)

        XCTAssertEqual(cancels, 1)
        XCTAssertTrue(committed.isEmpty)
    }

    // MARK: - Delete confirmation

    func testConfirmationShowsTheCountAndDestructiveDelete() throws {
        let header = makeHostedHeader()
        render(header, deleteConfirmation: summary(total: 14, completed: 5))
        settle()

        let labels = visibleLabels(in: header)
        XCTAssertTrue(labels.contains("Delete “Groceries” and its 14 tasks?"), "\(labels)")
        XCTAssertTrue(labels.contains("Includes 5 completed tasks. This can't be undone."), "\(labels)")
        let cancel = try XCTUnwrap(visibleButton("Cancel", in: header))
        let delete = try XCTUnwrap(visibleButton("Delete", in: header))
        XCTAssertEqual(cancel.keyEquivalent, "\r", "Cancel is the default button")
        XCTAssertNotEqual(delete.keyEquivalent, "\r")
        XCTAssertTrue(delete.hasDestructiveAction)
        let popup = try XCTUnwrap(allSubviews(of: header).compactMap { $0 as? NSPopUpButton }.first)
        XCTAssertTrue(popup.isHiddenOrHasHiddenAncestor, "the confirmation takes the header's place")

        render(header)
        XCTAssertNil(visibleButton("Delete", in: header))
        XCTAssertFalse(popup.isHiddenOrHasHiddenAncestor)
    }

    func testConfirmationButtonsReportTheChoice() throws {
        let header = makeHostedHeader()
        var confirms = 0
        var cancels = 0
        header.onConfirmDeleteList = { confirms += 1 }
        header.onCancelDeleteList = { cancels += 1 }
        render(header, deleteConfirmation: summary(total: 0, completed: 0))
        settle()

        try XCTUnwrap(visibleButton("Cancel", in: header)).performClick(nil)
        XCTAssertEqual(cancels, 1)
        try XCTUnwrap(visibleButton("Delete", in: header)).performClick(nil)
        XCTAssertEqual(confirms, 1)
    }

    func testReturnAndEscapeCancelTheConfirmation() throws {
        let header = makeHostedHeader()
        var confirms = 0
        var cancels = 0
        header.onConfirmDeleteList = { confirms += 1 }
        header.onCancelDeleteList = { cancels += 1 }
        render(header, deleteConfirmation: summary(total: 3, completed: 0))
        settle()

        try press(returnKey)
        XCTAssertEqual(cancels, 1, "Return picks the default button, Cancel")
        try press(escapeKey)
        XCTAssertEqual(cancels, 2)
        XCTAssertEqual(confirms, 0, "no key deletes the list")
    }

    /// The confirmation takes focus from the quick-add field so Return and
    /// Escape reach it rather than adding a task.
    func testConfirmationTakesFocus() throws {
        let header = makeHostedHeader()
        render(header, deleteConfirmation: summary(total: 3, completed: 1))
        settle()

        let responder = try XCTUnwrap(window?.firstResponder as? NSView)
        XCTAssertTrue(responder.isDescendant(of: header))
        XCTAssertFalse(responder is NSTextView)
    }

    // MARK: - Layout

    /// In the popover the page stack holds the header by 260-priority edges,
    /// so anything in the question hugging its text harder pulls the header
    /// in from the leading edge, as seen in a screenshot.
    func testDeleteQuestionSpansTheFullPopoverWidth() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "TaskListManagementViewTests-\(UUID().uuidString)"))
        let state = AppState(
            userDefaults: defaults,
            dueDateNotificationService: TestDueDateNotificationService(),
            updateChecker: DisabledUpdateChecker(),
            widgetSnapshotPublisher: NoOpTaskWidgetSnapshotPublisher()
        )
        state.enterDemoMode()
        for _ in 0..<100 where state.taskLists.count < 2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        let listID = try XCTUnwrap(state.taskLists.dropFirst().first?.id)
        await state.selectList(listID)
        let controller = TaskListAppKitViewController(
            appState: state,
            pane: state.primaryPane,
            onOpenSettings: {},
            onRequestClose: {}
        )
        let host = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 480),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        host.isReleasedWhenClosed = false
        host.contentViewController = controller
        host.setContentSize(NSSize(width: 320, height: 480))
        window = host

        let header = try XCTUnwrap(
            allSubviews(of: controller.view).compactMap { $0 as? TaskListHeaderView }.first
        )
        header.onRequestDeleteList?()
        var question: NSView?
        for _ in 0..<100 {
            question = allSubviews(of: header).first { $0 is TaskListDeleteConfirmationView && !$0.isHidden }
            if question != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        controller.view.layoutSubtreeIfNeeded()

        let shown = try XCTUnwrap(question, "the delete question never appeared")
        let frame = shown.convert(shown.bounds, to: controller.view)
        XCTAssertEqual(frame.minX, 0, accuracy: 0.5)
        XCTAssertEqual(frame.width, 320, accuracy: 0.5)
        XCTAssertEqual(header.frame.minX, 0, accuracy: 0.5)
    }
}
