import AppKit
import XCTest
@testable import TaskMenu

/// The list picker's Rename and Delete items, the inline rename field and the
/// delete question's wording and flow. Keyboard tests host the
/// header in a window that is never key, wait for the header's deferred focus
/// change, and hand keys straight to what holds focus, never through the real
/// event queue.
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
        isDefaultList: Bool = false
    ) {
        header.render(
            listTitle: lists.first { $0.id == listID }?.title ?? "Tasks",
            taskLists: listID == nil ? [] : lists,
            selectedListID: listID,
            sortOrder: .myOrder,
            isLoading: false,
            isRenamingList: isRenamingList,
            canDeleteList: !isDefaultList && listID != nil,
            isDefaultList: isDefaultList
        )
    }

    /// Runs the main run loop until `condition` holds. The header moves focus
    /// in a `DispatchQueue.main.async` block, which a busy CI runner can take
    /// longer to reach than any short fixed delay.
    private func wait(
        _ what: String,
        timeout: TimeInterval = 10,
        file: StaticString = #filePath,
        line: UInt = #line,
        until condition: () -> Bool
    ) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("timed out waiting for \(what)", file: file, line: line)
                return
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    /// The rename field's editor, once the header has given the field focus.
    private func focusedRenameEditor(
        in header: TaskListHeaderView,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> NSTextView {
        let field = try XCTUnwrap(renameField(in: header), file: file, line: line)
        wait("the rename field to take focus", file: file, line: line) {
            guard let editor = field.currentEditor() else { return false }
            return window?.firstResponder === editor
        }
        return try XCTUnwrap(field.currentEditor() as? NSTextView, file: file, line: line)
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

    /// Types a key in the rename field: nothing else in the window may claim
    /// it, then the field editor runs the command AppKit binds to it. That goes
    /// through the field's delegate and action without relying on the
    /// system's text input handling.
    private func press(
        _ event: NSEvent,
        as command: Selector,
        in editor: NSTextView,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertTrue(window?.firstResponder === editor, "the field holds focus", file: file, line: line)
        XCTAssertFalse(
            window?.performKeyEquivalent(with: event) ?? true,
            "nothing takes the key from the field",
            file: file,
            line: line
        )
        editor.doCommand(by: command)
    }

    private func pressReturn(in editor: NSTextView, file: StaticString = #filePath, line: UInt = #line) {
        press(returnKey, as: #selector(NSResponder.insertNewline(_:)), in: editor, file: file, line: line)
    }

    private func pressEscape(in editor: NSTextView, file: StaticString = #filePath, line: UInt = #line) {
        press(escapeKey, as: #selector(NSResponder.cancelOperation(_:)), in: editor, file: file, line: line)
    }

    private func perform(_ item: NSMenuItem) throws {
        let action = try XCTUnwrap(item.action)
        _ = item.target?.perform(action, with: item)
    }

    private func allSubviews(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { allSubviews(of: $0) }
    }

    private func renameField(in view: NSView) -> TaskMenuTextField? {
        allSubviews(of: view).compactMap { $0 as? TaskMenuTextField }.first { $0.accessibilityLabel() == "List name" }
    }

    /// The list page on the demo lists, hosted in a window, once `listID`
    /// (the first list when nil) is shown.
    private func makeHostedPage(showing listID: String? = nil) async throws -> (AppState, TaskListAppKitViewController) {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "TaskListManagementViewTests-\(UUID().uuidString)"))
        let state = AppState(
            userDefaults: defaults,
            dueDateNotificationService: TestDueDateNotificationService(),
            widgetSnapshotPublisher: NoOpTaskWidgetSnapshotPublisher()
        )
        state.enterDemoMode()
        for _ in 0..<100 where state.taskLists.count < 2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        if let listID {
            await state.selectList(listID)
        }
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
        return (state, controller)
    }

    private func header(of page: TaskListAppKitViewController) throws -> TaskListHeaderView {
        try XCTUnwrap(allSubviews(of: page.view).compactMap { $0 as? TaskListHeaderView }.first)
    }

    // MARK: - Wording

    func testDeleteAlertWordingCountsTasks() {
        func alert(_ total: Int, _ completed: Int) -> InAppAlert {
            TaskListManagementPresentation.deleteAlert(for: summary(total: total, completed: completed))
        }

        XCTAssertEqual(alert(14, 5).title, "Delete “Groceries”?")
        XCTAssertEqual(
            alert(14, 5).message,
            "Its 14 tasks (5 completed) will be deleted from Google Tasks. This can't be undone."
        )
        XCTAssertEqual(alert(2, 0).message, "Its 2 tasks will be deleted from Google Tasks. This can't be undone.")
        XCTAssertEqual(alert(1, 0).message, "Its 1 task will be deleted from Google Tasks. This can't be undone.")
        XCTAssertEqual(
            alert(1, 1).message,
            "Its 1 task (1 completed) will be deleted from Google Tasks. This can't be undone."
        )
        XCTAssertEqual(alert(0, 0).title, "Delete “Groceries”?")
        XCTAssertEqual(alert(0, 0).message, "It has no tasks. This can't be undone.")
    }

    func testDeleteAlertWarnsAndOffersCancelThenADestructiveDelete() {
        let alert = TaskListManagementPresentation.deleteAlert(for: summary(total: 3, completed: 0))
        XCTAssertEqual(alert.icon, .warning)
        XCTAssertEqual(alert.buttons, [.cancel, .init(title: "Delete", role: .destructive)])
    }

    // MARK: - List picker menu

    /// The picker's rows for lists, without the views above them.
    private func listItems(_ menu: NSMenu) -> [NSMenuItem] { menu.items.filter { $0.representedObject is String } }
    private func badges(_ menu: NSMenu) -> [Int?] { listItems(menu).map { $0.badge?.itemCount } }

    func testPickerShowsOpenTaskCountsButNoZeroOrUnknownOnes() throws {
        let header = makeHostedHeader()
        render(header)
        let menu = try XCTUnwrap(header.listPickerMenu)

        header.openTaskCountOfList = { $0 == "list-default" ? 4 : 0 }
        menu.delegate?.menuNeedsUpdate?(menu)
        XCTAssertEqual(badges(menu), [4, nil])

        header.openTaskCountOfList = { $0 == "list-groceries" ? 2 : nil }
        menu.delegate?.menuNeedsUpdate?(menu)
        XCTAssertEqual(badges(menu), [nil, 2])
    }

    func testOpeningThePickerFillsInTheCountsOfListsNotLoadedYet() async throws {
        let (state, page) = try await makeHostedPage(showing: "demo-today")
        let menu = try XCTUnwrap(page.listPickerMenu)
        let work = try XCTUnwrap(menu.items.first { $0.representedObject as? String == "demo-work" })
        menu.delegate?.menuNeedsUpdate?(menu)
        XCTAssertEqual(work.badge?.stringValue, "…")

        menu.delegate?.menuWillOpen?(menu)
        for _ in 0..<200 where work.badge?.stringValue == "…" {
            try await Task.sleep(for: .milliseconds(10))
        }

        let open = try await DemoTasksAPI().listTasks(listId: "demo-work", showCompleted: true, showHidden: true)
            .filter { !$0.isCompleted }.count
        XCTAssertGreaterThan(open, 0)
        XCTAssertEqual(work.badge?.itemCount, open)
        XCTAssertEqual(state.selectedListId, "demo-today")
        withExtendedLifetime(page) {}
    }

    /// AppKit doesn't draw a badge added while the menu is open, so one that
    /// is on its way has a "…" from the start.
    func testCountsOnTheirWayHoldTheirPlaceUntilTheyArriveOrFail() throws {
        let header = makeHostedHeader()
        render(header)
        let menu = try XCTUnwrap(header.listPickerMenu)
        let counts = PickerCounts()
        var finish: CheckedContinuation<Void, Never>?
        header.openTaskCountOfList = { counts.byListID[$0] }
        header.onRefreshCounts = { await withCheckedContinuation { finish = $0 } }

        menu.delegate?.menuNeedsUpdate?(menu)
        XCTAssertEqual(badgeTexts(menu), ["…", "…"])
        menu.delegate?.menuWillOpen?(menu)
        wait("the refresh to start") { finish != nil }

        counts.byListID["list-default"] = 4
        wait("the first count") { self.listItems(menu)[0].badge?.itemCount == 4 }
        XCTAssertEqual(listItems(menu)[1].badge?.stringValue, "…", "still on its way")

        finish?.resume()
        wait("the placeholder to go") { self.listItems(menu)[1].badge == nil }
        XCTAssertEqual(listItems(menu)[0].badge?.itemCount, 4)
    }

    func testAnEmptyListLosesItsPlaceholder() throws {
        let header = makeHostedHeader()
        render(header)
        let menu = try XCTUnwrap(header.listPickerMenu)
        let counts = PickerCounts()
        var finish: CheckedContinuation<Void, Never>?
        header.openTaskCountOfList = { counts.byListID[$0] }
        header.onRefreshCounts = { await withCheckedContinuation { finish = $0 } }
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.delegate?.menuWillOpen?(menu)
        wait("the refresh to start") { finish != nil }

        counts.byListID["list-groceries"] = 0
        wait("the placeholder to go") { self.listItems(menu)[1].badge == nil }
        XCTAssertEqual(listItems(menu)[0].badge?.stringValue, "…")
        finish?.resume()
    }

    private func badgeTexts(_ menu: NSMenu) -> [String?] { listItems(menu).map { $0.badge?.stringValue } }

    func testPickerOffersRenameAndDeleteUnderNewList() throws {
        let header = makeHostedHeader()
        render(header)
        var renames = 0
        var deletes = 0
        header.onBeginRenameList = { renames += 1 }
        header.onRequestDeleteList = { deletes += 1 }

        let items = try XCTUnwrap(header.listPickerMenu).items

        XCTAssertEqual(
            items.map(\.title),
            ["Today", "Scheduled", "All", "Completed", "", "My Tasks", "Groceries", "", "New List…", "Rename List…", "Delete List…"]
        )
        guard items.count == 11 else { return }
        XCTAssertTrue(items[7].isSeparatorItem)
        XCTAssertTrue(items[9].isEnabled)
        XCTAssertTrue(items[10].isEnabled)
        XCTAssertNil(items[10].subtitle)

        try perform(items[9])
        XCTAssertEqual(renames, 1)
        XCTAssertEqual(deletes, 0)
        try perform(items[10])
        XCTAssertEqual(renames, 1)
        XCTAssertEqual(deletes, 1)
    }

    /// The titles leave the list's name out, so the menu keeps one width.
    func testPickerActionTitlesAreTheSameForEveryList() throws {
        let header = makeHostedHeader()
        render(header, selected: "list-default")
        let onDefault = try XCTUnwrap(header.listPickerMenu).items.map(\.title)
        render(header, selected: "list-groceries")
        XCTAssertEqual(try XCTUnwrap(header.listPickerMenu).items.map(\.title), onDefault)
        XCTAssertEqual(onDefault.suffix(3), ["New List…", "Rename List…", "Delete List…"])
    }

    func testDeleteIsGreyedOutWithANoteForTheDefaultList() throws {
        let header = makeHostedHeader()
        render(header, selected: "list-default", isDefaultList: true)

        let items = try XCTUnwrap(header.listPickerMenu).items

        let rename = try XCTUnwrap(items.first { $0.title == "Rename List…" })
        let delete = try XCTUnwrap(items.first { $0.title == "Delete List…" })
        XCTAssertTrue(rename.isEnabled, "the default list can still be renamed")
        XCTAssertFalse(delete.isEnabled)
        XCTAssertEqual(delete.subtitle, "The default list can't be deleted")
    }

    func testPickerOnlyOffersNewListWithoutAList() throws {
        let header = makeHostedHeader()
        render(header, selected: nil)

        XCTAssertEqual(try XCTUnwrap(header.listPickerMenu).items.map(\.title), ["New List…"])
    }

    /// Choosing an item moves an `NSPopUpButton`'s selection onto it. AppKit
    /// may report it through the item's action, the popup's, or both; either
    /// way the picker must go back to the list shown.
    func testChoosingAnActionKeepsTheSelectedList() throws {
        let header = makeHostedHeader()
        render(header)
        var selected: [String] = []
        var renames = 0
        var deletes = 0
        header.onSelectList = { selected.append($0) }
        header.onBeginRenameList = { renames += 1 }
        header.onRequestDeleteList = { deletes += 1 }
        let popup = try XCTUnwrap(allSubviews(of: header).compactMap { $0 as? NSPopUpButton }.first)

        for title in ["Rename List…", "Delete List…"] {
            let item = try XCTUnwrap(popup.menu?.items.first { $0.title == title })
            popup.select(item)
            try perform(item)
            XCTAssertEqual(popup.selectedItem?.representedObject as? String, "list-groceries", title)

            popup.select(item)
            popup.sendAction(popup.action, to: popup.target)
            XCTAssertEqual(popup.selectedItem?.representedObject as? String, "list-groceries", title)
        }
        XCTAssertEqual(renames, 2)
        XCTAssertEqual(deletes, 2)
        XCTAssertTrue(selected.isEmpty, "no list is picked")
    }

    /// Over the button, as macOS does it, the views would start above the
    /// top of the screen.
    func testThePickerOpensBelowItsButton() throws {
        let header = makeHostedHeader()
        render(header)
        let popup = try XCTUnwrap(allSubviews(of: header).compactMap { $0 as? ListPickerButton }.first)
        var opened: [NSMenu] = []
        popup.popUpMenu = { menu, point, view in
            opened.append(menu)
            XCTAssertTrue(view === popup)
            let inWindow = view.convert(point, to: nil)
            XCTAssertLessThan(inWindow.y, view.convert(view.bounds, to: nil).minY)
        }
        popup.performClick(nil)
        popup.mouseDown(with: NSEvent())
        XCTAssertTrue(popup.accessibilityPerformPress())
        popup.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: 125
        )))
        XCTAssertEqual(opened.count, 4)
        XCTAssertTrue(opened.allSatisfy { $0 === popup.menu })
        popup.isEnabled = false
        popup.performClick(nil)
        XCTAssertEqual(opened.count, 4)
    }

    func testOverflowMenuNoLongerCarriesRenameAndDelete() {
        let header = makeHostedHeader()
        render(header)

        XCTAssertEqual(header.overflowMenu().items.map(\.title), ["Settings…", "Support TaskMenu…", "Quit"])
    }

    // MARK: - Rename field

    func testRenameFieldReplacesThePickerWithTheTitleSelected() throws {
        let header = makeHostedHeader()
        render(header)
        let popup = try XCTUnwrap(allSubviews(of: header).compactMap { $0 as? NSPopUpButton }.first)

        render(header, isRenamingList: true)
        let editor = try focusedRenameEditor(in: header)

        let field = try XCTUnwrap(renameField(in: header))
        XCTAssertTrue(popup.isHidden)
        XCTAssertFalse(field.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(field.stringValue, "Groceries")
        XCTAssertTrue(window?.firstResponder === editor, "the field takes focus")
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
        let editor = try focusedRenameEditor(in: header)

        editor.string = "  Errands "
        pressReturn(in: editor)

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
        let field = try XCTUnwrap(renameField(in: header))
        let editor = try focusedRenameEditor(in: header)

        editor.string = "   "
        pressReturn(in: editor)
        XCTAssertEqual(cancels, 1)

        window?.makeFirstResponder(field)
        let editorAgain = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editorAgain.string = " Groceries "
        pressReturn(in: editorAgain)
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
        let editor = try focusedRenameEditor(in: header)

        editor.string = "Errands"
        pressEscape(in: editor)

        XCTAssertEqual(cancels, 1)
        XCTAssertTrue(committed.isEmpty)
    }

    /// The other pane renaming the same list must not replace what is being
    /// typed; an untouched field follows the new title.
    func testRenamingTheListElsewhereKeepsTypedText() throws {
        let header = makeHostedHeader()
        func render(title: String) {
            header.render(
                listTitle: title,
                taskLists: [lists[0], TaskList(id: "list-groceries", title: title, selfLink: nil, updated: nil)],
                selectedListID: "list-groceries",
                sortOrder: .myOrder,
                isLoading: false,
                isRenamingList: true
            )
        }
        var committed: [String] = []
        header.onCommitRenameList = { committed.append($0) }
        render(title: "Groceries")
        let editor = try focusedRenameEditor(in: header)

        render(title: "Food")
        XCTAssertEqual(try XCTUnwrap(renameField(in: header)).stringValue, "Food")

        editor.string = "Errands"
        render(title: "Shopping")
        XCTAssertEqual(try XCTUnwrap(renameField(in: header)).stringValue, "Errands")
        pressReturn(in: editor)
        XCTAssertEqual(committed, ["Errands"])
    }

    /// Deleting the list from the other pane moves this one to the next list;
    /// the rename field must go with the deleted list instead of renaming the
    /// next one.
    func testDeletingTheListElsewhereClosesItsRenameField() async throws {
        let (state, page) = try await makeHostedPage(showing: "demo-work")
        let header = try header(of: page)
        header.onBeginRenameList?()
        let field = try XCTUnwrap(renameField(in: header))
        XCTAssertFalse(field.isHiddenOrHasHiddenAncestor)

        let deleted = await state.deleteTaskList("demo-work")
        XCTAssertTrue(deleted)
        XCTAssertNotEqual(state.primaryPane.selectedListId, "demo-work")
        let titles = state.taskLists.map(\.title)

        for _ in 0..<100 where !field.isHiddenOrHasHiddenAncestor {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(field.isHiddenOrHasHiddenAncestor, "the field closes with its list")

        header.onCommitRenameList?("Typed For Work")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(state.taskLists.map(\.title), titles, "no other list is renamed")
    }

    /// Return pressed before the page has redrawn for another list still
    /// renames the list the field was opened for.
    func testRenameCommitGoesToTheListTheFieldWasOpenedFor() async throws {
        let (state, page) = try await makeHostedPage(showing: "demo-work")
        let header = try header(of: page)
        let otherTitle = state.taskLists.first { $0.id == "demo-personal" }?.title
        header.onBeginRenameList?()

        state.primaryPane.selectedListId = "demo-personal"
        header.onCommitRenameList?("Office")

        for _ in 0..<100 where !state.taskLists.contains(where: { $0.title == "Office" }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(state.taskLists.first { $0.title == "Office" }?.id, "demo-work")
        XCTAssertEqual(state.taskLists.first { $0.id == "demo-personal" }?.title, otherTitle)
    }

    // MARK: - Delete question

    /// Chooses Delete List… on `listID` and waits for the question.
    private func askToDelete(_ listID: String) async throws -> (AppState, TaskListAppKitViewController, InAppAlert) {
        let (state, page) = try await makeHostedPage(showing: listID)
        let item = try XCTUnwrap(page.listPickerMenu?.items.first { $0.title == "Delete List…" })
        try perform(item)
        XCTAssertNil(state.alerts.current, "the tasks are counted before asking")
        for _ in 0..<200 where state.alerts.current == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        return (state, page, try XCTUnwrap(state.alerts.current, "the question never appeared"))
    }

    func testDeleteAsksWithTheListsTaskCount() async throws {
        let (state, page, alert) = try await askToDelete("demo-work")
        let count = try await DemoTasksAPI().listTasks(listId: "demo-work", showCompleted: true, showHidden: true).count

        XCTAssertEqual(alert.title, "Delete “Work”?")
        XCTAssertTrue(alert.message.hasPrefix("Its \(count) tasks"), alert.message)
        XCTAssertTrue(state.taskLists.contains { $0.id == "demo-work" }, "nothing is deleted before the answer")
        withExtendedLifetime(page) {}
    }

    func testDeleteButtonDeletesTheList() async throws {
        let (state, page, alert) = try await askToDelete("demo-work")

        state.alerts.answer(try XCTUnwrap(alert.buttons.first { $0.role == .destructive }))

        for _ in 0..<200 where state.taskLists.contains(where: { $0.id == "demo-work" }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(state.taskLists.map(\.id), ["demo-today", "demo-personal"])
        XCTAssertNil(state.alerts.current)
        withExtendedLifetime(page) {}
    }

    func testCancelKeepsTheList() async throws {
        let (state, page, _) = try await askToDelete("demo-work")

        state.alerts.cancel()

        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(state.alerts.current)
        XCTAssertTrue(state.taskLists.contains { $0.id == "demo-work" })
        XCTAssertEqual(state.primaryPane.selectedListId, "demo-work")
        withExtendedLifetime(page) {}
    }

    /// A question about a list the pane no longer shows goes away unanswered.
    func testTheQuestionGoesWithItsList() async throws {
        let (state, page, _) = try await askToDelete("demo-work")

        await state.selectList("demo-personal")

        for _ in 0..<200 where state.alerts.current != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(state.alerts.current)
        XCTAssertTrue(state.taskLists.contains { $0.id == "demo-work" })
        withExtendedLifetime(page) {}
    }

    /// Closing the popover while the tasks are still being counted drops the
    /// request, so no question waits for the next time it opens.
    func testClosingThePopoverWhileCountingAsksNothing() async throws {
        let (state, page) = try await makeHostedPage(showing: "demo-work")
        let item = try XCTUnwrap(page.listPickerMenu?.items.first { $0.title == "Delete List…" })
        try perform(item)
        page.viewDidDisappear()

        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(state.alerts.current)
    }
}

@MainActor
@Observable
private final class PickerCounts {
    var byListID: [String: Int] = [:]
}
