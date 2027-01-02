import XCTest
@testable import TaskMenu

/// What is typed in the open task: kept while it is open, saved once when it
/// closes, and not mistaken for a change made elsewhere.
@MainActor
final class IOSTaskDetailsTests: XCTestCase {
    private var state: AppState!
    private var api: ServerTasksAPI!
    private let listID = "seeded-list"

    override func setUp() async throws {
        api = ServerTasksAPI(
            taskLists: TestingWindowTasksAPI.seededLists,
            // Stamped as Google does: conflicts are found by that stamp.
            tasksByListID: TestingWindowTasksAPI.seededTasksByListID().mapValues { tasks in
                tasks.map { $0.with(updated: .some(ServerTasksAPI.baseUpdated)) }
            }
        )
        let suiteName = "IOSTaskDetailsTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        state = AppState(
            authService: GoogleAuthService(keychain: TestingWindowKeychainService(), legacyKeychain: nil),
            api: api,
            userDefaults: defaults,
            dueDateNotificationService: NoOpDueDateNotificationService(),
            widgetSnapshotPublisher: NoOpTaskWidgetSnapshotPublisher(),
            pendingEditStore: InMemoryPendingEditStore()
        )
        state.isSignedIn = true
        await state.loadTaskLists()
        await state.show(.list(listID), in: state.primaryPane)
    }

    private func task(_ id: String) throws -> TaskItem {
        try XCTUnwrap(state.tasks(in: listID).first { $0.id == id })
    }

    // MARK: - The draft

    func testTheDraftStaysWhileTheTaskIsOpen() throws {
        let openTask = OpenTask()
        let task = try task("active-standalone")
        let draft = openTask.draft(task.id, task: task, listID: listID)
        draft.editor.title = "Typed"
        draft.newSubtask = "Half a subt"

        openTask.close(allBut: [task.id], in: state)

        XCTAssertTrue(openTask.draft(task.id, task: task, listID: listID) === draft)
        XCTAssertEqual(draft.newSubtask, "Half a subt")
        XCTAssertEqual(try self.task(task.id).title, task.title, "not saved yet")
    }

    func testClosingTheTaskSavesItOnce() async throws {
        let openTask = OpenTask()
        let task = try task("active-standalone")
        let draft = openTask.draft(task.id, task: task, listID: listID)
        draft.editor.title = "Typed"
        draft.newSubtask = "New subtask"

        openTask.close(allBut: [], in: state)
        openTask.save(in: state)

        XCTAssertEqual(try self.task(task.id).title, "Typed")
        XCTAssertEqual(state.tasks(in: listID).filter { $0.title == "New subtask" }.count, 1)
        XCTAssertTrue(draft.isClosed)
        XCTAssertFalse(openTask.draft(task.id, task: task, listID: listID) === draft)

        await state.waitForPendingEditSync()
        let onGoogle = await api.serverTasks(in: listID)
        XCTAssertEqual(onGoogle.first { $0.id == task.id }?.title, "Typed")
        XCTAssertEqual(onGoogle.first { $0.title == "New subtask" }?.parent, task.id)
    }

    /// Control Center and the app switcher make the app inactive and no more.
    func testAHalfTypedSubtaskIsNotAddedWhileTheAppIsInactive() throws {
        let openTask = OpenTask()
        let task = try task("active-standalone")
        let draft = openTask.draft(task.id, task: task, listID: listID)
        draft.editor.title = "Typed"
        draft.newSubtask = "Half a subt"

        openTask.save(in: state, addsSubtask: false)

        XCTAssertEqual(try self.task(task.id).title, "Typed")
        XCTAssertEqual(draft.newSubtask, "Half a subt")
        XCTAssertTrue(state.subtasks(of: task.id, inList: listID).isEmpty)

        draft.newSubtask = "Half a subtask no more"
        openTask.save(in: state)
        openTask.save(in: state)
        XCTAssertEqual(state.subtasks(of: task.id, inList: listID).map(\.title), ["Half a subtask no more"])
    }

    func testOpeningAnotherTaskSavesTheFirst() throws {
        let openTask = OpenTask()
        let first = try task("active-standalone"), second = try task("active-parent")
        openTask.draft(first.id, task: first, listID: listID).editor.title = "Typed"
        let draft = openTask.draft(second.id, task: second, listID: listID)

        openTask.close(allBut: [second.id], in: state)

        XCTAssertEqual(try task(first.id).title, "Typed")
        XCTAssertTrue(openTask.draft(second.id, task: second, listID: listID) === draft)
    }

    func testNotesOpenFormattedAndAnEmptyFieldReadyToType() throws {
        XCTAssertFalse(TaskDraft(task: try task("markdown-task"), listID: listID).editsNotes)
        XCTAssertTrue(TaskDraft(task: try task("active-standalone"), listID: listID).editsNotes)
    }

    // MARK: - The circle

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("still waiting: \(what)")
    }

    /// On iPad the details close when `AppState.openTask` no longer finds the
    /// task, and a view drops a task that is done.
    func testATickedTaskStaysOpenInAViewThatNoLongerShowsIt() async throws {
        let id = "due-parent", list = "seeded-due-dates"
        let pane = state.primaryPane
        await state.show(.view(FixedView.all.id), in: pane)
        await state.refreshTasks(in: pane)
        let task = try XCTUnwrap(state.openTask(id, in: pane)?.task)
        let before = state.subtasks(of: id, inList: list)
        XCTAssertEqual(Set(before.map(\.isCompleted)), [true, false], "one of each")
        let draft = TaskDraft(task: task, listID: list)

        draft.toggleDone(task, listID: list, in: state, pane: pane)
        try await wait("out of the view") { !pane.tasks.contains { $0.id == id } }
        XCTAssertEqual(state.openTask(id, in: pane)?.task.isCompleted, true)
        XCTAssertEqual(state.openTask(id, in: pane)?.listID, list)
        try await wait("the subtasks") { state.subtasks(of: id, inList: list).allSatisfy(\.isCompleted) }

        try await Task.sleep(for: .milliseconds(200))
        await state.refreshTasks(in: pane)
        let ticked = try XCTUnwrap(state.openTask(id, in: pane)?.task, "also after a refresh")
        XCTAssertTrue(ticked.isCompleted)

        draft.toggleDone(ticked, listID: list, in: state, pane: pane)
        try await wait("back in the view") { pane.tasks.contains { $0.id == id } }
        try await wait("the subtasks as before") {
            state.subtasks(of: id, inList: list).map(\.isCompleted) == before.map(\.isCompleted)
        }
    }

    func testTheCircleAndItsUndoAreQueuedOffline() async throws {
        let id = "active-parent"
        let pane = state.primaryPane
        let before = state.subtasks(of: id, inList: listID)
        await api.setOffline(true)
        await state.refreshEverything()
        let draft = TaskDraft(task: try task(id), listID: listID)

        draft.toggleDone(try task(id), listID: listID, in: state, pane: pane)
        try await wait("the ticks") {
            state.openTask(id, in: pane)?.task.isCompleted == true
                && state.subtasks(of: id, inList: listID).allSatisfy(\.isCompleted)
        }
        XCTAssertTrue(state.isPending(taskID: id), "sent later")

        draft.toggleDone(try task(id), listID: listID, in: state, pane: pane)
        try await wait("open again") {
            state.openTask(id, in: pane)?.task.isCompleted == false
                && state.subtasks(of: id, inList: listID).map(\.isCompleted) == before.map(\.isCompleted)
        }

        await api.setOffline(false)
        await state.refreshEverything()
        await state.waitForPendingEditSync()
        let onGoogle = await api.serverTasks(in: listID)
        XCTAssertEqual(onGoogle.first { $0.id == id }?.isCompleted, false)
        for subtask in before {
            XCTAssertEqual(onGoogle.first { $0.id == subtask.id }?.isCompleted, subtask.isCompleted, subtask.id)
        }
        XCTAssertEqual(state.unsyncedChangeCount, 0)
    }

    // MARK: - Subtasks and new tasks

    func testABlankSubtaskIsNotAdded() async throws {
        let editor = TaskEditor(task: try task("active-standalone"), listID: listID)
        editor.addSubtask("  ", in: state)
        editor.addSubtask(" Pack ", in: state)
        editor.addSubtask("Lock up", in: state)
        XCTAssertEqual(state.subtasks(of: "active-standalone").map(\.title), ["Pack", "Lock up"])
        await state.waitForPendingEditSync()
        XCTAssertEqual(state.subtasks(of: "active-standalone").map(\.title), ["Pack", "Lock up"])
    }

    /// The info button of a new row opens the task it just added, which stays
    /// the open one when Google gives it its real ID.
    func testANewRowOpensAsTheTaskItAdded() async throws {
        let edit = try XCTUnwrap(state.newInlineEdit(in: state.primaryPane))
        XCTAssertFalse(edit.hasTitle)
        edit.editor.title = "Typed"
        XCTAssertTrue(edit.hasTitle)
        var added: TaskItem?
        edit.save(in: state, isLast: true) { added = $0 }
        let id = try XCTUnwrap(added?.id)
        XCTAssertEqual(state.openTask(id, in: state.primaryPane)?.task.title, "Typed")

        await state.waitForPendingEditSync()
        let opened = try XCTUnwrap(state.openTask(id, in: state.primaryPane))
        XCTAssertNotEqual(opened.task.id, id)
        XCTAssertEqual(state.firstID(ofTask: opened.task.id), id)
        XCTAssertEqual(opened.listID, listID)
    }

    // MARK: - Ticking, then typing

    /// The box is saved at once. What is typed after it starts from there, so
    /// Google's copy is no surprise.
    func testTypingAfterATickIsNoConflict() async throws {
        let opened = try task("markdown-task")
        let notes = try XCTUnwrap(opened.notes)
        let draft = TaskDraft(task: opened, listID: listID)
        draft.editor.toggleCheckbox(at: (notes as NSString).range(of: "[ ] Check").location, in: state)
        await state.waitForPendingEditSync()
        await state.refreshTasks()
        draft.editor.follow(try task("markdown-task"))

        draft.editor.notes += "\nTyped"
        draft.save(in: state)
        await state.waitForPendingEditSync()

        let expected = notes.replacingOccurrences(of: "[ ] Check", with: "[x] Check") + "\nTyped"
        let onGoogle = await api.serverTasks(in: listID)
        XCTAssertEqual(onGoogle.first { $0.id == "markdown-task" }?.notes, expected)
        XCTAssertTrue(state.pendingEditConflicts.isEmpty)
    }

    /// The same while Google hasn't answered the tick yet.
    func testTypingWhileATickIsBeingSentIsNoConflict() async throws {
        let opened = try task("markdown-task")
        let notes = try XCTUnwrap(opened.notes)
        let draft = TaskDraft(task: opened, listID: listID)
        await api.pause(beforeWrite: 1)
        draft.editor.toggleCheckbox(at: (notes as NSString).range(of: "[ ] Check").location, in: state)
        for _ in 0..<500 {
            if await api.isPaused { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        draft.editor.notes += "\nTyped"
        draft.save(in: state)
        await api.resume()
        await state.waitForPendingEditSync()

        let onGoogle = await api.serverTasks(in: listID)
        XCTAssertEqual(onGoogle.first { $0.id == "markdown-task" }?.notes?.hasSuffix("\nTyped"), true)
        XCTAssertTrue(state.pendingEditConflicts.isEmpty)
    }

    /// The untick starts from the tick, not from what Google still has, else
    /// there would be nothing to undo and the box would end up ticked.
    func testUntickingWhileTheTickIsBeingSentUndoesIt() async throws {
        let opened = try task("markdown-task")
        let notes = try XCTUnwrap(opened.notes)
        let box = (notes as NSString).range(of: "[ ] Check").location
        let draft = TaskDraft(task: opened, listID: listID)
        await api.pause(beforeWrite: 1)
        draft.editor.toggleCheckbox(at: box, in: state)
        for _ in 0..<500 {
            if await api.isPaused { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let isPaused = await api.isPaused
        XCTAssertTrue(isPaused)
        draft.editor.toggleCheckbox(at: box, in: state)
        await api.resume()
        await state.waitForPendingEditSync()

        let onGoogle = await api.serverTasks(in: listID)
        XCTAssertEqual(onGoogle.first { $0.id == "markdown-task" }?.notes, notes)
        XCTAssertEqual(try task("markdown-task").notes, notes)
        XCTAssertTrue(state.pendingEditConflicts.isEmpty)
    }

    /// A real change on another device still asks.
    func testNotesChangedElsewhereAreAConflict() async throws {
        let draft = TaskDraft(task: try task("markdown-task"), listID: listID)
        await api.changeElsewhere("markdown-task", in: listID) { $0.notes = "Theirs" }
        draft.editor.notes = "Mine"
        draft.save(in: state)
        await state.waitForPendingEditSync()
        XCTAssertEqual(state.pendingEditConflicts.count, 1)
    }

    // MARK: - Lists and launch

    func testTheListRowNamesTheAccountOnlyWithSeveral() async throws {
        let list = try XCTUnwrap(state.taskLists.first { $0.id == listID })
        XCTAssertEqual(state.titleWithAccount(of: list), list.title)

        let two = AppStateFactory.testing(LaunchOptions(isTesting: true, hasTwoAccounts: true))
        await two.refreshEverything()
        let work = try XCTUnwrap(two.taskLists.first { $0.id == "work-team" })
        XCTAssertEqual(two.titleWithAccount(of: work), "\(work.title) · work@example.com")
    }

    func testTheTaskSwitch() {
        let options = LaunchOptions(arguments: [
            "TaskMenu", "--testing-window", "--list", "seeded-list", "--task", "markdown-task",
        ])
        XCTAssertEqual(options.taskID, "markdown-task")
    }
}
