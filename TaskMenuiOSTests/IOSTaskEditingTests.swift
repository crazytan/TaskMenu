import XCTest
@testable import TaskMenu

/// The fields of a task being edited, and what is saved of them.
@MainActor
final class IOSTaskEditingTests: XCTestCase {
    private let listID = "seeded-list"
    private var api: ServerTasksAPI!
    private var state: AppState!
    private var queueFile: InMemoryPendingEditStore!

    override func setUp() async throws {
        api = ServerTasksAPI(
            taskLists: TestingWindowTasksAPI.seededLists,
            tasksByListID: TestingWindowTasksAPI.seededTasksByListID()
        )
        queueFile = InMemoryPendingEditStore()
        let suiteName = "IOSTaskEditingTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        state = AppState(
            authService: GoogleAuthService(keychain: TestingWindowKeychainService(), legacyKeychain: nil),
            api: api,
            userDefaults: defaults,
            dueDateNotificationService: NoOpDueDateNotificationService(),
            widgetSnapshotPublisher: NoOpTaskWidgetSnapshotPublisher(),
            pendingEditStore: queueFile
        )
        state.isSignedIn = true
        await state.loadTaskLists()
        await state.selectList(listID)
    }

    /// Waits until Google is asked for the write the test paused.
    private func waitForPausedWrite() async throws {
        for _ in 0..<500 {
            if await api.isPaused { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("no write came")
    }

    private func refuse(_ prefix: String) async {
        await api.failWrite(startingWith: prefix, with: APIError.serverError(400, "Refused"))
    }

    private func task(_ id: String, in list: String? = nil) throws -> TaskItem {
        try XCTUnwrap(state.currentTask(id, inList: list ?? listID))
    }

    func testSavesTitleNotesAndDueDate() async throws {
        let editor = TaskEditor(task: try task("active-standalone"), listID: listID)
        let today = Calendar.current.startOfDay(for: Date())
        editor.title = "  Renamed "
        editor.notes = "Bring the forms"
        editor.dueDate = today
        editor.save(in: state)
        XCTAssertEqual(try task("active-standalone").title, "Renamed", "shown at once")

        await state.waitForPendingEditSync()
        let task = try task("active-standalone")
        XCTAssertEqual(task.title, "Renamed")
        XCTAssertEqual(task.notes, "Bring the forms")
        XCTAssertEqual(task.dueDate, today)
    }

    func testSetsAndClearsTheDeadline() async throws {
        await state.selectList("seeded-due-dates")
        let day = Calendar.current.startOfDay(for: Date())
        let editor = TaskEditor(task: try task("due-none", in: "seeded-due-dates"), listID: "seeded-due-dates")
        XCTAssertNil(editor.deadline)
        editor.deadline = day
        editor.save(in: state)
        await state.waitForPendingEditSync()
        XCTAssertEqual(try task("due-none", in: "seeded-due-dates").deadlineDate, day)
        XCTAssertNil(try task("due-none", in: "seeded-due-dates").dueDate)

        editor.deadline = nil
        editor.save(in: state)
        await state.waitForPendingEditSync()
        XCTAssertNil(try task("due-none", in: "seeded-due-dates").deadline)
    }

    func testARefreshBringsADeadlineUnlessItIsBeingEdited() async throws {
        await state.selectList("seeded-due-dates")
        var changed = try task("due-none", in: "seeded-due-dates")
        let editor = TaskEditor(task: changed, listID: "seeded-due-dates")
        let today = Calendar.current.startOfDay(for: Date())
        changed.deadlineDate = today
        editor.follow(changed)
        XCTAssertEqual(editor.deadline, today)
        XCTAssertNil(editor.changed(changed))

        editor.deadline = nil
        changed.deadlineDate = Calendar.current.date(byAdding: .day, value: 3, to: today)
        editor.follow(changed)
        XCTAssertNil(editor.deadline, "what the user picked stays")
    }

    /// Google refuses a deadline on a repeating task: it waits for review.
    func testARefusedDeadlineIsReviewed() async throws {
        await api.refuseDeadlines()
        await state.selectList("seeded-due-dates")
        let editor = TaskEditor(task: try task("deadline-refused", in: "seeded-due-dates"), listID: "seeded-due-dates")
        editor.deadline = Calendar.current.startOfDay(for: Date())
        editor.save(in: state)
        await state.waitForPendingEditSync()
        XCTAssertEqual(state.pendingEditConflicts.count, 1)
    }

    func testAnEditKeepsTheDeadline() async throws {
        await state.selectList("seeded-due-dates")
        let deadline = try XCTUnwrap(try task("deadline-only", in: "seeded-due-dates").deadline)
        let editor = TaskEditor(task: try task("deadline-only", in: "seeded-due-dates"), listID: "seeded-due-dates")
        editor.title = "Renamed"
        editor.save(in: state)
        await state.waitForPendingEditSync()
        let task = try task("deadline-only", in: "seeded-due-dates")
        XCTAssertEqual(task.title, "Renamed")
        XCTAssertEqual(task.deadline, deadline)
    }

    func testClearsNotesAndDueDate() async throws {
        await state.selectList("seeded-due-dates")
        let editor = TaskEditor(task: try task("due-today", in: "seeded-due-dates"), listID: "seeded-due-dates")
        editor.notes = ""
        editor.dueDate = nil
        editor.save(in: state)
        await state.waitForPendingEditSync()
        let task = try task("due-today", in: "seeded-due-dates")
        XCTAssertNil(task.notes)
        XCTAssertNil(task.due)
    }

    func testNothingIsSentWithoutAChange() async throws {
        let editor = TaskEditor(task: try task("active-parent"), listID: listID)
        editor.title = "   "
        editor.save(in: state)
        editor.title = "Changed once"
        editor.save(in: state)
        editor.save(in: state)
        await state.waitForPendingEditSync()
        let writes = await api.writes
        XCTAssertEqual(writes, ["update active-parent Changed once"])
    }

    /// A task ticked while its title is being edited stays ticked.
    func testKeepsWhatChangedMeanwhile() async throws {
        let editor = TaskEditor(task: try task("active-standalone"), listID: listID)
        editor.title = "Renamed"
        await state.toggleTask(try task("active-standalone"))
        editor.save(in: state)
        await state.waitForPendingEditSync()
        let task = try task("active-standalone")
        XCTAssertEqual(task.title, "Renamed")
        XCTAssertTrue(task.isCompleted)
    }

    func testARefreshOnlyReplacesUntouchedFields() throws {
        let task = try task("active-standalone")
        let editor = TaskEditor(task: task, listID: listID)
        editor.title = "Mine"
        var refreshed = task
        refreshed.title = "Theirs"
        refreshed.notes = "New notes"
        editor.follow(refreshed)
        XCTAssertEqual(editor.title, "Mine")
        XCTAssertEqual(editor.notes, "New notes")
    }

    /// Leaving a task by opening another list saves it to its own list.
    func testSavesToItsOwnListAfterAnotherOneOpened() async throws {
        let editor = TaskEditor(task: try task("active-standalone"), listID: listID)
        editor.title = "Renamed"
        await state.selectList("seeded-due-dates")
        editor.save(in: state)
        await state.waitForPendingEditSync()
        await state.selectList(listID)
        await state.refreshTasks()
        XCTAssertNil(state.errorMessage)
        XCTAssertEqual(try task("active-standalone").title, "Renamed")
        XCTAssertFalse(state.tasks(in: "seeded-due-dates").contains { $0.title == "Renamed" })
    }

    /// The screen may be gone by the time Google refuses.
    func testARefusedSaveWaitsForReview() async throws {
        let editor = TaskEditor(task: try task("active-standalone"), listID: listID)
        editor.title = "Renamed"
        await refuse("update")
        editor.save(in: state)
        await state.waitForPendingEditSync()
        let conflict = try XCTUnwrap(state.pendingEditConflicts.first)
        XCTAssertEqual(conflict.title, "Renamed")

        await state.resolveConflict(conflict.id, keepingMine: true)
        XCTAssertEqual(try task("active-standalone").title, "Renamed")
        XCTAssertEqual(state.unsyncedChangeCount, 0)
    }

    func testATaskDeletedElsewhereWhileOpenWaitsForReview() async throws {
        let editor = TaskEditor(task: try task("active-standalone"), listID: listID)
        editor.notes = "Typed"
        await api.deleteElsewhere("active-standalone", in: listID)
        await state.refreshTasks()
        editor.save(in: state)
        await state.waitForPendingEditSync()
        XCTAssertEqual(state.pendingEditConflicts.first?.reason, .deletedElsewhere)
    }

    /// The app can be closed before Google answers.
    func testAnEditIsOnDiskAsSoonAsItIsSaved() throws {
        let editor = TaskEditor(task: try task("active-standalone"), listID: listID)
        editor.title = "Renamed"
        editor.save(in: state)
        state.saveNewTask(title: "Pack", parentID: "active-standalone", listID: listID)
        XCTAssertEqual(queueFile.load()?.queue.edits.count, 2)
        XCTAssertTrue(state.requiresSignOutConfirmation)
    }

    func testAnEditMadeWhileTheFirstIsBeingSentIsSentToo() async throws {
        let editor = TaskEditor(task: try task("active-standalone"), listID: listID)
        editor.title = "First"
        await api.pause(beforeWrite: 1)
        editor.save(in: state)
        try await waitForPausedWrite()
        editor.title = "Second"
        editor.save(in: state)
        await api.resume()
        await state.waitForPendingEditSync()
        XCTAssertEqual(try task("active-standalone").title, "Second")
        XCTAssertEqual(state.unsyncedChangeCount, 0)
    }

    func testAnEditMadeWhileTheTaskIsBeingCreatedIsSentToo() async throws {
        await api.setOffline(true)
        let added = await state.addTask(title: "New")
        let id = try XCTUnwrap(added?.id)
        await api.setOffline(false)
        await api.pause(beforeWrite: 1)
        let sync = Task { [state] in await state?.syncPendingEdits() }
        try await waitForPausedWrite()
        let editor = TaskEditor(task: try task(id), listID: listID)
        editor.notes = "Typed meanwhile"
        editor.save(in: state)
        await api.resume()
        await sync.value
        await state.waitForPendingEditSync()
        XCTAssertEqual(try task(id).notes, "Typed meanwhile")
        XCTAssertEqual(state.unsyncedChangeCount, 0)
    }

    func testATaskDeletedWhileBeingCreatedStaysDeleted() async throws {
        await api.setOffline(true)
        let added = await state.addTask(title: "Unwanted")
        await api.setOffline(false)
        await api.pause(beforeWrite: 1)
        let sync = Task { [state] in await state?.syncPendingEdits() }
        try await waitForPausedWrite()
        await state.deleteTask(try XCTUnwrap(added))
        await api.resume()
        await sync.value
        await state.waitForPendingEditSync()
        let onGoogle = await api.serverTasks(in: listID)
        XCTAssertFalse(onGoogle.contains { $0.title == "Unwanted" })
        XCTAssertEqual(state.unsyncedChangeCount, 0)
    }

    /// The open task's list and the task itself both get their real IDs.
    func testSavesInAListCreatedOffline() async throws {
        await api.setOffline(true)
        let createdList = await state.createTaskList(title: "Trip")
        let list = try XCTUnwrap(createdList)
        await state.selectList(list.id)
        let added = await state.addTask(title: "Pack")
        let editor = TaskEditor(task: try XCTUnwrap(added), listID: list.id)
        editor.notes = "Typed offline"
        await api.setOffline(false)
        await state.syncPendingEdits()
        editor.save(in: state)
        await state.waitForPendingEditSync()
        let realID = try XCTUnwrap(state.adoptedListIDs[list.id])
        let onGoogle = await api.serverTasks(in: realID)
        XCTAssertEqual(onGoogle.map(\.notes), ["Typed offline"])
        XCTAssertEqual(state.unsyncedChangeCount, 0)
    }

    func testSavesATaskThatMovedToAnotherList() async throws {
        let editor = TaskEditor(task: try task("active-standalone"), listID: listID)
        editor.notes = "Typed"
        await state.moveTask(try task("active-standalone"), toList: "seeded-due-dates")
        editor.save(in: state)
        await state.waitForPendingEditSync()
        let onGoogle = await api.serverTasks(in: "seeded-due-dates")
        XCTAssertEqual(onGoogle.first { $0.id == "active-standalone" }?.notes, "Typed")
        XCTAssertEqual(state.unsyncedChangeCount, 0)
    }

    /// Waits for `condition`, for 5 seconds at most.
    private func wait(_ what: String, until condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("still waiting: \(what)")
    }

    func testTheCircleOfAnOpenTaskSavesWhatIsTypedFirst() async throws {
        let id = "active-standalone"
        let draft = TaskDraft(task: try task(id), listID: listID)
        draft.editor.title = "Typed"
        draft.editor.notes = "Notes"
        draft.newSubtask = "Half a sub"
        draft.toggleDone(try task(id), listID: listID, in: state, pane: state.primaryPane)
        try await wait("the tick") { state.currentTask(id, inList: listID)?.isCompleted == true }
        XCTAssertEqual(try task(id).title, "Typed")
        XCTAssertEqual(draft.newSubtask, "Half a sub", "still being typed")
        await state.waitForPendingEditSync()

        let saved = try await api.listTasks(listId: listID, showCompleted: true, showHidden: true)
        let onGoogle = try XCTUnwrap(saved.first { $0.id == id })
        XCTAssertTrue(onGoogle.isCompleted)
        XCTAssertEqual(onGoogle.title, "Typed")
        XCTAssertEqual(onGoogle.notes, "Notes")
        XCTAssertEqual(state.unsyncedChangeCount, 0)
    }

    func testASecondTapInAnOpenTaskOpensTheSubtasksItTicked() async throws {
        let draft = TaskDraft(task: try task("active-parent"), listID: listID)
        let before = state.subtasks(of: "active-parent", inList: listID)
        XCTAssertEqual(Set(before.map(\.isCompleted)), [true, false], "one of each")
        draft.toggleDone(try task("active-parent"), listID: listID, in: state, pane: state.primaryPane)
        try await wait("the ticks") {
            state.currentTask("active-parent", inList: listID)?.isCompleted == true
                && state.subtasks(of: "active-parent", inList: listID).allSatisfy(\.isCompleted)
        }

        draft.toggleDone(try task("active-parent"), listID: listID, in: state, pane: state.primaryPane)
        try await wait("open again") {
            state.currentTask("active-parent", inList: listID)?.isCompleted == false
                && state.subtasks(of: "active-parent", inList: listID).map(\.isCompleted) == before.map(\.isCompleted)
        }
        try await Task.sleep(for: .milliseconds(200))
        await state.waitForPendingEditSync()
        let onGoogle = try await api.listTasks(listId: listID, showCompleted: true, showHidden: true)
        for task in before {
            XCTAssertEqual(onGoogle.first { $0.id == task.id }?.isCompleted, task.isCompleted, task.id)
        }
        XCTAssertEqual(onGoogle.first { $0.id == "active-parent" }?.isCompleted, false)
    }

    func testTheCircleOfAnOpenTaskWorksOffline() async throws {
        await api.setOffline(true)
        await state.refreshEverything()
        let id = "active-standalone"
        let draft = TaskDraft(task: try task(id), listID: listID)
        draft.editor.title = "Typed offline"
        draft.toggleDone(try task(id), listID: listID, in: state, pane: state.primaryPane)
        try await wait("the tick") { state.currentTask(id, inList: listID)?.isCompleted == true }

        await api.setOffline(false)
        await state.refreshEverything()
        await state.waitForPendingEditSync()
        let saved = try await api.listTasks(listId: listID, showCompleted: true, showHidden: true)
        let onGoogle = try XCTUnwrap(saved.first { $0.id == id })
        XCTAssertTrue(onGoogle.isCompleted)
        XCTAssertEqual(onGoogle.title, "Typed offline")
    }

    func testTheCircleKeepsWhatIsTypedInTheDemo() async throws {
        let demo = AppStateFactory.testing(LaunchOptions(isTesting: true, isDemo: true))
        await demo.loadTaskLists()
        let listID = try XCTUnwrap(demo.taskLists.first).id
        await demo.selectList(listID)
        let task = try XCTUnwrap(demo.tasks.first { !$0.isCompleted })
        let draft = TaskDraft(task: task, listID: listID)
        draft.editor.title = "Typed"
        draft.toggleDone(task, listID: listID, in: demo, pane: demo.primaryPane)
        try await wait("the tick") { demo.currentTask(task.id, inList: listID)?.isCompleted == true }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(demo.currentTask(task.id, inList: listID)?.title, "Typed")
        XCTAssertEqual(demo.currentTask(task.id, inList: listID)?.isCompleted, true)
    }

    func testASpaceAfterTheTitleIsNoChange() throws {
        let task = try task("active-standalone")
        let editor = TaskEditor(task: task, listID: listID)
        editor.title = task.title + " "
        editor.follow(task)
        XCTAssertEqual(editor.title, task.title + " ")
        var renamed = task
        renamed.title = "Theirs"
        editor.follow(renamed)
        XCTAssertEqual(editor.title, "Theirs")
    }

    func testOfflineEditsReachGoogleOnTheNextRefresh() async throws {
        await api.setOffline(true)
        await state.addTask(title: "Offline")
        let temporaryID = try XCTUnwrap(state.tasks.first { $0.title == "Offline" }?.id)
        let editor = TaskEditor(task: try task(temporaryID), listID: listID)
        editor.notes = "Notes"
        editor.title = "Offline, renamed"
        editor.save(in: state)
        XCTAssertTrue(state.isPending(taskID: temporaryID))
        XCTAssertEqual(state.firstID(ofTask: temporaryID), temporaryID)

        await api.setOffline(false)
        await state.refreshEverything()
        await state.waitForPendingEditSync()
        XCTAssertEqual(state.pendingEditCount, 0)
        let onGoogle = await api.serverTasks(in: listID)
        let created = try XCTUnwrap(onGoogle.first { $0.title == "Offline, renamed" })
        XCTAssertEqual(created.notes, "Notes")

        // An editor still open on the temporary ID follows the real task.
        XCTAssertEqual(state.currentTask(temporaryID, inList: listID)?.id, created.id)
        editor.notes = "Edited later"
        editor.save(in: state)
        await state.waitForPendingEditSync()
        XCTAssertEqual(try task(created.id).notes, "Edited later")
        XCTAssertEqual(state.firstID(ofTask: created.id), temporaryID)
    }

    /// Only after what Google has: it puts a new task first.
    func testANewTaskIsCreatedThenMovedToTheEnd() async throws {
        let last = try XCTUnwrap(tasksSortedByGooglePosition(state.tasks.filter { $0.parent == nil && !$0.isCompleted }).last)
        state.saveNewTask(title: "Last", listID: listID, isLast: true)
        await state.waitForPendingEditSync()
        let writes = await api.writes
        XCTAssertEqual(writes, ["create \(listID) Last", "move srv-1 after \(last.id)"])
        XCTAssertEqual(state.unsyncedChangeCount, 0)
    }
}

@MainActor
final class IOSTaskDropTests: XCTestCase {
    /// A, A1, A2, (A3 done), B, C, C1
    private let rows: [TaskListTaskEntry] = [
        entry("A"), entry("A1", under: "A"), entry("A2", under: "A"), entry("A3", under: "A", done: true),
        entry("B"), entry("C"), entry("C1", under: "C"),
    ]

    private static func entry(_ id: String, under parent: String? = nil, done: Bool = false) -> TaskListTaskEntry {
        TaskListTaskEntry(
            task: TaskItem(
                id: id, title: id, notes: nil, status: done ? .completed : .needsAction, due: nil,
                selfLink: nil, parent: parent, position: nil, updated: nil
            ),
            indentLevel: parent == nil ? 0 : 1,
            section: .active
        )
    }

    private func drop(_ source: Int, _ offset: Int, reversed: Bool = false) -> TaskMoveDestination? {
        taskDropDestination(in: rows, from: source, to: offset, reversed: reversed)
    }

    func testAParentLandsBetweenParents() {
        XCTAssertEqual(drop(5, 0), TaskMoveDestination(parentID: nil, previousTaskID: nil))
        XCTAssertEqual(drop(5, 4), TaskMoveDestination(parentID: nil, previousTaskID: "A"))
        // Between A's subtasks means after A.
        XCTAssertEqual(drop(5, 2), TaskMoveDestination(parentID: nil, previousTaskID: "A"))
        XCTAssertEqual(drop(0, 7), TaskMoveDestination(parentID: nil, previousTaskID: "C"))
    }

    func testAParentInAReversedList() {
        // Shown bottom to top, the row below is the one before it at Google.
        XCTAssertEqual(drop(5, 0, reversed: true), TaskMoveDestination(parentID: nil, previousTaskID: "A"))
        XCTAssertEqual(drop(0, 7, reversed: true), TaskMoveDestination(parentID: nil, previousTaskID: nil))
    }

    func testASubtaskStaysUnderAParent() {
        XCTAssertEqual(drop(2, 1), TaskMoveDestination(parentID: "A", previousTaskID: nil))
        XCTAssertEqual(drop(1, 3), TaskMoveDestination(parentID: "A", previousTaskID: "A2"))
        // Past the completed one, which has no place among the open ones.
        XCTAssertEqual(drop(1, 4), TaskMoveDestination(parentID: "A", previousTaskID: "A2"))
        XCTAssertEqual(drop(1, 5), TaskMoveDestination(parentID: "B", previousTaskID: nil))
        XCTAssertEqual(drop(1, 7), TaskMoveDestination(parentID: "C", previousTaskID: "C1"))
    }

    func testASubtaskShownWithoutItsCompletedParent() {
        // S's parent is completed, so All shows S at the left edge. C is in another list.
        let orphan = TaskListTaskEntry(task: Self.entry("S", under: "done").task, indentLevel: 0, section: .active)
        let rows = [Self.entry("A"), Self.entry("B"), Self.entry("B1", under: "B"), orphan, Self.entry("C")]
        let lists = ["A": "1", "S": "1", "B": "1", "B1": "1", "C": "2"]
        func drop(_ source: Int, _ offset: Int, in rows: [TaskListTaskEntry]) -> TaskMoveDestination? {
            taskDropDestination(in: rows, from: source, to: offset, reversed: false, listIDs: lists)
        }
        XCTAssertEqual(drop(0, 4, in: rows), TaskMoveDestination(parentID: nil, previousTaskID: "B"), "below S")
        XCTAssertNil(drop(2, 4, in: rows), "a subtask can't go under another one")
        let first = [orphan, rows[0], rows[4]]
        XCTAssertEqual(drop(1, 0, in: first), TaskMoveDestination(parentID: nil, previousTaskID: nil))
        XCTAssertNil(drop(1, 3, in: first), "another list")
    }

    func testDropsThatMakeNoSense() {
        XCTAssertNil(drop(1, 0), "a subtask above every parent")
        XCTAssertNil(drop(3, 1), "a completed subtask")
        XCTAssertNil(drop(9, 0))
    }
}

@MainActor
final class IOSEditingHelperTests: XCTestCase {
    func testTaskQuickAddDateChoices() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let evening = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 23)))
        let dates = TaskQuickAddDateChoice.allCases.map {
            calendar.dateComponents([.year, .month, .day, .hour], from: $0.date(from: evening, calendar: calendar))
        }
        XCTAssertEqual(dates, [
            DateComponents(year: 2026, month: 12, day: 31, hour: 0),
            DateComponents(year: 2027, month: 1, day: 1, hour: 0),
            DateComponents(year: 2027, month: 1, day: 7, hour: 0),
        ])
    }

    func testHidingCompletedTasksAlsoHidesCompletedSubtasks() async {
        let state = AppStateFactory.testing(LaunchOptions(isTesting: true))
        await state.refreshEverything()
        await state.selectList("seeded-list")
        let all = TaskRows(state: state, pane: state.primaryPane)
        XCTAssertTrue(all.active.contains { $0.task.isCompleted })
        XCTAssertFalse(all.completed.isEmpty)

        let open = TaskRows(state: state, pane: state.primaryPane, showsCompleted: false)
        XCTAssertFalse((open.active + open.completed).contains { $0.task.isCompleted })
        XCTAssertFalse(open.active.isEmpty)
    }
}
