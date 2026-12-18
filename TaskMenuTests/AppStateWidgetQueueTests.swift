import XCTest
@testable import TaskMenu

/// Completions tapped in the widget while offline: the app takes them from
/// the shared file into its queue, shows them, and sends them with
/// everything else, conflict check included.
@MainActor
final class AppStateWidgetQueueTests: OfflineEditTestCase {
    private var tempDirectory: URL!
    private var widgetStore: TaskWidgetPendingCompletionStore!

    override func setUp() async throws {
        try await super.setUp()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppStateWidgetQueueTests-\(UUID().uuidString)")
        widgetStore = TaskWidgetPendingCompletionStore(directoryURL: tempDirectory)
        widgetCompletions = widgetStore
    }

    override func tearDown() async throws {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        tempDirectory = nil
        widgetStore = nil
        try await super.tearDown()
    }

    /// What the widget saves when a tap can't reach Google.
    private func widgetTapsOffline(_ taskID: String, title: String, list: String = "list1") throws {
        try widgetStore.append([
            TaskWidgetPendingCompletion(
                listID: list,
                task: TaskWidgetTaskSnapshot(id: taskID, title: title, updated: ServerTasksAPI.baseUpdated)
            ),
        ])
    }

    func testALoadedTaskIsQueuedAsAnUpdateAndShownCompleted() async throws {
        let state = await makeOfflineState()
        try widgetTapsOffline("t2", title: "Call Sam")

        state.importWidgetCompletions()

        XCTAssertEqual(liveTask("t2", in: state)?.isCompleted, true)
        XCTAssertTrue(state.isPending(taskID: "t2"))
        XCTAssertEqual(state.pendingEditCount, 1)
        XCTAssertEqual(editStore.snapshot?.queue.count, 1, "saved like any other queued edit")
        XCTAssertEqual(widgetStore.read(), [], "taken out of the shared file")

        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["update t2 Call Sam completed"])
        XCTAssertEqual(state.pendingEditCount, 0)
    }

    func testAWidgetTapMergesWithAnEditAlreadyQueuedForThatTask() async throws {
        let state = await makeOfflineState()
        var renamed = try XCTUnwrap(liveTask("t2", in: state))
        renamed.title = "Call Sam back"
        await state.updateTask(renamed)
        try widgetTapsOffline("t2", title: "Call Sam back")

        state.importWidgetCompletions()

        XCTAssertEqual(state.pendingEditCount, 1)
        await goOnline(state)
        let writes = await api.writes
        XCTAssertEqual(writes, ["update t2 Call Sam back completed"])
    }

    func testATaskTheAppHasNotLoadedIsCompletedStatusOnly() async throws {
        let state = await makeOfflineState()
        // list2 was never opened in the app.
        try widgetTapsOffline("w1", title: "Write report", list: "list2")

        state.importWidgetCompletions()

        XCTAssertEqual(state.pendingEditCount, 1)
        XCTAssertTrue(state.isPending(taskID: "w1"))
        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["complete w1"], "never a full update: the widget has no notes to send")
        let server = await api.serverTasks(in: "list2")
        XCTAssertEqual(server.first?.isCompleted, true)
    }

    func testAWidgetTapOnATaskChangedElsewhereGoesToReview() async throws {
        let state = await makeOfflineState()
        try widgetTapsOffline("w1", title: "Write report", list: "list2")
        state.importWidgetCompletions()
        await api.editElsewhere("w1", in: "list2", title: "Write the annual report")

        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, [])
        let conflict = try XCTUnwrap(state.pendingEditConflicts.first)
        XCTAssertEqual(conflict.reason, .changedElsewhere)
        XCTAssertEqual(conflict.changeDescription, "Marked completed from the widget")
    }

    func testKeepingMineSendsTheWidgetCompletion() async throws {
        let state = await makeOfflineState()
        try widgetTapsOffline("w1", title: "Write report", list: "list2")
        state.importWidgetCompletions()
        await api.editElsewhere("w1", in: "list2", title: "Write the annual report")
        await goOnline(state)
        let conflict = try XCTUnwrap(state.pendingEditConflicts.first)

        await state.resolveConflict(conflict.id, keepingMine: true)

        let writes = await api.writes
        XCTAssertEqual(writes, ["complete w1"])
        let server = await api.serverTasks(in: "list2")
        XCTAssertEqual(server.first?.title, "Write the annual report", "status only: the other device's title stays")
        XCTAssertEqual(state.pendingEditConflicts, [])
    }

    func testAWidgetTapOnATaskDeletedElsewhereGoesToReview() async throws {
        let state = await makeOfflineState()
        try widgetTapsOffline("w1", title: "Write report", list: "list2")
        state.importWidgetCompletions()
        await api.deleteElsewhere("w1", in: "list2")

        await goOnline(state)

        XCTAssertEqual(state.pendingEditConflicts.first?.reason, .deletedElsewhere)
    }

    func testWidgetCompletionsWaitingAtLaunchAreTaken() async throws {
        try widgetTapsOffline("w1", title: "Write report", list: "list2")

        let state = makeState()

        XCTAssertEqual(state.pendingEditCount, 1)
        XCTAssertEqual(widgetStore.read(), [])
    }

    func testSyncAndSignOutSendsWidgetCompletionsToo() async throws {
        let state = await makeOfflineState()
        try widgetTapsOffline("t3", title: "Book flights")
        await api.setOffline(false)

        await state.signOutAfterSync()
        await state.waitForPendingEditSync()

        let writes = await api.writes
        XCTAssertEqual(writes, ["update t3 Book flights completed"])
        XCTAssertFalse(state.isSignedIn)
    }

    func testSigningOutDropsWidgetCompletionsStillWaiting() async throws {
        let state = await makeOfflineState()
        try widgetTapsOffline("t3", title: "Book flights")

        state.signOut()

        XCTAssertEqual(widgetStore.read(), [])
    }

    func testNothingIsTakenWhileSignedOut() async throws {
        let state = await makeOfflineState()
        state.signOut()
        try widgetTapsOffline("t3", title: "Book flights")

        state.importWidgetCompletions()

        XCTAssertEqual(widgetStore.read().count, 1)
        XCTAssertEqual(state.pendingEditCount, 0)
    }
}
