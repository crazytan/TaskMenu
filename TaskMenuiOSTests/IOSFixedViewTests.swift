import SwiftUI
import XCTest
@testable import TaskMenu

/// Today, Scheduled, All and Completed on the task side, and the search in
/// every list.
@MainActor
final class IOSFixedViewTests: XCTestCase {
    private var state: AppState!
    private var pane: TaskListPane { state.primaryPane }

    private func start(_ arguments: String..., showing view: FixedView? = nil) async {
        state = AppStateFactory.testing(LaunchOptions(arguments: ["TaskMenu", "--testing-window"] + arguments))
        await state.refreshEverything()
        if let view { await state.show(.view(view.id), in: pane) }
    }

    private var rows: TaskRows { TaskRows(state: state, pane: pane) }

    private func sections(_ view: FixedView) -> [TaskSection] {
        TaskSection.make(rows.active, in: view, listID: { self.state.listID(ofTaskID: $0, in: self.pane) })
    }

    private func rowIDs(_ sections: [TaskSection]) -> [[String]] { sections.map { $0.rows.map(\.id) } }

    // MARK: - What is on screen

    func testAListAndAViewReplaceEachOther() async {
        await start(showing: .today)
        XCTAssertEqual(state.selection(in: pane), .view(FixedView.today.id))
        pane.searchText = "typed"
        await state.show(.list("seeded-due-dates"), in: pane)
        XCTAssertEqual(state.selection(in: pane), .list("seeded-due-dates"))
        XCTAssertEqual(pane.searchText, "")
        state.showSaved(.view(FixedView.all.id), in: pane)
        XCTAssertEqual(state.selection(in: pane), .view(FixedView.all.id))
        XCTAssertFalse(rows.isEmpty, "at once, from the tasks as last loaded")
    }

    /// The next launch opens the view again: both keep it the same way.
    func testAViewIsStoredUnderItsID() async {
        await start(showing: .scheduled)
        XCTAssertEqual(state.selection(in: pane)?.stored, "view:" + FixedView.scheduled.id.uuidString)
    }

    func testTheViewSwitchTakesAName() {
        func view(_ name: String) -> FixedView? {
            LaunchOptions(arguments: ["TaskMenu", "--testing-window", "--view", name]).view
        }
        XCTAssertEqual(view("today"), .today)
        XCTAssertEqual(view("completed"), .completed)
        XCTAssertNil(view("other"))
    }

    // MARK: - Rows

    func testRowsNameTheirListAndSubtasksDoNot() async throws {
        await start("--accounts", "2", showing: .all)
        let entries = rows.active
        XCTAssertEqual(entries.first { $0.task.id == "due-today" }?.listTag, "Due Dates")
        let subtask = try XCTUnwrap(entries.first { $0.indentLevel == 1 })
        XCTAssertNil(subtask.listTag, "it is in its parent's list")
        XCTAssertTrue(rows.completed.isEmpty)
        XCTAssertEqual(state.openTaskCount(of: FixedView.all.view), entries.filter { !$0.task.isCompleted }.count)
    }

    func testTodayIsCutIntoOverdueAndToday() async {
        await start(showing: .today)
        let entries = rows.active
        let sections = sections(.today)
        XCTAssertEqual(sections.map(\.heading), [.overdue, .today])
        XCTAssertEqual(sections.last?.start, sections.first?.rows.count)
        XCTAssertEqual(rowIDs(sections).flatMap { $0 }, entries.map(\.task.id))
        XCTAssertTrue(entries.allSatisfy { $0.indentLevel == 0 }, "a subtask is a row like any other")
        XCTAssertEqual(state.openTaskCount(of: FixedView.today.view), entries.count)
    }

    func testAllHasAHeadingForEachListWithTasks() async {
        await start("--accounts", "2", showing: .all)
        XCTAssertEqual(sections(.all).map(\.heading), [
            .list("seeded-list"), .list("seeded-due-dates"), .list("seeded-long-subtasks"),
            .list("work-projects"), .list("work-team"),
        ])
    }

