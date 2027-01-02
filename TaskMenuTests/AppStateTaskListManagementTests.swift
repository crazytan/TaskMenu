import XCTest
@testable import TaskMenu

/// Renaming and deleting task lists through `AppState`: the default list is
/// refused, nothing changes until Google confirms, every pane showing a
/// deleted list moves on, its reminders and cached tasks go, and the widget
/// catalog follows. Runs against `ListManagementTasksAPI`, a wrapper around
/// `DemoTasksAPI` (lists `demo-today`, the default, then `demo-work` and
/// `demo-personal`) that can fail or hold each call.
@MainActor
final class AppStateTaskListManagementTests: XCTestCase {
    private var userDefaults: UserDefaults!
    private var userDefaultsSuiteName: String!
    private var dueDateNotificationService: TestDueDateNotificationService!
    private var publisher: RecordingTaskWidgetSnapshotPublisher!
    private var api: ListManagementTasksAPI!
    private var state: AppState!

    override func setUp() async throws {
        userDefaultsSuiteName = "dev.crazytan.TaskMenu.tests.listmanagement.\(UUID().uuidString)"
        userDefaults = UserDefaults(suiteName: userDefaultsSuiteName)
        userDefaults.removePersistentDomain(forName: userDefaultsSuiteName)
        dueDateNotificationService = TestDueDateNotificationService()
        publisher = RecordingTaskWidgetSnapshotPublisher()
        api = ListManagementTasksAPI()
        state = AppState(
            authService: GoogleAuthService(keychain: InMemoryKeychainService()),
            api: api,
            userDefaults: userDefaults,
            dueDateNotificationService: dueDateNotificationService,
            widgetSnapshotPublisher: publisher
        )
    }

    override func tearDown() async throws {
        if let userDefaultsSuiteName {
            userDefaults.removePersistentDomain(forName: userDefaultsSuiteName)
        }
        userDefaults = nil
        userDefaultsSuiteName = nil
        dueDateNotificationService = nil
        publisher = nil
        api = nil
        state = nil
    }

    // MARK: - Helpers

    private func signInAndLoad() async {
        state.isSignedIn = true
        await state.loadTaskLists()
    }

    private var listIDs: [String] { state.taskLists.map(\.id) }

    private func lastCatalogListIDs() -> [String]? {
        publisher.calls.compactMap { call -> [String]? in
            if case let .catalog(_, listIDs, _) = call { return listIDs }
            return nil
        }.last
    }

