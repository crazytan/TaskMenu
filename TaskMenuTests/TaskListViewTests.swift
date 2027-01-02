import AppKit
import XCTest
@testable import TaskMenu

final class TaskListViewTests: XCTestCase {
    private func makeTask(
        id: String,
        title: String = "Task",
        parent: String? = nil,
        status: TaskItem.TaskStatus = .needsAction,
        position: String? = nil,
        dueInDays: Int? = nil
    ) -> TaskItem {
        TaskItem(
            id: id,
            title: title,
            notes: nil,
            status: status,
            due: dueInDays.map { days in
                let date = Calendar.current.date(byAdding: .day, value: days, to: Date()) ?? Date()
                return DateFormatting.formatGoogleTaskDueDate(date)
            },
            selfLink: nil,
            parent: parent,
            position: position,
            updated: nil
        )
    }

    /// `AppState` on an isolated defaults suite so sort-preference writes never
    /// reach the test host's real domain.
    @MainActor
    /// Every AppState here goes through this: a bare `AppState()` reads
    /// `UserDefaults.standard`, which for the sandboxed test host is the same
    /// container the installed app writes, so a stored sort order would decide
    /// what these tests render.
    private func makeIsolatedAppState(api: (any TasksAPIProtocol)? = nil) -> AppState {
        let suiteName = "dev.crazytan.TaskMenu.tests.tasklistview.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName) ?? .standard
        userDefaults.removePersistentDomain(forName: suiteName)
        return AppState(api: api, userDefaults: userDefaults)
    }

    /// Hosts a content view in a window so outline rows get built and drag
    /// callbacks behave as they do in the app.
    @MainActor
    private func makeHostedContentView() -> TaskListContentView {
        let content = TaskListContentView()
        let host = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        host.contentView?.addSubview(content)
        content.frame = NSRect(x: 0, y: 0, width: 360, height: 400)
        return content
    }

    @MainActor
    func testTaskListScrollIndicatorsUseTransientOverlayStyle() {
        let scrollView = NSScrollView()
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = false
        scrollView.scrollerStyle = .legacy

        TaskMenuAppKit.configureTaskListScrollIndicators(scrollView)

        XCTAssertTrue(scrollView.hasVerticalScroller)
        XCTAssertFalse(scrollView.hasHorizontalScroller)
        XCTAssertTrue(scrollView.autohidesScrollers)
        XCTAssertEqual(scrollView.scrollerStyle, .overlay)
    }

    @MainActor
    func testTextFieldEscapeInvokesOnEscapeAndClaimsEvent() {
        let field = TaskMenuTextField(placeholder: "Add task")
        var escaped = false
        field.onEscape = { escaped = true }

        let handled = field.control(
            field,
            textView: NSTextView(),
            doCommandBy: #selector(NSResponder.cancelOperation(_:))
        )

        XCTAssertTrue(handled)
        XCTAssertTrue(escaped)
    }

    @MainActor
    func testTextFieldEscapeWithoutHandlerPassesThrough() {
        let field = TaskMenuTextField(placeholder: "Add task")

        let handled = field.control(
            field,
            textView: NSTextView(),
            doCommandBy: #selector(NSResponder.cancelOperation(_:))
        )

        XCTAssertFalse(handled)
    }

    func testTaskNotesPreviewTrimsWhitespace() {
        let task = TaskItem(
            id: "with-notes",
            title: "Subtask",
            notes: "  Pack the charger\n",
            status: .needsAction,
            due: nil,
            selfLink: nil,
            parent: "parent",
            position: nil,
            updated: nil
        )

        XCTAssertEqual(taskNotesPreview(for: task), "Pack the charger")
    }

    func testTaskNotesPreviewHidesEmptyNotes() {
        let task = TaskItem(
            id: "empty-notes",
            title: "Subtask",
            notes: "  \n",
            status: .needsAction,
            due: nil,
            selfLink: nil,
            parent: "parent",
            position: nil,
            updated: nil
        )

        XCTAssertNil(taskNotesPreview(for: task))
    }

    func testSubtasksWithCompletedLastPreservesRelativeOrderWithinGroups() {
        let firstDone = makeTask(id: "done-1", parent: "parent", status: .completed)
        let firstActive = makeTask(id: "active-1", parent: "parent")
        let secondDone = makeTask(id: "done-2", parent: "parent", status: .completed)
        let secondActive = makeTask(id: "active-2", parent: "parent")

        let ordered = subtasksWithCompletedLast([firstDone, firstActive, secondDone, secondActive])

        XCTAssertEqual(ordered.map(\.id), ["active-1", "active-2", "done-1", "done-2"])
    }

    func testFinalCompletedSectionExcludesCompletedSubtasksOfOpenParents() {
        let openParent = makeTask(id: "open-parent", position: "0001")
        let completedChildOfOpenParent = makeTask(
            id: "open-child-done",
            parent: "open-parent",
            status: .completed,
            position: "0001"
        )
        let completedRoot = makeTask(id: "done-root", status: .completed, position: "0002")
        let completedParent = makeTask(id: "done-parent", status: .completed, position: "0003")
        let completedChildOfCompletedParent = makeTask(
            id: "done-child",
            parent: "done-parent",
            status: .completed,
            position: "0001"
        )

        let completedTasks = completedTasksForFinalSection([
            openParent,
            completedChildOfOpenParent,
            completedRoot,
            completedParent,
            completedChildOfCompletedParent
        ])

        XCTAssertEqual(completedTasks.map(\.id), ["done-root", "done-parent", "done-child"])
    }

    func testFinalCompletedSectionIncludesIncompleteChildOfCompletedParent() {
        let completedParent = makeTask(id: "done-parent", status: .completed, position: "0001")
        let incompleteChild = makeTask(id: "open-child", parent: "done-parent", position: "0001")
        let completedChild = makeTask(
            id: "done-child",
            parent: "done-parent",
            status: .completed,
            position: "0002"
        )

        let completedTasks = completedTasksForFinalSection([
            completedParent,
            incompleteChild,
            completedChild
        ])

        XCTAssertEqual(completedTasks.map(\.id), ["done-parent", "open-child", "done-child"])
    }

    func testTaskListActivationKeyCodesAreReturnAndKeypadEnter() {
        XCTAssertTrue(TaskListKeyboardCommands.isActivationKeyCode(36)) // Return
        XCTAssertTrue(TaskListKeyboardCommands.isActivationKeyCode(76)) // keypad Enter
        XCTAssertFalse(TaskListKeyboardCommands.isActivationKeyCode(125)) // down arrow
        XCTAssertFalse(TaskListKeyboardCommands.isActivationKeyCode(126)) // up arrow
        XCTAssertFalse(TaskListKeyboardCommands.isActivationKeyCode(49)) // space
    }

