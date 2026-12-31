import AppKit
import XCTest
@testable import TaskMenu

/// Several tasks selected in the list: the bar, the keys, the right-click
/// menu, and what keeps or clears the selection.
@MainActor
final class TaskSelectionTests: XCTestCase {
    private var harness: TaskSelectionHarness!

    override func setUp() async throws {
        harness = try await TaskSelectionHarness()
    }

    override func tearDown() async throws {
        harness?.tearDown()
        harness = nil
    }

    // MARK: - Rules

    func testOnlyAPlainClickWithAtMostOneTaskSelectedOpens() {
        XCTAssertTrue(TaskSelectionRules.opensOnClick(modifiers: [], selectedCount: 0))
        XCTAssertTrue(TaskSelectionRules.opensOnClick(modifiers: [.capsLock], selectedCount: 1))
        XCTAssertFalse(TaskSelectionRules.opensOnClick(modifiers: [], selectedCount: 2))
        XCTAssertFalse(TaskSelectionRules.opensOnClick(modifiers: [.command], selectedCount: 0))
        XCTAssertFalse(TaskSelectionRules.opensOnClick(modifiers: [.shift], selectedCount: 1))
    }

    func testTheTasksAreReopenedOnlyWhenAllAreDone() {
        let open = OfflineEditTestCase.task("a", "A")
        var done = OfflineEditTestCase.task("b", "B")
        done.isCompleted = true
        XCTAssertTrue(TaskSelectionRules.completionTarget(for: [open, done]))
        XCTAssertFalse(TaskSelectionRules.completionTarget(for: [done, done]))
    }

    func testTheDeleteQuestionCountsTasksAndSubtasks() {
        let tasks = [OfflineEditTestCase.task("a", "A"), OfflineEditTestCase.task("b", "B")]
        let none = TaskSelectionRules.deleteAlert(for: tasks, subtaskCount: 0)
        XCTAssertEqual(none.title, "Delete 2 tasks?")
        XCTAssertEqual(none.message, "This can't be undone.")
        XCTAssertEqual(
            TaskSelectionRules.deleteAlert(for: tasks, subtaskCount: 1).message,
            "Their subtask will be deleted too. This can't be undone."
        )
        XCTAssertEqual(
            TaskSelectionRules.deleteAlert(for: tasks, subtaskCount: 3).message,
            "Their 3 subtasks will be deleted too. This can't be undone."
        )
    }

    // MARK: - The bar

    func testTheBarShowsFromTwoTasksInPlaceOfTheAddField() throws {
        let addField = try XCTUnwrap(
            TaskSelectionHarness.descendants(of: TaskQuickAddView.self, in: harness.list.view).first
        )
        let listHeight = harness.content.frame.height
        harness.select(["today-invoice"])
        XCTAssertFalse(harness.isBarShown)
        XCTAssertFalse(addField.isHidden)

        harness.select(["today-invoice", "today-walk"])
        harness.window.layoutIfNeeded()
        XCTAssertTrue(harness.isBarShown)
        XCTAssertTrue(addField.isHidden)
        XCTAssertEqual(harness.content.frame.height, listHeight, "the list keeps its height")

        try harness.pressBarButton("Clear Selection")
        XCTAssertEqual(harness.selectedIDs, [])
        XCTAssertFalse(harness.isBarShown)
        XCTAssertFalse(addField.isHidden)
    }

    func testTheBarCompletesThemAll() async throws {
        harness.select(["today-invoice", "today-walk"])
        try harness.pressBarButton("Mark Done")
        await harness.wait("both to be done") {
            self.harness.isCompleted("today-invoice") == true && self.harness.isCompleted("today-walk") == true
        }
        await harness.wait("the bar to go") { !self.harness.isBarShown }
        XCTAssertEqual(harness.isCompleted("today-standup"), false)
    }