    private func waitUntil(_ condition: @escaping () async -> Bool) async {
        for _ in 0..<200 {
            if await condition() { return }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    // MARK: - Default list

    func testTheFirstListIsTheDefaultAndCannotBeDeleted() async {
        await signInAndLoad()

        XCTAssertEqual(state.defaultTaskListID, "demo-today")
        XCTAssertFalse(state.canDeleteTaskList("demo-today"))
        XCTAssertTrue(state.canDeleteTaskList("demo-work"))
        XCTAssertFalse(state.canDeleteTaskList("unknown-list"))
    }

    func testDeletingTheDefaultListIsRefusedWithoutAskingGoogle() async {
        await signInAndLoad()

        let deleted = await state.deleteTaskList("demo-today")

        XCTAssertFalse(deleted)
        let deleteCalls = await api.deleteTaskListCalls
        XCTAssertEqual(deleteCalls, [])
        XCTAssertEqual(listIDs, ["demo-today", "demo-work", "demo-personal"])
        XCTAssertEqual(state.primaryPane.selectedListId, "demo-today")
    }

    func testNothingCanBeDeletedWhenSignedOut() {
        XCTAssertNil(state.defaultTaskListID)
        XCTAssertFalse(state.canDeleteTaskList("demo-work"))
    }

    // MARK: - Rename

    func testRenameTrimsTheTitleAndShowsItInThePickerAndTheOtherPane() async {
        state.sideBySideListsEnabled = true
        await signInAndLoad()
        await state.selectList("demo-work", in: state.secondaryPane)
        publisher.reset()

        let renamed = await state.renameTaskList("demo-work", to: "  Office  ")

        XCTAssertTrue(renamed)
        let renameCalls = await api.renameTaskListCalls
        XCTAssertEqual(renameCalls.map(\.title), ["Office"])
        XCTAssertEqual(state.taskLists.map(\.title), ["Today", "Office", "Personal"], "the list keeps its place")
        XCTAssertEqual(state.selectedList(in: state.secondaryPane)?.title, "Office")
        XCTAssertEqual(lastCatalogListIDs(), ["demo-today", "demo-work", "demo-personal"], "the widget catalog is republished")
    }

    func testRenameIgnoresBlankAndUnchangedTitles() async {
        await signInAndLoad()

        let blank = await state.renameTaskList("demo-work", to: "   ")
        let unchanged = await state.renameTaskList("demo-work", to: " Work ")

        XCTAssertFalse(blank)
        XCTAssertFalse(unchanged)
        let renameCalls = await api.renameTaskListCalls
        XCTAssertTrue(renameCalls.isEmpty)
        XCTAssertEqual(state.taskLists.map(\.title), ["Today", "Work", "Personal"])
    }

    func testRenameFailureKeepsTheOldTitleAndShowsTheError() async {
        await signInAndLoad()
        await api.failRename(with: APIError.serverError(500, "boom"))
        publisher.reset()

        let renamed = await state.renameTaskList("demo-work", to: "Office")

        XCTAssertFalse(renamed)
        XCTAssertEqual(state.taskLists.map(\.title), ["Today", "Work", "Personal"])
        XCTAssertEqual(state.errorMessage, "Server error 500: boom")
        XCTAssertNil(lastCatalogListIDs(), "nothing is republished")
    }

    // MARK: - Deletion summary

    func testDeletionSummaryCountsEveryTaskIncludingCompletedAndSubtasks() async throws {
        await signInAndLoad()
        let expected = try await DemoTasksAPI().listTasks(listId: "demo-work", showCompleted: true, showHidden: true)

        let summary = await state.deletionSummary(forList: "demo-work")

        XCTAssertEqual(
            summary,
            TaskListDeletionSummary(
                listID: "demo-work",
                listTitle: "Work",
                taskCount: expected.count,
                completedTaskCount: expected.filter(\.isCompleted).count
            )
        )
        XCTAssertGreaterThan(summary?.completedTaskCount ?? 0, 0, "the demo list has completed tasks to count")
        let fetches = await api.listTasksCalls
        XCTAssertEqual(fetches.last?.listID, "demo-work")
        XCTAssertEqual(fetches.last?.showCompleted, true)
        XCTAssertEqual(fetches.last?.showHidden, true)
    }

    func testDeletionSummaryIsNilForTheDefaultList() async {
        await signInAndLoad()
        let summary = await state.deletionSummary(forList: "demo-today")
        XCTAssertNil(summary)
    }

    func testDeletionSummaryFailureShowsTheErrorAndAsksNothing() async {
        await signInAndLoad()
        await api.failListTasks(with: APIError.serverError(503, "busy"))

        let summary = await state.deletionSummary(forList: "demo-work")

        XCTAssertNil(summary)
        XCTAssertEqual(state.errorMessage, "Server error 503: busy")
        XCTAssertEqual(listIDs, ["demo-today", "demo-work", "demo-personal"])
    }

    // MARK: - Delete

    func testDeleteMovesThePaneToTheNextList() async {
        await signInAndLoad()
        await state.selectList("demo-work")

        let deleted = await state.deleteTaskList("demo-work")

        XCTAssertTrue(deleted)
        let deleteCalls = await api.deleteTaskListCalls
        XCTAssertEqual(deleteCalls, ["demo-work"])
        XCTAssertEqual(listIDs, ["demo-today", "demo-personal"])
        XCTAssertEqual(state.primaryPane.selectedListId, "demo-personal")
        XCTAssertFalse(state.primaryPane.tasks.isEmpty, "the next list's tasks load")
        XCTAssertEqual(state.primaryPane.tasks.map(\.id), state.cachedTasks(forListID: "demo-personal")?.map(\.id))
        XCTAssertNil(state.cachedTasks(forListID: "demo-work"))
        XCTAssertEqual(lastCatalogListIDs(), ["demo-today", "demo-personal"])
    }

    func testDeletingTheLastListMovesThePaneToTheOneBefore() async {
        await signInAndLoad()
        await state.selectList("demo-personal")

        let deleted = await state.deleteTaskList("demo-personal")

        XCTAssertTrue(deleted)
        XCTAssertEqual(state.primaryPane.selectedListId, "demo-work")
    }

    func testDeleteMovesBothSideBySidePanesOffTheList() async {
        state.sideBySideListsEnabled = true
        await signInAndLoad()
        await state.selectList("demo-work")
        await state.selectList("demo-work", in: state.secondaryPane)

        let deleted = await state.deleteTaskList("demo-work")

        XCTAssertTrue(deleted)
        XCTAssertEqual(state.primaryPane.selectedListId, "demo-personal")
        XCTAssertEqual(state.secondaryPane.selectedListId, "demo-personal")
        XCTAssertFalse(state.secondaryPane.tasks.isEmpty)
    }

    func testDeleteMovesOnlyThePaneThatShowedTheList() async {
        state.sideBySideListsEnabled = true
        await signInAndLoad()
        await state.selectList("demo-today")
        await state.selectList("demo-personal", in: state.secondaryPane)

        let deleted = await state.deleteTaskList("demo-personal")

        XCTAssertTrue(deleted)
        XCTAssertEqual(state.primaryPane.selectedListId, "demo-today", "the other pane stays put")
        XCTAssertEqual(state.secondaryPane.selectedListId, "demo-work")
        XCTAssertEqual(
            userDefaults.string(forKey: Constants.UserDefaults.secondarySelectedListIdKey),
            "demo-work",
            "the new choice is saved for the next launch"
        )
    }

    /// A hidden secondary pane that still holds the deleted list must not
    /// bring it back when side by side is turned on again.
    func testDeleteClearsAHiddenSecondaryPaneThatHeldTheList() async {
        state.sideBySideListsEnabled = true
        await signInAndLoad()
        await state.selectList("demo-work", in: state.secondaryPane)
        state.sideBySideListsEnabled = false

        let deleted = await state.deleteTaskList("demo-work")

        XCTAssertTrue(deleted)
        XCTAssertNotEqual(state.secondaryPane.selectedListId, "demo-work")
        state.sideBySideListsEnabled = true
        await waitUntil { @MainActor in self.state.secondaryPane.selectedListId != nil }
        XCTAssertNotEqual(state.secondaryPane.selectedListId, "demo-work")
        XCTAssertTrue(listIDs.contains(state.secondaryPane.selectedListId ?? ""))
    }

    func testDeleteRemovesTheListsReminders() async {
        await signInAndLoad()

        let deleted = await state.deleteTaskList("demo-work")

        XCTAssertTrue(deleted)
        await state.waitForNotificationWork()
        let removedLists = await dueDateNotificationService.removedAllForListIDs
        XCTAssertEqual(removedLists, ["demo-work"])
        let removeAllCount = await dueDateNotificationService.removeAllCallCount
        XCTAssertEqual(removeAllCount, 0, "other lists keep their reminders")
    }

    /// The count is fetched, the person confirms, and Google then refuses:
    /// lists, panes, cached tasks, reminders and the widget stay as they were.
    func testDeleteFailureAfterTheSummaryLeavesEverythingUnchanged() async {
        state.sideBySideListsEnabled = true
        await signInAndLoad()
        await state.selectList("demo-work")
        await state.selectList("demo-work", in: state.secondaryPane)
        let summary = await state.deletionSummary(forList: "demo-work")
        XCTAssertNotNil(summary)
        let tasksBefore = state.primaryPane.tasks.map(\.id)
        let cachedBefore = state.cachedTasks(forListID: "demo-work")?.map(\.id)
        await api.failDelete(with: APIError.serverError(500, "boom"))
        publisher.reset()

        let deleted = await state.deleteTaskList("demo-work")

        XCTAssertFalse(deleted)
        XCTAssertEqual(state.errorMessage, "Server error 500: boom")
        XCTAssertEqual(listIDs, ["demo-today", "demo-work", "demo-personal"])
        XCTAssertEqual(state.primaryPane.selectedListId, "demo-work")
        XCTAssertEqual(state.secondaryPane.selectedListId, "demo-work")
        XCTAssertEqual(state.primaryPane.tasks.map(\.id), tasksBefore)
        XCTAssertEqual(state.cachedTasks(forListID: "demo-work")?.map(\.id), cachedBefore)
        await state.waitForNotificationWork()
        let removedLists = await dueDateNotificationService.removedAllForListIDs
        XCTAssertEqual(removedLists, [])
        XCTAssertTrue(publisher.calls.isEmpty, "the widget is not touched")
        XCTAssertTrue(state.canDeleteTaskList("demo-work"), "the list can be deleted again")
    }

    func testDeleteNetworkFailureLeavesEverythingUnchanged() async {
        await signInAndLoad()
        await state.selectList("demo-work")
        await api.failDelete(with: APIError.networkError(URLError(.notConnectedToInternet)))

        let deleted = await state.deleteTaskList("demo-work")

        XCTAssertFalse(deleted)
        XCTAssertTrue(state.errorMessage?.hasPrefix("Network error") == true)
        XCTAssertEqual(listIDs, ["demo-today", "demo-work", "demo-personal"])
        XCTAssertEqual(state.primaryPane.selectedListId, "demo-work")
    }

    /// Two confirmations in a row (a double click, or both panes) send one
    /// request; the second is refused while the first is in flight.
    func testASecondDeleteWhileTheFirstIsInFlightIsRefused() async {
        await signInAndLoad()
        await api.holdDeletes()

        let first = Task { await state.deleteTaskList("demo-work") }
        await waitUntil { await self.api.deleteTaskListCalls.count == 1 }
        XCTAssertFalse(state.canDeleteTaskList("demo-work"))
        let second = await state.deleteTaskList("demo-work")
        await api.releaseDeletes()
        let firstResult = await first.value

        XCTAssertTrue(firstResult)
        XCTAssertFalse(second)
        let deleteCalls = await api.deleteTaskListCalls
        XCTAssertEqual(deleteCalls, ["demo-work"])
        XCTAssertEqual(listIDs, ["demo-today", "demo-personal"])
    }

    /// Signing out while Google deletes the list must not write the result
    /// into the signed-out state.
    func testSignOutDuringDeleteLeavesSignedOutStateAlone() async {
        await signInAndLoad()
        await api.holdDeletes()

        let deletion = Task { await state.deleteTaskList("demo-work") }
        await waitUntil { await self.api.deleteTaskListCalls.count == 1 }
        state.signOut()
        await api.releaseDeletes()
        let deleted = await deletion.value

        XCTAssertFalse(deleted)
        XCTAssertTrue(state.taskLists.isEmpty)
        XCTAssertNil(state.primaryPane.selectedListId)
    }

    // MARK: - Demo mode

    func testDemoModeRenamesAndDeletesInMemory() async {
        let demoState = AppState(
            authService: GoogleAuthService(keychain: InMemoryKeychainService()),
            userDefaults: userDefaults,
            dueDateNotificationService: dueDateNotificationService
        )
        demoState.enterDemoMode()
        await waitUntil { @MainActor in demoState.taskLists.count == 3 }

        let renamed = await demoState.renameTaskList("demo-work", to: "Office")
        let deleted = await demoState.deleteTaskList("demo-personal")
        await demoState.loadTaskLists()

        XCTAssertTrue(renamed)
        XCTAssertTrue(deleted)
        XCTAssertEqual(demoState.taskLists.map(\.title), ["Today", "Office"], "the demo API kept both changes")
    }
}

/// Wraps `DemoTasksAPI`, recording list calls and able to fail rename,
/// delete or task fetches, or hold deletes until released.
private actor ListManagementTasksAPI: TasksAPIProtocol {
    struct ListTasksCall: Equatable {
        let listID: String
        let showCompleted: Bool
        let showHidden: Bool
    }

    struct RenameCall: Equatable {
        let listID: String
        let title: String
    }

    private let wrapped = DemoTasksAPI()
    private(set) var listTasksCalls: [ListTasksCall] = []
    private(set) var renameTaskListCalls: [RenameCall] = []
    private(set) var deleteTaskListCalls: [String] = []
    private var renameError: Error?
    private var deleteError: Error?
    private var listTasksError: Error?
    private var isHoldingDeletes = false
    private var heldDeletes: [CheckedContinuation<Void, Never>] = []

    func failRename(with error: Error) { renameError = error }
    func failDelete(with error: Error) { deleteError = error }
    func failListTasks(with error: Error) { listTasksError = error }
    func holdDeletes() { isHoldingDeletes = true }

    func releaseDeletes() {
        isHoldingDeletes = false
        let continuations = heldDeletes
        heldDeletes = []
        continuations.forEach { $0.resume() }
    }

    func listTaskLists() async throws -> [TaskList] {
        try await wrapped.listTaskLists()
    }

    func createTaskList(title: String) async throws -> TaskList {
        try await wrapped.createTaskList(title: title)
    }

    func renameTaskList(listId: String, title: String) async throws -> TaskList {
        renameTaskListCalls.append(RenameCall(listID: listId, title: title))
        if let renameError { throw renameError }
        return try await wrapped.renameTaskList(listId: listId, title: title)
    }

    func deleteTaskList(listId: String) async throws {
        deleteTaskListCalls.append(listId)
        if isHoldingDeletes {
            await withCheckedContinuation { heldDeletes.append($0) }
        }
        if let deleteError { throw deleteError }
        try await wrapped.deleteTaskList(listId: listId)
    }

    func listTasks(listId: String, showCompleted: Bool, showHidden: Bool) async throws -> [TaskItem] {
        listTasksCalls.append(ListTasksCall(listID: listId, showCompleted: showCompleted, showHidden: showHidden))
        if let listTasksError { throw listTasksError }
        return try await wrapped.listTasks(listId: listId, showCompleted: showCompleted, showHidden: showHidden)
    }

    func createTask(listId: String, title: String, notes: String?, due: String?, parentId: String?) async throws -> TaskItem {
        try await wrapped.createTask(listId: listId, title: title, notes: notes, due: due, parentId: parentId)
    }

    func updateTask(listId: String, taskId: String, task: TaskItem) async throws -> TaskItem {
        try await wrapped.updateTask(listId: listId, taskId: taskId, task: task)
    }

    func deleteTask(listId: String, taskId: String) async throws {
        try await wrapped.deleteTask(listId: listId, taskId: taskId)
    }

    func moveTask(
        listId: String,
        taskId: String,
        parentId: String?,
        previousTaskId: String?,
        destinationListId: String?
    ) async throws -> TaskItem {
        try await wrapped.moveTask(
            listId: listId,
            taskId: taskId,
            parentId: parentId,
            previousTaskId: previousTaskId,
            destinationListId: destinationListId
        )
    }
}