    @MainActor
    func testKeyboardSelectionBrowsesWithoutOpeningAndReturnOpensSelectedTask() throws {
        let state = makeIsolatedAppState()
        state.tasks = [
            makeTask(id: "1", title: "First"),
            makeTask(id: "2", title: "Second")
        ]
        let content = TaskListContentView()
        var openedTaskIDs: [String] = []
        content.onOpenTask = { openedTaskIDs.append($0.id) }
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])

        let outline = try XCTUnwrap(findOutlineView(in: content))

        // Moving the selection (what arrow keys do) must not navigate.
        outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        outline.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        XCTAssertTrue(openedTaskIDs.isEmpty)
        XCTAssertEqual(outline.selectedRow, 1)

        // Return opens the selected row and clears the selection highlight.
        let returnKey = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "\r",
            charactersIgnoringModifiers: "\r",
            isARepeat: false,
            keyCode: 36
        ))
        outline.keyDown(with: returnKey)
        XCTAssertEqual(openedTaskIDs, ["2"])
        XCTAssertEqual(outline.selectedRow, -1)
    }

    @MainActor
    private func findOutlineView(in view: NSView) -> NSOutlineView? {
        if let outline = view as? NSOutlineView {
            return outline
        }
        for subview in view.subviews {
            if let found = findOutlineView(in: subview) {
                return found
            }
        }
        return nil
    }

    func testSearchResultCountTextUsesSingularAndPlural() {
        XCTAssertEqual(searchResultCountText(0), "0 results")
        XCTAssertEqual(searchResultCountText(1), "1 result")
        XCTAssertEqual(searchResultCountText(5), "5 results")
    }

    @MainActor
    func testCompletedSectionSourceTasksUsesFilteredSetWhileSearching() {
        let state = makeIsolatedAppState()
        state.tasks = [
            makeTask(id: "done-match", title: "Buy milk", status: .completed),
            makeTask(id: "done-other", title: "Walk dog", status: .completed),
            makeTask(id: "open-match", title: "Buy eggs")
        ]

        state.searchText = ""
        XCTAssertEqual(
            TaskListPresentation.completedSectionSourceTasks(from: state).map(\.id),
            ["done-match", "done-other", "open-match"]
        )

        state.searchText = "buy"
        XCTAssertEqual(
            TaskListPresentation.completedSectionSourceTasks(from: state).map(\.id),
            ["done-match", "open-match"]
        )
    }

    // MARK: - Side-by-side panes

    /// The content view renders whichever pane it is handed, never the primary
    /// by accident; that is what keeps the second pane from mirroring the first.
    @MainActor
    func testContentViewRendersTheGivenPaneNotThePrimary() throws {
        let state = makeIsolatedAppState()
        state.primaryPane.tasks = [makeTask(id: "a", title: "A")]
        state.secondaryPane.tasks = [makeTask(id: "b", title: "B")]
        let content = makeHostedContentView()

        content.render(appState: state, pane: state.secondaryPane, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        let outline = try XCTUnwrap(findOutlineView(in: content))
        XCTAssertEqual(rowTitles(in: outline), ["B"])

        // The default pane is still the primary for single-pane call sites.
        let primaryContent = makeHostedContentView()
        primaryContent.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        let primaryOutline = try XCTUnwrap(findOutlineView(in: primaryContent))
        XCTAssertEqual(rowTitles(in: primaryOutline), ["A"])
    }

    @MainActor
    func testDisplayHelpersHonourTheGivenPanesFilter() {
        let state = makeIsolatedAppState()
        let tasks = [
            makeTask(id: "milk", title: "Buy milk"),
            makeTask(id: "dog", title: "Walk dog")
        ]
        state.primaryPane.tasks = tasks
        state.secondaryPane.tasks = tasks
        state.secondaryPane.searchText = "buy"

        XCTAssertEqual(
            TaskListPresentation.displayRootTasks(from: state, pane: state.secondaryPane).map(\.id),
            ["milk"]
        )
        XCTAssertEqual(
            TaskListPresentation.displayRootTasks(from: state).map(\.id),
            ["milk", "dog"],
            "the primary pane has no filter"
        )
        XCTAssertEqual(
            TaskListPresentation.completedSectionSourceTasks(from: state, pane: state.secondaryPane).map(\.id),
            ["milk"]
        )
    }

    @MainActor
    func testDisplaySubtasksShowsOnlyMatchingChildrenWhileSearching() {
        let state = makeIsolatedAppState()
        state.tasks = [
            makeTask(id: "parent", title: "Errands"),
            makeTask(id: "done-child", title: "Renew passport", parent: "parent", status: .completed),
            makeTask(id: "open-child", title: "Buy stamps", parent: "parent")
        ]

        state.searchText = "passport"
        XCTAssertEqual(
            TaskListPresentation.displaySubtasks(of: "parent", from: state).map(\.id),
            ["done-child"]
        )

        state.searchText = ""
        XCTAssertEqual(
            TaskListPresentation.displaySubtasks(of: "parent", from: state).map(\.id),
            ["done-child", "open-child"]
        )
    }

    /// The Completed row's own line separates it from open tasks. With none
    /// above it, that line would double the one under the filter field.
    @MainActor
    func testCompletedRowDrawsItsLineOnlyBelowOpenTasks() throws {
        let state = makeIsolatedAppState()
        let done = makeTask(id: "done", title: "Paid rent", status: .completed)
        let open = makeTask(id: "open", title: "Water plants")
        let content = makeHostedContentView()

        func completedRowHasLine(showCompleted: Bool = false) throws -> Bool {
            content.render(appState: state, showCompleted: showCompleted, expandedCompletedSubtaskParentIDs: [])
            let outline = try XCTUnwrap(findOutlineView(in: content))
            let rows = (0..<outline.numberOfRows).compactMap {
                outline.view(atColumn: 0, row: $0, makeIfNecessary: true)
            }
            let row = try XCTUnwrap(rows.first { row in
                labels(in: row).contains { $0.stringValue.hasPrefix("Completed ·") }
            })
            return row.subviews.contains { ($0 as? NSBox)?.boxType == .separator }
        }

        state.tasks = [done]
        XCTAssertFalse(try completedRowHasLine())
        XCTAssertFalse(try completedRowHasLine(showCompleted: true))

        // These go through the animated diff, which keeps the Completed row
        // and has to reload it when its line comes or goes.
        state.tasks = [open, done]
        XCTAssertTrue(try completedRowHasLine())
        XCTAssertTrue(content.lastRenderWasAnimated)
        XCTAssertTrue(try completedRowHasLine(showCompleted: true))
        state.tasks = [done]
        XCTAssertFalse(try completedRowHasLine())
        XCTAssertTrue(content.lastRenderWasAnimated)

        // A filter that hides every open task leaves the same layout.
        state.tasks = [open, done]
        state.searchText = "rent"
        XCTAssertFalse(try completedRowHasLine())
    }

    func testCompletedSubtasksForOpenParentReturnsOnlyThatParentsCompletedChildren() {
        let firstDone = makeTask(id: "done-1", parent: "parent", status: .completed, position: "0002")
        let activeChild = makeTask(id: "active-1", parent: "parent", position: "0001")
        let otherDone = makeTask(id: "other-done", parent: "other", status: .completed, position: "0001")
        let secondDone = makeTask(id: "done-2", parent: "parent", status: .completed, position: "0003")

        let completedSubtasks = completedSubtasksForOpenParent(
            "parent",
            tasks: [firstDone, activeChild, otherDone, secondDone]
        )

        XCTAssertEqual(completedSubtasks.map(\.id), ["done-1", "done-2"])
    }

    /// The row chevron is the only way to fold subtasks away, so it has to move
    /// rows in and out of the outline, not just flip `collapsedTaskIDs`.
    @MainActor
    func testSubtaskChevronHidesAndShowsSubtaskRows() throws {
        let state = makeIsolatedAppState()
        state.tasks = [
            makeTask(id: "parent", title: "Parent", position: "0001"),
            makeTask(id: "child-1", title: "Child 1", parent: "parent", position: "0001"),
            makeTask(id: "child-2", title: "Child 2", parent: "parent", position: "0002")
        ]

        let content = TaskListContentView()
        let host = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        host.contentView?.addSubview(content)
        content.frame = NSRect(x: 0, y: 0, width: 360, height: 400)

        let render = {
            content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        }
        content.onToggleCollapsed = { taskID in
            state.toggleCollapsed(taskID)
            render()
        }

        render()
        let outline = try XCTUnwrap(findOutlineView(in: content))
        XCTAssertEqual(outline.numberOfRows, 3, "parent plus both subtasks")

        // A second render puts the view on the animated diff path, which is what
        // a chevron tap goes through in the running app.
        render()

        try clickSubtaskChevron(inRowZeroOf: outline)
        XCTAssertEqual(state.collapsedTaskIDs, ["parent"])
        XCTAssertEqual(outline.numberOfRows, 1, "subtask rows are hidden while collapsed")

        try clickSubtaskChevron(inRowZeroOf: outline)
        XCTAssertTrue(state.collapsedTaskIDs.isEmpty)
        XCTAssertEqual(outline.numberOfRows, 3, "subtask rows come back when expanded")
    }

    /// A full reload (list switch, search change) rebuilds every row, so the
    /// collapsed parents have to come back collapsed.
    @MainActor
    func testFullReloadKeepsCollapsedSubtasksHidden() throws {
        let state = makeIsolatedAppState()
        state.tasks = [
            makeTask(id: "parent", title: "Parent", position: "0001"),
            makeTask(id: "child", title: "Child", parent: "parent", position: "0001")
        ]
        state.collapsedTaskIDs = ["parent"]

        let content = TaskListContentView()
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])

        let outline = try XCTUnwrap(findOutlineView(in: content))
        XCTAssertEqual(outline.numberOfRows, 1, "collapsed parent renders without its subtask")

        state.collapsedTaskIDs = []
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        XCTAssertEqual(outline.numberOfRows, 2)
    }

    /// Google Tasks only nests one level deep, so only open top-level rows can
    /// take a subtask.
    @MainActor
    func testAddSubtaskContextItemOnlyOnOpenTopLevelRows() throws {
        let state = makeIsolatedAppState()
        state.tasks = [
            makeTask(id: "parent", title: "Parent", position: "0001"),
            makeTask(id: "child", title: "Child", parent: "parent", position: "0001"),
            makeTask(id: "done", title: "Done", status: .completed, position: "0002")
        ]

        let content = TaskListContentView()
        content.render(appState: state, showCompleted: true, expandedCompletedSubtaskParentIDs: [])

        let titles = { (row: Int) in
            (content.contextMenu(forRow: row)?.items ?? []).map(\.title)
        }
        XCTAssertEqual(titles(0), ["Add Subtask", "", "Delete"], "top-level open task")
        XCTAssertEqual(
            titles(1),
            ["Move Up", "Move Down", "Move to Top", "Move to Bottom", "Move Out of Parent", "", "Delete"],
            "subtask row"
        )
        // Row 2 is the completed-section header; row 3 is the completed task.
        XCTAssertNil(content.contextMenu(forRow: 2))
        XCTAssertEqual(titles(3), ["Delete"], "completed task row")
    }

    /// "Move to" lists the other lists on top-level rows, open or completed;
    /// a subtask cannot leave its parent, so its menu has no such item.
    @MainActor
    func testMoveToContextSubmenuListsOtherListsForTopLevelRowsOnly() throws {
        let state = makeIsolatedAppState()
        state.taskLists = [
            TaskList(id: "A", title: "A", selfLink: nil, updated: nil),
            TaskList(id: "B", title: "B", selfLink: nil, updated: nil),
            TaskList(id: "C", title: "C", selfLink: nil, updated: nil)
        ]
        state.selectedListId = "A"
        state.tasks = [
            makeTask(id: "parent", title: "Parent", position: "0001"),
            makeTask(id: "child", title: "Child", parent: "parent", position: "0001"),
            makeTask(id: "done", title: "Done", status: .completed, position: "0002")
        ]

        let content = TaskListContentView()
        content.render(appState: state, showCompleted: true, expandedCompletedSubtaskParentIDs: [])

        let titles = { (row: Int) in
            (content.contextMenu(forRow: row)?.items ?? []).map(\.title)
        }
        XCTAssertEqual(titles(0), ["Add Subtask", "Move to", "", "Delete"], "top-level open task")
        XCTAssertEqual(
            titles(1),
            ["Move Up", "Move Down", "Move to Top", "Move to Bottom", "Move Out of Parent", "", "Delete"],
            "subtask row"
        )
        XCTAssertEqual(titles(3), ["Move to", "", "Delete"], "completed top-level task")

        let moveItem = try XCTUnwrap(content.contextMenu(forRow: 0)?.items.first { $0.title == "Move to" })
        XCTAssertEqual(moveItem.submenu?.items.map(\.title), ["B", "C"], "every list but the selected one")

        var moves: [(taskID: String, listID: String)] = []
        content.onMoveTaskToList = { task, listID in moves.append((task.id, listID)) }
        let itemB = try XCTUnwrap(content.contextMenu(forRow: 0)?.items.first { $0.title == "Move to" }?.submenu?.items.first)
        _ = itemB.target?.perform(itemB.action, with: itemB)
        XCTAssertEqual(moves.map(\.taskID), ["parent"])
        XCTAssertEqual(moves.map(\.listID), ["B"])
    }

    @MainActor
    func testMoveToContextItemAbsentWithoutOtherLists() throws {
        let state = makeIsolatedAppState()
        state.taskLists = [TaskList(id: "A", title: "A", selfLink: nil, updated: nil)]
        state.selectedListId = "A"
        state.tasks = [makeTask(id: "parent", title: "Parent", position: "0001")]

        let content = TaskListContentView()
        content.render(appState: state, showCompleted: true, expandedCompletedSubtaskParentIDs: [])

        XCTAssertEqual(
            (content.contextMenu(forRow: 0)?.items ?? []).map(\.title),
            ["Add Subtask", "", "Delete"]
        )
    }

    /// The field belongs directly under the parent row, because that is where
    /// the Tasks API drops a new subtask: `tasks.insert` with a `parent` and no
    /// `previous` makes it the first child.
    @MainActor
    func testAddSubtaskFieldOpensAboveExistingSubtasks() throws {
        let state = makeIsolatedAppState()
        state.tasks = [
            makeTask(id: "parent", title: "Parent", position: "0001"),
            makeTask(id: "child", title: "Child", parent: "parent", position: "0001")
        ]

        let content = TaskListContentView()
        content.render(
            appState: state,
            showCompleted: false,
            expandedCompletedSubtaskParentIDs: [],
            addingSubtaskParentID: "parent"
        )

        let outline = try XCTUnwrap(findOutlineView(in: content))
        XCTAssertEqual(outline.numberOfRows, 3)
        _ = try addSubtaskField(inRow: 1, of: outline)
        let subtaskRow = try XCTUnwrap(outline.view(atColumn: 0, row: 2, makeIfNecessary: true))
        XCTAssertTrue(textFields(in: subtaskRow).isEmpty, "the existing subtask follows the field")
    }

    /// The inline field has to show up even under a parent that had no
    /// subtasks, which is the case where the outline still thinks the row is a
    /// leaf. The second render puts the view on the animated diff path, the one
    /// a context-menu tap goes through in the running app.
    @MainActor
    func testAddSubtaskFieldOpensUnderParentWithoutSubtasksAndCommitsOnEnter() throws {
        let state = makeIsolatedAppState()
        state.tasks = [makeTask(id: "solo", title: "Solo", position: "0001")]

        let content = TaskListContentView()
        let host = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        host.contentView?.addSubview(content)
        content.frame = NSRect(x: 0, y: 0, width: 360, height: 400)

        var addedSubtasks: [(title: String, parentID: String)] = []
        var cancelCount = 0
        content.onAddSubtask = { addedSubtasks.append((title: $0, parentID: $1)) }
        content.onCancelAddSubtask = { cancelCount += 1 }

        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        let outline = try XCTUnwrap(findOutlineView(in: content))
        XCTAssertEqual(outline.numberOfRows, 1)

        content.render(
            appState: state,
            showCompleted: false,
            expandedCompletedSubtaskParentIDs: [],
            addingSubtaskParentID: "solo"
        )
        XCTAssertEqual(outline.numberOfRows, 2, "the inline field opens under the parent")

        let field = try XCTUnwrap(addSubtaskField(inRow: 1, of: outline))
        field.stringValue = "Pack the charger"
        _ = field.sendAction(field.action, to: field.target)
        XCTAssertEqual(addedSubtasks.map(\.title), ["Pack the charger"])
        XCTAssertEqual(addedSubtasks.map(\.parentID), ["solo"])
        XCTAssertEqual(field.stringValue, "", "the field clears for the next subtask")
        XCTAssertEqual(cancelCount, 0, "a committed subtask leaves the field open")

        // An empty Enter and Escape both close the field.
        _ = field.sendAction(field.action, to: field.target)
        XCTAssertEqual(cancelCount, 1)
        _ = field.control(
            field,
            textView: NSTextView(),
            doCommandBy: #selector(NSResponder.cancelOperation(_:))
        )
        XCTAssertEqual(cancelCount, 2)
    }

    /// End to end through `AppState` and the demo API, which stores a subtask
    /// the way the Tasks API does for `tasks.insert` without `previous`:
    /// first child, siblings renumbered, only the new task's position handed
    /// back. The committed subtask has to render in the row right under the
    /// field, ahead of the older subtasks, and a refresh (the server's order)
    /// must leave it there.
    @MainActor
    func testCommittedSubtaskRendersUnderTheFieldAndStaysPutAfterRefresh() async throws {
        let state = makeIsolatedAppState(api: DemoTasksAPI())
        state.isSignedIn = true
        state.selectedListId = "demo-today"
        await state.refreshTasks()
        XCTAssertEqual(
            state.subtasks(of: "today-review").map(\.title),
            ["Sync the API client changes", "Leave notes on the test plan"]
        )

        let content = TaskListContentView()
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        content.render(
            appState: state,
            showCompleted: false,
            expandedCompletedSubtaskParentIDs: [],
            addingSubtaskParentID: "today-review"
        )
        let outline = try XCTUnwrap(findOutlineView(in: content))
        XCTAssertEqual(
            Array(rowTitles(in: outline)[1...4]),
            ["Review pull requests", "<add subtask>", "Sync the API client changes", "Leave notes on the test plan"]
        )

        let created = await state.addSubtask(title: "Ping the reviewers", parentId: "today-review")
        XCTAssertNotNil(created)
        content.render(
            appState: state,
            showCompleted: false,
            expandedCompletedSubtaskParentIDs: [],
            addingSubtaskParentID: "today-review"
        )
        let expectedRows = [
            "Review pull requests",
            "<add subtask>",
            "Ping the reviewers",
            "Sync the API client changes",
            "Leave notes on the test plan",
        ]
        XCTAssertEqual(Array(rowTitles(in: outline)[1...5]), expectedRows)

        await state.refreshTasks()
        content.render(
            appState: state,
            showCompleted: false,
            expandedCompletedSubtaskParentIDs: [],
            addingSubtaskParentID: "today-review"
        )
        XCTAssertEqual(Array(rowTitles(in: outline)[1...5]), expectedRows, "the server's order matches the optimistic one")
    }

    // MARK: - Sort Order

    @MainActor
    func testSortMenuListsOrdersWithCheckmarkOnCurrentOrder() throws {
        let header = TaskListHeaderView()
        header.render(listTitle: "Tasks", taskLists: [], selectedListID: nil, sortOrder: .dueDate, isLoading: false)

        let sortMenu = header.sortMenu()
        XCTAssertEqual(sortMenu.items.map(\.title), ["My order", "Scheduled", "Last modified", "", "Reverse order"])
        XCTAssertTrue(sortMenu.items[3].isSeparatorItem)
        XCTAssertEqual(sortMenu.items.map(\.state), [.off, .on, .off, .off, .off])
    }

    @MainActor
    func testSortMenuChecksReverseOrderWhenReversed() throws {
        let header = TaskListHeaderView()
        header.render(
            listTitle: "Tasks", taskLists: [], selectedListID: nil,
            sortOrder: .lastModified, isSortReversed: true, isLoading: false
        )

        let sortMenu = header.sortMenu()
        XCTAssertEqual(sortMenu.items.map(\.state), [.off, .off, .on, .off, .on])
    }

    @MainActor
    func testReverseOrderItemRequestsToggle() throws {
        let header = TaskListHeaderView()
        header.render(listTitle: "Tasks", taskLists: [], selectedListID: nil, sortOrder: .myOrder, isLoading: false)
        var toggles = 0
        header.onToggleSortReversed = { toggles += 1 }

        let reverseItem = try XCTUnwrap(header.sortMenu().items.first { $0.title == "Reverse order" })
        let action = try XCTUnwrap(reverseItem.action)
        _ = reverseItem.target?.perform(action, with: reverseItem)

        XCTAssertEqual(toggles, 1)
    }

    /// The sort button names the current sort and stands out whenever the
    /// list is not in plain My order.
    @MainActor
    func testSortButtonReflectsCurrentSort() throws {
        let header = TaskListHeaderView()
        header.render(listTitle: "Tasks", taskLists: [], selectedListID: nil, sortOrder: .myOrder, isLoading: false)
        let button = try XCTUnwrap(buttons(in: header).first { $0.accessibilityLabel() == "Sort tasks" })
        XCTAssertEqual(button.toolTip, "Sorted by My order")
        XCTAssertNil(button.contentTintColor)

        header.render(
            listTitle: "Tasks", taskLists: [], selectedListID: nil,
            sortOrder: .dueDate, isSortReversed: true, isLoading: false
        )
        XCTAssertEqual(button.toolTip, "Sorted by Scheduled, reversed")
        XCTAssertEqual(button.contentTintColor, .controlAccentColor)

        header.render(
            listTitle: "Tasks", taskLists: [], selectedListID: nil,
            sortOrder: .myOrder, isSortReversed: true, isLoading: false
        )
        XCTAssertEqual(button.toolTip, "Sorted by My order, reversed")
        XCTAssertEqual(button.contentTintColor, .controlAccentColor)
    }

    /// Sorting and layout have dedicated header buttons.
    @MainActor
    func testOverflowMenuNoLongerCarriesSortBy() throws {
        let header = TaskListHeaderView()
        header.render(listTitle: "Tasks", taskLists: [], selectedListID: nil, sortOrder: .dueDate, isLoading: false)

        let menu = header.overflowMenu()
        XCTAssertEqual(menu.items.map(\.title), ["Settings…", "Support TaskMenu…", "Quit"])
    }

    @MainActor
    func testHeaderLayoutButtonShowsStateAndToggles() throws {
        let header = TaskListHeaderView()
        header.render(listTitle: "Tasks", taskLists: [], selectedListID: nil, sortOrder: .myOrder, isLoading: false)
        var toggleCount = 0
        header.onToggleSideBySide = {
            toggleCount += 1
            header.isSideBySideEnabled.toggle()
        }

        let button = try XCTUnwrap(buttons(in: header).first {
            $0.accessibilityLabel() == "Two lists side by side"
        })
        XCTAssertNotNil(button.image)
        XCTAssertEqual(button.state, .off)
        XCTAssertEqual(button.toolTip, "Show two lists side by side")
        header.isSideBySideEnabled = true
        XCTAssertEqual(button.state, .on)
        XCTAssertEqual(button.toolTip, "Show one list")

        button.performClick(nil)
        XCTAssertEqual(toggleCount, 1)
        XCTAssertFalse(header.isSideBySideEnabled)
        XCTAssertEqual(button.state, .off)
        button.performClick(nil)
        XCTAssertEqual(toggleCount, 2)
        XCTAssertTrue(header.isSideBySideEnabled)
        XCTAssertEqual(button.state, .on)
    }

    @MainActor
    func testSortMenuItemReportsSelectedOrder() throws {
        let header = TaskListHeaderView()
        header.render(listTitle: "Tasks", taskLists: [], selectedListID: nil, sortOrder: .dueDate, isLoading: false)
        var selected: [TaskSortOrder] = []
        header.onSelectSortOrder = { selected.append($0) }

        let myOrderItem = try XCTUnwrap(header.sortMenu().items.first { $0.title == "My order" })
        let action = try XCTUnwrap(myOrderItem.action)
        _ = myOrderItem.target?.perform(action, with: myOrderItem)

        XCTAssertEqual(selected, [.myOrder])
    }

    /// Drop indices only map back to Google positions while the list shows
    /// them, so a due-date sort has to turn dragging off.
    @MainActor
    func testDragIsDisabledWhileSortedByDueDate() throws {
        let state = makeIsolatedAppState()
        state.tasks = [
            makeTask(id: "later", title: "Later", position: "0001", dueInDays: 5),
            makeTask(id: "overdue", title: "Overdue", position: "0002", dueInDays: -1)
        ]
        let content = makeHostedContentView()
        let render = {
            content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        }

        render()
        let outline = try XCTUnwrap(findOutlineView(in: content))
        let item = try XCTUnwrap(outline.item(atRow: 0))
        XCTAssertNotNil(content.outlineView(outline, pasteboardWriterForItem: item))

        state.taskSortOrder = .dueDate
        render()
        let sortedItem = try XCTUnwrap(outline.item(atRow: 0))
        XCTAssertNil(content.outlineView(outline, pasteboardWriterForItem: sortedItem))

        state.taskSortOrder = .myOrder
        render()
        let restoredItem = try XCTUnwrap(outline.item(atRow: 0))
        XCTAssertNotNil(content.outlineView(outline, pasteboardWriterForItem: restoredItem))
    }

    @MainActor
    func testDragStaysEnabledWhileMyOrderIsReversed() throws {
        let state = makeIsolatedAppState()
        state.tasks = [
            makeTask(id: "first", title: "First", position: "0001"),
            makeTask(id: "second", title: "Second", position: "0002")
        ]
        let content = makeHostedContentView()
        let render = {
            content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        }

        state.isTaskSortReversed = true
        render()
        let outline = try XCTUnwrap(findOutlineView(in: content))
        XCTAssertEqual(rowTitles(in: outline), ["Second", "First"])
        let item = try XCTUnwrap(outline.item(atRow: 0))
        XCTAssertNotNil(content.outlineView(outline, pasteboardWriterForItem: item))
    }

    // MARK: - Move commands

    /// Google order: a, b (with subtask b1), c.
    @MainActor
    private func makeMoveCommandState() -> AppState {
        let state = makeIsolatedAppState()
        state.tasks = [
            makeTask(id: "a", title: "A", position: "0001"),
            makeTask(id: "b", title: "B", position: "0002"),
            makeTask(id: "b1", title: "B1", parent: "b", position: "0001"),
            makeTask(id: "c", title: "C", position: "0003")
        ]
        return state
    }

    @MainActor
    func testMoveItemsInTheContextMenuDimWhatCannotApply() throws {
        let state = makeMoveCommandState()
        let content = TaskListContentView()
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        // Rows: A, B, B1, C.
        let menu = try XCTUnwrap(content.contextMenu(forRow: 0))
        XCTAssertEqual(
            menu.items.map(\.title),
            ["Add Subtask", "", "Move Up", "Move Down", "Move to Top", "Move to Bottom", "Make Subtask", "", "Delete"]
        )
        let enabled = { (menu: NSMenu, title: String) in menu.items.first { $0.title == title }?.isEnabled }
        XCTAssertEqual(enabled(menu, "Move Up"), false)
        XCTAssertEqual(enabled(menu, "Move to Top"), false)
        XCTAssertEqual(enabled(menu, "Move Down"), true)
        XCTAssertEqual(enabled(menu, "Make Subtask"), false, "nothing above")

        let bMenu = try XCTUnwrap(content.contextMenu(forRow: 1))
        XCTAssertEqual(enabled(bMenu, "Make Subtask"), false, "B has a subtask")
        let cMenu = try XCTUnwrap(content.contextMenu(forRow: 3))
        XCTAssertEqual(enabled(cMenu, "Make Subtask"), true)
        XCTAssertEqual(enabled(cMenu, "Move Down"), false)

        let down = try XCTUnwrap(menu.items.first { $0.title == "Move Down" })
        XCTAssertEqual(down.keyEquivalent, String(UnicodeScalar(NSDownArrowFunctionKey)!))
        XCTAssertEqual(down.keyEquivalentModifierMask, [.option, .command])
        let top = try XCTUnwrap(menu.items.first { $0.title == "Move to Top" })
        XCTAssertEqual(top.keyEquivalentModifierMask, [.shift, .option, .command])
        let nest = try XCTUnwrap(cMenu.items.first { $0.title == "Make Subtask" })
        XCTAssertEqual(nest.keyEquivalent, "]")
        XCTAssertEqual(nest.keyEquivalentModifierMask, [.command])

        var moves: [(String, TaskMoveCommand)] = []
        content.onMoveTaskCommand = { task, command in moves.append((task.id, command)) }
        _ = down.target?.perform(down.action, with: down)
        XCTAssertEqual(moves.map(\.0), ["a"])
        XCTAssertEqual(moves.map(\.1), [.down])
    }

    @MainActor
    func testMoveItemsAreHiddenUnderOtherSortsAndWhileSearching() throws {
        let state = makeMoveCommandState()
        let content = TaskListContentView()
        let titles = { (content.contextMenu(forRow: 0)?.items ?? []).map(\.title) }

        state.taskSortOrder = .dueDate
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        XCTAssertFalse(titles().contains("Move Down"))

        state.taskSortOrder = .myOrder
        state.searchText = "A"
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        XCTAssertFalse(titles().contains("Move Down"))

        state.searchText = ""
        state.isTaskSortReversed = true
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        // Reversed rows: C, B, B1, A; C is on top, so it can only go down.
        let menu = try XCTUnwrap(content.contextMenu(forRow: 0))
        XCTAssertEqual(menu.items.first { $0.title == "Move Up" }?.isEnabled, false)
        XCTAssertEqual(menu.items.first { $0.title == "Move Down" }?.isEnabled, true)
    }

    @MainActor
    func testMoveShortcutOnTheSelectedRowRoutesTheCommand() throws {
        let state = makeMoveCommandState()
        let content = makeHostedContentView()
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        let outline = try XCTUnwrap(findOutlineView(in: content) as? TaskListOutlineView)
        var moves: [(String, TaskMoveCommand)] = []
        content.onMoveTaskCommand = { task, command in moves.append((task.id, command)) }

        let press = { (keyCode: UInt16, characters: String, flags: NSEvent.ModifierFlags) in
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: outline.window?.windowNumber ?? 0, context: nil,
                characters: characters, charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: keyCode
            ))
            outline.keyDown(with: event)
        }

        outline.selectRowIndexes(IndexSet(integer: 3), byExtendingSelection: false)
        try press(126, String(UnicodeScalar(NSUpArrowFunctionKey)!), [.option, .command])
        try press(30, "]", [.command])
        try press(125, String(UnicodeScalar(NSDownArrowFunctionKey)!), [.option, .command])
        XCTAssertEqual(moves.map(\.0), ["c", "c"], "C is last, so Move Down does not apply")
        XCTAssertEqual(moves.map(\.1), [.up, .makeSubtask])

        outline.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        try press(33, "[", [.command])
        XCTAssertEqual(moves.last?.0, "b1")
        XCTAssertEqual(moves.last?.1, .moveOutOfParent)
    }

    /// A Move shortcut that does nothing must not reach `NSOutlineView`, which
    /// would read it as an arrow key and select another row; the next press
    /// would then move that one.
    @MainActor
    func testMoveShortcutThatCannotApplyIsUsedUpWithoutChangingTheSelection() throws {
        let state = makeMoveCommandState()
        state.tasks.append(makeTask(id: "done", title: "Done", status: .completed, position: "0004"))
        let content = makeHostedContentView()
        let outline = try XCTUnwrap(findOutlineView(in: content) as? TaskListOutlineView)
        let window = try XCTUnwrap(outline.window)
        var moves: [String] = []
        content.onMoveTaskCommand = { task, _ in moves.append(task.id) }

        let up = String(UnicodeScalar(NSUpArrowFunctionKey)!)
        let down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
        let shortcuts: [(name: String, keyCode: UInt16, characters: String, flags: NSEvent.ModifierFlags)] = [
            ("Move Up", 126, up, [.option, .command]),
            ("Move Down", 125, down, [.option, .command]),
            ("Move to Top", 126, up, [.option, .command, .shift]),
            ("Move to Bottom", 125, down, [.option, .command, .shift]),
            ("Make Subtask", 30, "]", [.command]),
            ("Move Out of Parent", 33, "[", [.command])
        ]
        /// Presses `names` on `row` (-1 for no selection) both ways a key can
        /// arrive: as a key equivalent and as a plain key press.
        func press(_ names: [String]? = nil, on row: Int, _ what: String, line: UInt = #line) throws {
            for shortcut in shortcuts where names?.contains(shortcut.name) ?? true {
                let event = try XCTUnwrap(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: shortcut.flags, timestamp: 0,
                    windowNumber: window.windowNumber, context: nil,
                    characters: shortcut.characters, charactersIgnoringModifiers: shortcut.characters,
                    isARepeat: false, keyCode: shortcut.keyCode
                ))
                outline.selectRowIndexes(row < 0 ? [] : IndexSet(integer: row), byExtendingSelection: false)
                XCTAssertTrue(window.makeFirstResponder(outline))
                XCTAssertTrue(outline.performKeyEquivalent(with: event), "\(shortcut.name), \(what)", line: line)
                XCTAssertEqual(outline.selectedRow, row, "\(shortcut.name) as a key equivalent, \(what)", line: line)
                outline.keyDown(with: event)
                XCTAssertEqual(outline.selectedRow, row, "\(shortcut.name) as a key press, \(what)", line: line)
            }
        }
        func render(showCompleted: Bool = false, addingSubtaskParentID: String? = nil) {
            content.render(
                appState: state, showCompleted: showCompleted,
                expandedCompletedSubtaskParentIDs: [], addingSubtaskParentID: addingSubtaskParentID
            )
        }

        // Rows: A, B, B1, C.
        render()
        try press(["Move Up", "Move to Top", "Move Out of Parent"], on: 0, "first row")
        try press(["Move Down", "Move to Bottom", "Move Out of Parent"], on: 3, "last row")
        try press(["Move Up", "Move Down", "Move to Top", "Move to Bottom", "Make Subtask"], on: 2, "only subtask")
        try press(on: -1, "nothing selected")

        render(addingSubtaskParentID: "b")
        try press(on: 0, "while adding a subtask")

        render(showCompleted: true)
        let doneRow = try XCTUnwrap(rowTitles(in: outline).firstIndex(of: "Done"))
        try press(on: doneRow, "completed row")

        state.taskSortOrder = .dueDate
        render()
        try press(on: 0, "sorted by due date")

        state.taskSortOrder = .myOrder
        state.searchText = "C"
        render()
        try press(on: 0, "searching")

        XCTAssertTrue(moves.isEmpty)
    }

    /// The moved row stays selected after the list re-renders in its new order.
    @MainActor
    func testMovedRowStaysSelectedAfterTheReorder() throws {
        let state = makeMoveCommandState()
        let content = makeHostedContentView()
        let render = { content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: []) }
        render()
        let outline = try XCTUnwrap(findOutlineView(in: content))
        content.onMoveTaskCommand = { task, command in
            let target = taskMoveDestination(for: command, taskID: task.id, in: state.tasks, rootsReversed: false)!
            state.tasks = tasksReorderedAfterMove(
                state.tasks, movedTaskID: task.id, newParentID: target.parentID, previousTaskID: target.previousTaskID
            )!
        }

        outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        XCTAssertTrue(content.performMoveCommand(.down))
        render()

        XCTAssertEqual(rowTitles(in: outline), ["B", "B1", "A", "C"])
        XCTAssertEqual(outline.selectedRow, 2)
    }

    /// Deleting, completing or nesting the task whose inline subtask field is
    /// open takes the field away, so Move and dragging come back.
    @MainActor
    func testLosingTheParentOfTheSubtaskFieldBringsMoveAndDraggingBack() async throws {
        let losses: [(String, (AppState) -> Void)] = [
            ("deleted", { $0.tasks.removeAll { $0.id == "b" || $0.parent == "b" } }),
            ("completed", { state in
                for index in state.tasks.indices where ["b", "b1"].contains(state.tasks[index].id) {
                    state.tasks[index].isCompleted = true
                }
            }),
            ("nested", { state in
                state.tasks.removeAll { $0.id == "b1" }
                state.tasks[state.tasks.firstIndex { $0.id == "b" }!].parent = "a"
            })
        ]
        for (what, lose) in losses {
            let state = makeMoveCommandState()
            state.isSignedIn = true
            let page = TaskListAppKitViewController(
                appState: state, pane: state.primaryPane, onOpenSettings: {}, onRequestClose: {}
            )
            let content = try XCTUnwrap(findContentView(in: page.view))
            let outline = try XCTUnwrap(findOutlineView(in: content))
            func canMoveAndDrag() -> Bool {
                let titles = (content.contextMenu(forRow: 0)?.items ?? []).map(\.title)
                let writer = outline.item(atRow: 0).flatMap { content.outlineView(outline, pasteboardWriterForItem: $0) }
                XCTAssertEqual(titles.contains("Move Down"), writer != nil, "\(what): Move and dragging go together")
                return writer != nil
            }
            XCTAssertTrue(canMoveAndDrag())

            content.onBeginAddSubtask?(try XCTUnwrap(state.tasks.first { $0.id == "b" }))
            XCTAssertTrue(rowTitles(in: outline).contains("<add subtask>"))
            XCTAssertFalse(canMoveAndDrag(), "\(what): off while the field is open")

            // A change elsewhere leaves the field open.
            state.tasks.append(makeTask(id: "d", title: "D", position: "0009"))
            for _ in 0..<200 where !rowTitles(in: outline).contains("D") {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertTrue(rowTitles(in: outline).contains("<add subtask>"), what)

            lose(state)
            for _ in 0..<200 where rowTitles(in: outline).contains("<add subtask>") {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertFalse(rowTitles(in: outline).contains("<add subtask>"), what)
            XCTAssertTrue(canMoveAndDrag(), "\(what): back once the parent is gone")
        }
    }

    /// Sorting closes the field; what was typed is there when it opens again.
    @MainActor
    func testAHalfTypedSubtaskComesBackAfterSorting() async throws {
        let state = makeMoveCommandState()
        state.isSignedIn = true
        let page = TaskListAppKitViewController(
            appState: state, pane: state.primaryPane, onOpenSettings: {}, onRequestClose: {}
        )
        let content = try XCTUnwrap(findContentView(in: page.view))
        let outline = try XCTUnwrap(findOutlineView(in: content))
        let header = try XCTUnwrap(page.view.firstDescendant(of: TaskListHeaderView.self))
        func field() -> TaskMenuTextField? {
            (0..<outline.numberOfRows).lazy.compactMap {
                outline.view(atColumn: 0, row: $0, makeIfNecessary: true)?.firstDescendant(of: TaskMenuTextField.self)
            }.first
        }
        let task = try XCTUnwrap(state.tasks.first { $0.id == "b" })
        content.onBeginAddSubtask?(task)
        let typed = try XCTUnwrap(field())
        typed.stringValue = "Half typed"
        typed.onChange?("Half typed")

        header.onSelectSortOrder?(.dueDate)
        for _ in 0..<200 where field() != nil { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNil(field())
        content.onBeginAddSubtask?(task)
        XCTAssertEqual(field()?.stringValue, "Half typed")

        // Escape asks, and then it is gone for good.
        field()?.onEscape?()
        XCTAssertEqual(state.alerts.current, .discardSubtask)
        state.alerts.answer(try XCTUnwrap(state.alerts.current?.buttons.last))
        XCTAssertNil(field())
        content.onBeginAddSubtask?(task)
        XCTAssertEqual(field()?.stringValue, "")
    }

    @MainActor
    private func findContentView(in view: NSView) -> TaskListContentView? {
        (view as? TaskListContentView) ?? view.subviews.lazy.compactMap { self.findContentView(in: $0) }.first
    }

    /// The list scrolls to a moved row once, when the move shows; later
    /// renders (a refresh, a completed task) leave the scroll position alone.
    @MainActor
    func testTheListScrollsToAMovedRowOnlyWhenTheMoveShows() throws {
        let state = makeIsolatedAppState()
        state.tasks = (0..<40).map { makeTask(id: "t\($0)", title: "T\($0)", position: String(format: "%04d", $0)) }
        let content = makeHostedContentView()
        let render = { content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: []) }
        content.widthAnchor.constraint(equalToConstant: 360).isActive = true
        content.heightAnchor.constraint(equalToConstant: 400).isActive = true
        render()
        content.window?.layoutIfNeeded()
        let outline = try XCTUnwrap(findOutlineView(in: content))
        var requested: (task: TaskItem, command: TaskMoveCommand)?
        content.onMoveTaskCommand = { requested = ($0, $1) }

        outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        XCTAssertTrue(content.performMoveCommand(.bottom))
        render()
        XCTAssertEqual(content.scrollOffset.y, 0, "nothing moved yet")

        let move = try XCTUnwrap(requested)
        let target = try XCTUnwrap(
            taskMoveDestination(for: move.command, taskID: move.task.id, in: state.tasks, rootsReversed: false)
        )
        state.tasks = try XCTUnwrap(tasksReorderedAfterMove(
            state.tasks, movedTaskID: move.task.id, newParentID: target.parentID, previousTaskID: target.previousTaskID
        ))
        render()
        XCTAssertEqual(outline.selectedRow, 39)
        XCTAssertTrue(outline.rows(in: outline.visibleRect).contains(39), "scrolled to the row's new place")

        content.restoreScrollOffset(.zero)
        state.tasks[5].isCompleted = true
        render()
        XCTAssertEqual(content.scrollOffset.y, 0, "a later render must not scroll back to it")
        XCTAssertEqual(outline.selectedRow, 38, "still selected")
    }

    /// Reversing reorders every root at once, so it takes the plain-reload
    /// path like a sort change instead of animating a diff.
    @MainActor
    func testTogglingReverseOrderTakesThePlainReloadPath() throws {
        let state = makeIsolatedAppState()
        state.tasks = [
            makeTask(id: "first", title: "First", position: "0001"),
            makeTask(id: "second", title: "Second", position: "0002")
        ]
        let content = makeHostedContentView()
        let render = {
            content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        }

        render()
        render()
        XCTAssertTrue(content.lastRenderWasAnimated, "an unchanged context re-renders through the animated diff")

        state.isTaskSortReversed = true
        render()
        XCTAssertFalse(content.lastRenderWasAnimated, "turning Reverse order on reloads instead of animating")
        let outline = try XCTUnwrap(findOutlineView(in: content))
        XCTAssertEqual(rowTitles(in: outline), ["Second", "First"])

        state.isTaskSortReversed = false
        render()
        XCTAssertFalse(content.lastRenderWasAnimated, "turning Reverse order off reloads too")
        XCTAssertEqual(rowTitles(in: outline), ["First", "Second"])
    }

    @MainActor
    func testDueDateSortReordersVisibleRows() throws {
        let state = makeIsolatedAppState()
        state.tasks = [
            makeTask(id: "later", title: "Later", position: "0001", dueInDays: 5),
            makeTask(id: "overdue", title: "Overdue", position: "0002", dueInDays: -1),
            makeTask(id: "none", title: "Undated", position: "0000")
        ]
        let content = makeHostedContentView()
        let render = {
            content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        }

        render()
        let outline = try XCTUnwrap(findOutlineView(in: content))
        XCTAssertEqual(rowTitles(in: outline), ["Undated", "Later", "Overdue"])

        state.taskSortOrder = .dueDate
        render()
        XCTAssertEqual(rowTitles(in: outline), ["Overdue", "Later", "Undated"])
    }

    // MARK: - List picker and New List field

    @MainActor
    private func makeHostedHeaderView() -> TaskListHeaderView {
        let header = TaskListHeaderView()
        let host = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 60),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        host.contentView?.addSubview(header)
        header.frame = NSRect(x: 0, y: 0, width: 320, height: 40)
        return header
    }

    private func makeLists(_ titles: [String]) -> [TaskList] {
        titles.map { TaskList(id: "list-\($0)", title: $0, selfLink: nil, updated: nil) }
    }

    @MainActor
    func testListPickerMenuOffersNewListAndStaysEnabledForOneList() throws {
        let header = makeHostedHeaderView()
        header.render(
            listTitle: "Inbox",
            taskLists: makeLists(["Inbox"]),
            selectedListID: "list-Inbox",
            sortOrder: .myOrder,
            isLoading: false
        )
        let popup = try XCTUnwrap(findPopUpButton(in: header))
        XCTAssertTrue(popup.isEnabled, "one list still needs the picker for New List…")
        let items = try XCTUnwrap(popup.menu?.items)
        XCTAssertEqual(
            items.map(\.title),
            ["Today", "Scheduled", "All", "Completed", "", "Inbox", "", "New List…", "Rename List…", "Delete List…"]
        )
        XCTAssertTrue(items[4].isSeparatorItem)
        XCTAssertTrue(items[6].isSeparatorItem)
        XCTAssertTrue(items[7].isEnabled)

        header.render(listTitle: "Tasks", taskLists: [], selectedListID: nil, sortOrder: .myOrder, isLoading: false)
        XCTAssertEqual(popup.menu?.items.map(\.title), ["New List…"])
        XCTAssertTrue(popup.isEnabled)
    }

    @MainActor
    func testChoosingNewListFiresBeginCallbackAndRestoresSelection() throws {
        let header = makeHostedHeaderView()
        header.render(
            listTitle: "B",
            taskLists: makeLists(["A", "B"]),
            selectedListID: "list-B",
            sortOrder: .myOrder,
            isLoading: false
        )
        var beginCount = 0
        header.onBeginNewList = { beginCount += 1 }
        let popup = try XCTUnwrap(findPopUpButton(in: header))
        let menu = try XCTUnwrap(popup.menu)
        XCTAssertEqual(
            menu.items.map(\.title),
            ["Today", "Scheduled", "All", "Completed", "", "A", "B", "", "New List…", "Rename List…", "Delete List…"]
        )
        XCTAssertEqual(popup.indexOfSelectedItem, 6)

        // The item's own action.
        menu.performActionForItem(at: 8)
        XCTAssertEqual(beginCount, 1)
        XCTAssertEqual(popup.indexOfSelectedItem, 6, "the picker snaps back to the current list")

        // The popup's action, with "New List…" selected.
        popup.selectItem(at: 8)
        _ = popup.sendAction(popup.action, to: popup.target)
        XCTAssertEqual(beginCount, 2)
        XCTAssertEqual(popup.indexOfSelectedItem, 6)
    }

    @MainActor
    func testNewListFieldSwapsInAndCommitsTrimmedTitleOnEnter() throws {
        let header = makeHostedHeaderView()
        let lists = makeLists(["Inbox"])
        var committed: [String] = []
        var cancelCount = 0
        header.onCommitNewList = { committed.append($0) }
        header.onCancelNewList = { cancelCount += 1 }
        let render = { (composing: Bool, loading: Bool) in
            header.render(
                listTitle: "Inbox",
                taskLists: lists,
                selectedListID: "list-Inbox",
                sortOrder: .myOrder,
                isLoading: loading,
                isComposingNewList: composing
            )
        }

        render(false, false)
        let popup = try XCTUnwrap(findPopUpButton(in: header))
        let field = try XCTUnwrap(findTextField(in: header, accessibilityLabel: "New list name"))
        XCTAssertFalse(popup.isHidden)
        XCTAssertTrue(field.isHiddenOrHasHiddenAncestor)

        render(true, false)
        XCTAssertTrue(popup.isHidden)
        XCTAssertFalse(field.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(field.stringValue, "")

        field.stringValue = "  Errands "
        _ = field.sendAction(field.action, to: field.target)
        XCTAssertEqual(committed, ["Errands"])
        XCTAssertEqual(cancelCount, 0)

        render(false, false)
        XCTAssertFalse(popup.isHidden)
        XCTAssertTrue(field.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(field.stringValue, "")

        // Background re-renders while composing keep what was typed.
        render(true, false)
        field.stringValue = "Groceries"
        render(true, true)
        render(true, false)
        XCTAssertEqual(field.stringValue, "Groceries")
        XCTAssertTrue(popup.isHidden)
    }

    @MainActor
    func testNewListFieldEmptyEnterAndEscapeCancel() throws {
        let header = makeHostedHeaderView()
        var committed: [String] = []
        var cancelCount = 0
        header.onCommitNewList = { committed.append($0) }
        header.onCancelNewList = { cancelCount += 1 }
        header.render(
            listTitle: "Inbox",
            taskLists: makeLists(["Inbox"]),
            selectedListID: "list-Inbox",
            sortOrder: .myOrder,
            isLoading: false,
            isComposingNewList: true
        )
        let field = try XCTUnwrap(findTextField(in: header, accessibilityLabel: "New list name"))

        field.stringValue = "   "
        _ = field.sendAction(field.action, to: field.target)
        XCTAssertEqual(cancelCount, 1)

        let handled = field.control(
            field,
            textView: NSTextView(),
            doCommandBy: #selector(NSResponder.cancelOperation(_:))
        )
        XCTAssertTrue(handled)
        XCTAssertEqual(cancelCount, 2)
        XCTAssertTrue(committed.isEmpty)
    }

    @MainActor
    private func findPopUpButton(in view: NSView) -> NSPopUpButton? {
        if let popup = view as? NSPopUpButton {
            return popup
        }
        for subview in view.subviews {
            if let found = findPopUpButton(in: subview) {
                return found
            }
        }
        return nil
    }

    @MainActor
    private func findTextField(in view: NSView, accessibilityLabel: String) -> TaskMenuTextField? {
        textFields(in: view).first { $0.accessibilityLabel() == accessibilityLabel }
    }

    /// One label per row: the task title, or `<add subtask>` for the inline field.
    @MainActor
    private func rowTitles(in outline: NSOutlineView) -> [String] {
        (0..<outline.numberOfRows).map { row in
            guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) else { return "" }
            if textFields(in: cell).contains(where: { $0.accessibilityLabel() == "Add subtask" }) {
                return "<add subtask>"
            }
            return labels(in: cell).first { !$0.stringValue.isEmpty }?.stringValue ?? ""
        }
    }

    @MainActor
    private func labels(in view: NSView) -> [NSTextField] {
        var found: [NSTextField] = []
        if let label = view as? NSTextField, !(label is TaskMenuTextField) {
            found.append(label)
        }
        for subview in view.subviews {
            found.append(contentsOf: labels(in: subview))
        }
        return found
    }

    @MainActor
    private func addSubtaskField(inRow row: Int, of outline: NSOutlineView) throws -> TaskMenuTextField {
        let cell = try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: true))
        return try XCTUnwrap(
            textFields(in: cell).first { $0.accessibilityLabel() == "Add subtask" },
            "row \(row) should host the inline add-subtask field"
        )
    }

    @MainActor
    private func textFields(in view: NSView) -> [TaskMenuTextField] {
        var found: [TaskMenuTextField] = []
        if let field = view as? TaskMenuTextField {
            found.append(field)
        }
        for subview in view.subviews {
            found.append(contentsOf: textFields(in: subview))
        }
        return found
    }

    @MainActor
    private func clickSubtaskChevron(inRowZeroOf outline: NSOutlineView) throws {
        let cell = try XCTUnwrap(outline.view(atColumn: 0, row: 0, makeIfNecessary: true))
        let chevron = try XCTUnwrap(
            buttons(in: cell).first { ($0.toolTip ?? "").localizedCaseInsensitiveContains("subtasks of") },
            "row 0 should offer a subtask disclosure chevron"
        )
        chevron.performClick(nil)
    }

    @MainActor
    private func buttons(in view: NSView) -> [NSButton] {
        var found: [NSButton] = []
        if let button = view as? NSButton {
            found.append(button)
        }
        for subview in view.subviews {
            found.append(contentsOf: buttons(in: subview))
        }
        return found
    }
}

private extension NSView {
    func firstDescendant<View: NSView>(of type: View.Type) -> View? {
        subviews.lazy.compactMap { ($0 as? View) ?? $0.firstDescendant(of: type) }.first
    }
}