    func testCommandNGoesBackToTheAddField() async {
        harness.select(["today-invoice", "today-walk"])
        harness.list.focusQuickAdd(nil)
        XCTAssertEqual(harness.selectedIDs, [])
        XCTAssertFalse(harness.isBarShown)
        // The field takes the keyboard on the next turn of the run loop.
        await harness.wait("the add field to have the keyboard") {
            (self.harness.window.firstResponder as? NSTextView)?.isFieldEditor == true
        }
    }

    // MARK: - Keys

    func testSpaceCompletesThemAndSelectsTheNextTask() async throws {
        harness.select(["today-standup", "today-invoice"])
        try harness.press(.space)
        await harness.wait("both to be done") {
            self.harness.isCompleted("today-standup") == true && self.harness.isCompleted("today-invoice") == true
        }
        await harness.wait("the next task") { self.harness.selectedIDs == ["today-walk"] }
    }

    func testDeleteAsksOnceAndDeletesThemWithTheirSubtasks() async throws {
        harness.select(["today-review", "today-invoice"])
        try harness.press(.delete)
        XCTAssertEqual(harness.state.alerts.current?.title, "Delete 2 tasks?")
        XCTAssertEqual(
            harness.state.alerts.current?.message,
            "Their 2 subtasks will be deleted too. This can't be undone."
        )
        harness.state.alerts.answer(.init(title: "Delete", role: .destructive))
        await harness.wait("them to go") {
            self.harness.isCompleted("today-review") == nil && self.harness.isCompleted("today-invoice") == nil
        }
        XCTAssertNil(harness.isCompleted("today-review-api"))
        await harness.wait("the next task") { self.harness.selectedIDs == ["today-walk"] }
    }

    func testASelectedSubtaskIsNotCountedTwice() throws {
        harness.select(["today-review", "today-review-api"])
        try harness.press(.delete)
        XCTAssertEqual(
            harness.state.alerts.current?.message,
            "Their subtask will be deleted too. This can't be undone."
        )
    }

    func testEscapeClearsSeveral() throws {
        harness.select(["today-invoice", "today-walk"])
        try harness.press(.escape)
        XCTAssertEqual(harness.selectedIDs, [])
    }

    func testReturnOpensNothingWithSeveralSelected() async throws {
        harness.select(["today-invoice", "today-walk"])
        try harness.press(.enter)
        await harness.settle()
        XCTAssertNil(harness.list.detailController)
        XCTAssertEqual(harness.selectedIDs, ["today-invoice", "today-walk"])
    }

    func testMoveShortcutsNeedOneTask() {
        harness.select(["today-invoice", "today-walk"])
        XCTAssertFalse(harness.content.performMoveCommand(.up))
        harness.select(["today-walk"])
        XCTAssertTrue(harness.content.performMoveCommand(.up))
    }

    // MARK: - Clicks

    /// AppKit sends this click's action only once it can't become a
    /// double-click, after `mouseDown` has returned.
    func testAClickOnOneOfSeveralSelectedOnlySelectsIt() async throws {
        // The first click in a window that isn't key only brings it to the front.
        NSApp.activate(ignoringOtherApps: true)
        harness.window.makeKeyAndOrderFront(nil)
        await harness.wait("the window to be key") { self.harness.window.isKeyWindow }
        harness.select(["today-standup", "today-invoice", "today-walk"])
        try click("today-invoice")
        await harness.wait("the clicked task alone") { self.harness.selectedIDs == ["today-invoice"] }
        await harness.settle()
        XCTAssertNil(harness.list.detailController)
        XCTAssertFalse(harness.isBarShown)

        try click("today-invoice")
        await harness.wait("the next click to open it") { self.harness.list.detailController != nil }
    }

