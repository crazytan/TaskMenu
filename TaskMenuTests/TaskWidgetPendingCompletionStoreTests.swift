import XCTest
@testable import TaskMenu

/// The App Group file where the widget leaves completions it could not send,
/// and how the snapshot store keeps those tasks hidden until they sync.
final class TaskWidgetPendingCompletionStoreTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUp() {
        super.setUp()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TaskWidgetPendingCompletionStoreTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        tempDirectory = nil
        super.tearDown()
    }

    private func completion(_ taskID: String, list: String = "list-1") -> TaskWidgetPendingCompletion {
        TaskWidgetPendingCompletion(
            listID: list,
            task: TaskWidgetTaskSnapshot(id: taskID, title: "Task \(taskID)", updated: "2026-12-10T10:00:00.000Z")
        )
    }

    func testAppendedCompletionsReadBackInOrder() throws {
        let store = TaskWidgetPendingCompletionStore(directoryURL: tempDirectory)
        try store.append([completion("t1")])
        try store.append([completion("t2"), completion("t1")])

        XCTAssertEqual(store.read().map(\.task.id), ["t1", "t2"], "a task waiting already is not added twice")
        XCTAssertEqual(store.read().first?.task.updated, "2026-12-10T10:00:00.000Z")
    }

    func testRemovingEntriesLeavesTheOthers() throws {
        let store = TaskWidgetPendingCompletionStore(directoryURL: tempDirectory)
        let first = completion("t1")
        try store.append([first, completion("t2")])

        store.remove(ids: [first.id])

        XCTAssertEqual(store.read().map(\.task.id), ["t2"])
    }

    func testAccountKeysMatchPerAccountAndHideTheAddress() {
        let key = TaskWidgetAccountKey.make(email: "Me@Example.com ")
        XCTAssertEqual(key, TaskWidgetAccountKey.make(email: "me@example.com"))
        XCTAssertNotEqual(key, TaskWidgetAccountKey.make(email: "you@example.com"))
        XCTAssertFalse(key?.contains("example") ?? true)
        XCTAssertNil(TaskWidgetAccountKey.make(email: nil))
    }

    func testClearDropsEverything() throws {
        let store = TaskWidgetPendingCompletionStore(directoryURL: tempDirectory)
        try store.append([completion("t1")])

        store.clear()

        XCTAssertEqual(store.read(), [])
    }

    func testWithoutAnAppGroupAppendThrowsAndReadsAreEmpty() {
        let store = TaskWidgetPendingCompletionStore(directoryURL: nil)

        XCTAssertThrowsError(try store.append([completion("t1")]))
        XCTAssertEqual(store.read(), [])
    }

    func testOfflineErrorsAreRecognized() {
        XCTAssertTrue(TaskWidgetPendingCompletionStore.isOfflineError(APIError.networkError(URLError(.notConnectedToInternet))))
        XCTAssertTrue(TaskWidgetPendingCompletionStore.isOfflineError(URLError(.timedOut)))
        XCTAssertFalse(TaskWidgetPendingCompletionStore.isOfflineError(APIError.serverError(500, nil)))
        XCTAssertFalse(TaskWidgetPendingCompletionStore.isOfflineError(APIError.unauthorized))
    }

    // MARK: Snapshot store

    func testAFreshListLeavesOutTasksWaitingToSync() throws {
        let snapshots = TaskWidgetSnapshotStore(directoryURL: tempDirectory)
        try snapshots.pendingCompletions.append([completion("t1")])

        let accepted = try snapshots.replaceList(
            TaskWidgetListSnapshot(id: "list-1", title: "Errands", refreshedAt: Date(), tasks: [
                TaskWidgetTaskSnapshot(id: "t1", title: "Buy milk"),
                TaskWidgetTaskSnapshot(id: "t2", title: "Buy eggs"),
            ]),
            requestStartedAt: Date()
        )

        XCTAssertTrue(accepted)
        XCTAssertEqual(snapshots.read().lists.first?.tasks.map(\.id), ["t2"])
    }

    func testAWaitingTaskInAnotherListIsNotHidden() throws {
        let snapshots = TaskWidgetSnapshotStore(directoryURL: tempDirectory)
        try snapshots.pendingCompletions.append([completion("t1", list: "list-2")])

        try snapshots.replaceList(
            TaskWidgetListSnapshot(id: "list-1", title: "Errands", tasks: [TaskWidgetTaskSnapshot(id: "t1", title: "Buy milk")]),
            requestStartedAt: Date()
        )

        XCTAssertEqual(snapshots.read().lists.first?.tasks.map(\.id), ["t1"])
    }

    func testRemoveTasksKeepsTheListsRefreshTime() throws {
        let snapshots = TaskWidgetSnapshotStore(directoryURL: tempDirectory)
        let refreshedAt = Date(timeIntervalSince1970: 1_000)
        try snapshots.replaceList(
            TaskWidgetListSnapshot(id: "list-1", title: "Errands", refreshedAt: refreshedAt, tasks: [
                TaskWidgetTaskSnapshot(id: "t1", title: "Buy milk"),
                TaskWidgetTaskSnapshot(id: "t2", title: "Buy eggs"),
            ]),
            requestStartedAt: refreshedAt
        )

        XCTAssertTrue(try snapshots.removeTasks(["t1"], fromList: "list-1"))
        XCTAssertFalse(try snapshots.removeTasks(["t1"], fromList: "list-1"))

        let list = try XCTUnwrap(snapshots.read().lists.first)
        XCTAssertEqual(list.tasks.map(\.id), ["t2"])
        XCTAssertEqual(list.refreshedAt, refreshedAt)
    }
}