    func testCompletedHasOnlyCompletedTasksAndNoHeadings() async {
        await start(showing: .completed)
        XCTAssertFalse(rows.active.isEmpty)
        XCTAssertTrue(rows.active.allSatisfy(\.task.isCompleted))
        XCTAssertTrue(rows.active.allSatisfy { $0.listTag != nil && $0.indentLevel == 0 })
        XCTAssertTrue(rows.completed.isEmpty, "they are not a section of their own here")
        XCTAssertEqual(sections(.completed).map(\.heading), [nil])
    }

    func testAnEmptyViewSaysWhy() async {
        await start(showing: .today)
        pane.searchText = "no task has this"
        XCTAssertEqual(EmptyTaskList.reason(in: state, pane: pane), .noSearchResults)
        pane.searchText = ""
        XCTAssertEqual(EmptyTaskList.reason(in: state, pane: pane), .noTasks)
        // One list Google never answered for: no tasks is not certain.
        state.taskLists.append(TaskList(id: "never-loaded", title: "New", selfLink: nil, updated: nil))
        XCTAssertEqual(EmptyTaskList.reason(in: state, pane: pane), .notLoaded)
    }

    // MARK: - Ticking

    func testTickingInTodayGoesToTheTasksOwnList() async throws {
        await start("--accounts", "2", showing: .today)
        let task = try XCTUnwrap(rows.active.first { $0.task.id == "work-projects-0" }?.task)
        let before = try XCTUnwrap(state.openTaskCount(ofListID: "work-projects"))
        let pause = TickPause()
        pause.toggle(task, in: state, pane: pane)
        let held = try XCTUnwrap(pause.rows(for: TickPause.Shown(state: state, pane: pane)))
        XCTAssertEqual(held.active.first { $0.task.id == task.id }?.task.isCompleted, true, "it stays for a moment")
        for _ in 0..<1000 where state.openTaskCount(ofListID: "work-projects") == before {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(state.openTaskCount(ofListID: "work-projects"), before - 1)
        XCTAssertFalse(rows.active.contains { $0.task.id == task.id })
    }

    /// A view can hide the subtasks a tap on their parent ticks with it.
    func testASecondTapInTodayAlsoReopensHiddenSubtasks() async throws {
        await start(showing: .today)
        let parent = try XCTUnwrap(state.tasks(in: "seeded-long-subtasks").first { $0.id == "long-parent" })
        var dated = parent
        dated.due = DateFormatting.formatGoogleTaskDueDate(Date())
        state.saveEdit(before: parent, after: dated, listID: "seeded-long-subtasks")
        let task = try XCTUnwrap(rows.active.first { $0.task.id == "long-parent" }?.task)
        func openCount() -> Int? { state.openTaskCount(ofListID: "seeded-long-subtasks") }
        func wait(for count: Int) async throws {
            for _ in 0..<1000 where openCount() != count { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(openCount(), count)
        }
        let before = try XCTUnwrap(openCount())
        let pause = TickPause(duration: .seconds(5))
        pause.toggle(task, in: state, pane: pane)
        try await wait(for: 0)
        pause.toggle(task, in: state, pane: pane)
        try await wait(for: before)
    }

    // MARK: - Details

    /// Done, it leaves Today, but its details stay.
    func testATaskOpensFromAViewAndIsSavedInItsOwnList() async throws {
        await start("--accounts", "2", showing: .today)
        let opened = try XCTUnwrap(state.openTask("work-projects-0", in: pane))
        XCTAssertEqual(opened.listID, "work-projects")
        let openTask = OpenTask()
        openTask.draft(opened.task.id, task: opened.task, listID: opened.listID).editor.title = "Typed"
        openTask.close(allBut: [], in: state)
        XCTAssertEqual(state.tasks(in: "work-projects").first { $0.id == opened.task.id }?.title, "Typed")

        await state.toggleTask(opened.task, in: pane)
        XCTAssertFalse(rows.active.contains { $0.task.id == opened.task.id })
        XCTAssertEqual(state.openTask(opened.task.id, in: pane)?.task.isCompleted, true)
    }

    // MARK: - Adding

    /// Without a date it would vanish from the view it was typed in.
    func testATaskAddedInTodayIsForToday() async throws {
        await start(showing: .today)
        let edit = try XCTUnwrap(state.newInlineEdit(in: pane))
        XCTAssertEqual(edit.editor.dueDate, Calendar.current.startOfDay(for: Date()))
        edit.editor.title = "Typed in Today"
        XCTAssertTrue(edit.save(in: state, isLast: state.addsAtEnd(in: pane)))
        XCTAssertEqual(edit.editor.dueDate, Calendar.current.startOfDay(for: Date()), "and so is the next one")
        XCTAssertTrue(rows.active.contains { $0.task.title == "Typed in Today" })
        XCTAssertTrue(state.tasks(in: "seeded-list").contains { $0.title == "Typed in Today" })
    }

    func testATaskAddedInAllGoesLastInItsList() async throws {
        await start(showing: .all)
        let edit = try XCTUnwrap(state.newInlineEdit(in: pane))
        XCTAssertNil(edit.editor.dueDate)
        edit.setList("seeded-due-dates")
        edit.editor.title = "Typed in All"
        edit.save(in: state, isLast: state.addsAtEnd(in: pane))
        let section = try XCTUnwrap(sections(.all).first { $0.heading == .list("seeded-due-dates") })
        guard case .task(let last, _)? = section.rows.last else { return XCTFail("no rows") }
        XCTAssertEqual(last.task.title, "Typed in All")
    }

    func testCompletedTakesNoNewTask() async {
        await start(showing: .completed)
        XCTAssertNil(state.newInlineEdit(in: pane))
    }

    func testTheNewRowIsUnderItsListsHeading() async throws {
        await start(showing: .all)
        func place(_ listID: String) throws -> TaskSection {
            let made = TaskSection.make(
                rows.active, in: .all, listID: { self.state.listID(ofTaskID: $0, in: self.pane) },
                newRow: .init(listID: listID)
            )
            return try XCTUnwrap(made.first { $0.rows.contains { $0.id == TaskListRow.newTaskID } })
        }
        XCTAssertEqual(try place("seeded-due-dates").heading, .list("seeded-due-dates"))
        XCTAssertEqual(try place("seeded-empty").rows.count, 1, "a heading of its own")
        let empty = TaskSection.make([], in: .today, listID: { _ in nil }, newRow: .init(listID: "l"))
        XCTAssertEqual(rowIDs(empty), [[TaskListRow.newTaskID]])
    }

    // MARK: - The list for new tasks

    func testNewTasksGoToThePickedListElseTheDefaultOne() async throws {
        await start("--accounts", "2", showing: .all)
        XCTAssertEqual(state.addTargetList(in: pane)?.id, "seeded-list")
        state.setNewTaskList("work-team")
        XCTAssertEqual(state.addTargetList(in: pane)?.id, "work-team")
        await state.show(.view(FixedView.completed.id), in: pane)
        XCTAssertNil(state.addTargetList(in: pane), "Completed takes none")
        // Gone with its account: back to the default list.
        await state.removeAccount(try XCTUnwrap(state.accounts.last?.id))
        XCTAssertEqual(state.newTaskList?.id, "seeded-list")
    }

    func testTheListForNewTasksIsRememberedUntilSigningOut() async {
        await start()
        state.setNewTaskList("seeded-due-dates")
        let defaults = UserDefaults(suiteName: "TaskMenu.TestingWindow")
        XCTAssertEqual(defaults?.string(forKey: Constants.UserDefaults.newTaskListIDKey), "seeded-due-dates")
        state.signOut()
        XCTAssertNil(state.newTaskListID)
        XCTAssertNil(defaults?.string(forKey: Constants.UserDefaults.newTaskListIDKey))
    }

    // MARK: - Dragging in All

    func testATaskMovesAmongItsOwnListsTasks() async throws {
        await start(showing: .all)
        XCTAssertFalse(state.canReorderTasks(in: pane), "the Mac app doesn't offer it")
        XCTAssertTrue(state.canReorderWithinLists(in: pane))
        let task = try XCTUnwrap(rows.active.first { $0.task.id == "delete-target" }?.task)
        await state.moveTask(task, toParent: nil, after: "active-standalone", in: pane)
        func place(_ id: String) -> Int? { rows.active.firstIndex { $0.task.id == id } }
        XCTAssertEqual(place("delete-target"), try XCTUnwrap(place("active-standalone")) + 1)

        // Not after a task of another list.
        let shown = rows.active.map(\.task.id)
        await state.moveTask(task, toParent: nil, after: "due-today", in: pane)
        XCTAssertEqual(rows.active.map(\.task.id), shown)

        await state.show(.view(FixedView.today.id), in: pane)
        XCTAssertFalse(state.canReorderWithinLists(in: pane), "by date")
    }

    func testADropStaysInTheTasksList() {
        func entry(_ id: String, under parent: String? = nil) -> TaskListTaskEntry {
            TaskListTaskEntry(
                task: TaskItem(id: id, title: id, status: .needsAction, selfLink: nil, parent: parent, updated: nil),
                indentLevel: parent == nil ? 0 : 1, section: .active
            )
        }
        // The first list: A, A1, B. The second: C, D, D1.
        let rows = [entry("A"), entry("A1", under: "A"), entry("B"), entry("C"), entry("D"), entry("D1", under: "D")]
        let listIDs = ["A": "x", "A1": "x", "B": "x", "C": "y", "D": "y", "D1": "y"]
        func drop(_ source: Int, _ offset: Int) -> TaskMoveDestination? {
            taskDropDestination(in: rows, from: source, to: offset, reversed: false, listIDs: listIDs)
        }
        XCTAssertEqual(drop(0, 3), TaskMoveDestination(parentID: nil, previousTaskID: "B"))
        XCTAssertEqual(drop(4, 3), TaskMoveDestination(parentID: nil, previousTaskID: nil), "first in its list")
        XCTAssertNil(drop(4, 2), "among the other list's tasks")
        XCTAssertNil(drop(0, 4))
        XCTAssertNil(drop(5, 2), "under a task of the other list")
    }

    // MARK: - Midnight

    func testARowNamesTheNewDay() async throws {
        await start()
        await state.show(.list("seeded-due-dates"), in: pane)
        let task = try XCTUnwrap(state.tasks(in: "seeded-due-dates").first { $0.id == "due-today" })
        func host(_ day: ShownDay) -> UIHostingController<DayHost<TaskRowDetails>> {
            UIHostingController(rootView: DayHost(
                day: day, content: TaskRowDetails(task: task, showsNotes: false, isPending: false)
            ))
        }
        // "Today" and "Yesterday" differ in width.
        func width(_ host: UIHostingController<DayHost<TaskRowDetails>>) -> CGFloat {
            host.sizeThatFits(in: CGSize(width: 1000, height: 1000)).width
        }
        let day = ShownDay()
        let row = host(day)
        let before = width(row)
        day.today = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: day.today))
        let expected = width(host(day))
        XCTAssertNotEqual(before, expected)
        for _ in 0..<400 where width(row) != expected { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(width(row), expected)
    }

    // MARK: - Search

    func testTheSearchLooksInEveryList() async throws {
        await start("--accounts", "2", showing: .all)
        XCTAssertTrue(state.findTasks("  ").isEmpty)
        let title = try XCTUnwrap(state.tasks(in: "seeded-due-dates").first).title
        let found = state.findTasks(" " + title.uppercased() + " ")
        XCTAssertEqual(found.first?.list.id, "seeded-due-dates")
        XCTAssertEqual(found.first?.listTag, "Due Dates")
        let all = state.findTasks("a")
        XCTAssertGreaterThan(Set(all.map(\.list.accountID)).count, 1)
        let firstDone = all.firstIndex(where: \.task.isCompleted) ?? all.endIndex
        XCTAssertTrue(all[firstDone...].allSatisfy(\.task.isCompleted), "open ones first")
        XCTAssertEqual(Set(all.map(\.id)).count, all.count)
    }

    func testAResultIsTickedInItsListWhereverYouAre() async throws {
        await start()
        await state.show(.list("seeded-list"), in: pane)
        await state.refreshPickerCounts()
        let found = try XCTUnwrap(state.findTasks("Standalone due today").first)
        await state.toggleTask(found.task, listID: found.list.id)
        XCTAssertEqual(state.findTasks("Standalone due today").first?.task.isCompleted, true)
        XCTAssertEqual(state.selection(in: pane), .list("seeded-list"))
    }
}

@MainActor
@Observable
private final class ShownDay {
    var today = Calendar.current.startOfDay(for: Date())
}

/// Passes the day down as `RootView` does; `content` itself stays the same.
private struct DayHost<Content: View>: View {
    let day: ShownDay
    let content: Content

    var body: some View { content.environment(\.today, day.today) }
}