    /// A press and a release on the task's row, through AppKit's own tracking.
    private func click(_ id: String) throws {
        let outline = harness.outline
        let row = try XCTUnwrap((0..<outline.numberOfRows).first { harness.content.task(atRow: $0)?.id == id })
        let rect = outline.rect(ofRow: row)
        let point = outline.convert(NSPoint(x: rect.maxX - 8, y: rect.maxY - 3), to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: harness.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        NSApp.postEvent(try event(.leftMouseUp), atStart: true)
        harness.window.sendEvent(try event(.leftMouseDown))
    }

    // MARK: - Right-click

    func testRightClickOnASelectedTaskIsAboutThemAll() throws {
        harness.select(["today-invoice", "today-walk"])
        let menu = try XCTUnwrap(menu(for: "today-walk"))
        XCTAssertEqual(menu.items.map(\.title), ["Mark 2 Done", "Move 2 to", "", "Delete 2…"])
        let lists = try XCTUnwrap(menu.items[1].submenu).items.map(\.title)
        XCTAssertEqual(lists, harness.state.taskLists.filter { $0.id != "demo-today" }.map(\.title))
    }

    func testRightClickOnAnotherTaskIsAboutThatOne() throws {
        harness.select(["today-invoice", "today-walk"])
        let menu = try XCTUnwrap(menu(for: "today-standup"))
        XCTAssertFalse(menu.items.contains { $0.title.contains("2") })
    }

    /// Delete in the menu asks as the editor's trash button does.
    func testRightClickDeleteAsksFirstAndKeepsTheSelection() async throws {
        harness.select(["today-invoice"])
        let menu = try XCTUnwrap(menu(for: "today-walk"))
        let title = try XCTUnwrap(harness.state.tasks.first { $0.id == "today-walk" }).title
        let delete = try XCTUnwrap(menu.items.firstIndex { $0.title == "Delete" })

        menu.performActionForItem(at: delete)
        XCTAssertEqual(harness.state.alerts.current, TaskDetailEditing.deleteAlert(title: title, subtaskCount: 0))
        harness.state.alerts.cancel()
        await harness.settle()
        XCTAssertNotNil(harness.isCompleted("today-walk"))

        menu.performActionForItem(at: delete)
        harness.state.alerts.answer(.init(title: "Delete", role: .destructive))
        await harness.wait("the task to go") { self.harness.isCompleted("today-walk") == nil }
        await harness.settle()
        XCTAssertEqual(harness.selectedIDs, ["today-invoice"])
    }

    func testSubtasksAloneCannotMove() throws {
        harness.select(["today-review-api", "today-review-tests"])
        let menu = try XCTUnwrap(menu(for: "today-review-api"))
        XCTAssertFalse(try XCTUnwrap(menu.items.first { $0.title == "Move 2 to" }).isEnabled)
    }

    private func menu(for id: String) -> NSMenu? {
        let row = (0..<harness.outline.numberOfRows).first { harness.content.task(atRow: $0)?.id == id }
        return row.flatMap { harness.content.contextMenu(forRow: $0) }
    }

    // MARK: - What keeps the selection

    func testTheSelectionSurvivesARefresh() async {
        harness.select(["today-invoice", "today-walk"])
        await harness.state.refreshTasks()
        await harness.settle()
        XCTAssertEqual(harness.selectedIDs, ["today-invoice", "today-walk"])
        XCTAssertTrue(harness.isBarShown)
    }

    func testATaskThatGoesLeavesTheSelection() async {
        harness.select(["today-standup", "today-invoice", "today-walk"])
        harness.state.tasks.removeAll { $0.id == "today-invoice" }
        await harness.wait("the others to stay selected") {
            self.harness.selectedIDs == ["today-standup", "today-walk"]
        }
    }

    func testAnotherListClearsTheSelection() async throws {
        harness.select(["today-invoice", "today-walk"])
        let other = try XCTUnwrap(harness.state.taskLists.first { $0.id != "demo-today" })
        await harness.state.selectList(other.id)
        await harness.settle()
        XCTAssertEqual(harness.selectedIDs, [])
        XCTAssertFalse(harness.isBarShown)
    }

    func testAFilterClearsTheSelection() async {
        harness.select(["today-invoice", "today-walk"])
        harness.state.primaryPane.searchText = "a"
        await harness.wait("the selection to go") { self.harness.selectedIDs.isEmpty }
        XCTAssertFalse(harness.isBarShown)
    }
}
