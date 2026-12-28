import XCTest
@testable import TaskMenu

/// Edits made while the queue is being sent (#30 review, cases 1 and 2):
/// the edit whose request is in flight must not absorb or lose a newer one.
/// Each test pauses `ServerTasksAPI` before a write, edits, then lets the
/// write through.
@MainActor
final class AppStateEditsDuringSyncTests: OfflineEditTestCase {
    private func rename(_ id: String, to title: String, in state: AppState) async throws {
        var task = try XCTUnwrap(liveTask(id, in: state))
        task.title = title
        await state.updateTask(task)
    }

    /// Restores the connection and waits until the replay is about to send
    /// write number `index`.
    private func goOnlineAndPause(beforeWrite index: Int) async {
        await api.pause(beforeWrite: index)
        await api.setOffline(false)
        monitor.send(true)
        await waitUntil { [api] in await api!.isPaused }
    }

    private func finishSync(_ state: AppState) async {
        await api.resume()
        await state.waitForPendingEditSync()
    }

    // Case 1: a second rename while the first is being sent.
    func testASecondRenameWhileTheFirstIsSentIsNotLost() async throws {
        let state = await makeOfflineState()
        try await rename("t1", to: "Buy oat milk", in: state)
        await goOnlineAndPause(beforeWrite: 1)

        try await rename("t1", to: "Buy soy milk", in: state)
        await finishSync(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["update t1 Buy oat milk", "update t1 Buy soy milk"])
        let server = await api.serverTasks(in: "list1")
        XCTAssertEqual(server.first { $0.id == "t1" }?.title, "Buy soy milk")
        XCTAssertEqual(liveTask("t1", in: state)?.title, "Buy soy milk")
        XCTAssertEqual(state.pendingEditCount, 0)
        XCTAssertEqual(state.pendingEditConflicts, [])
    }

    // Case 1: editing a new task while its create is being sent.
    func testEditingANewTaskWhileItsCreateIsSentIsNotLost() async throws {
        let state = await makeOfflineState()
        let createdResult = await state.addTask(title: "Water plants")
        let created = try XCTUnwrap(createdResult)
        await goOnlineAndPause(beforeWrite: 1)

        try await rename(created.id, to: "Water the plants", in: state)
        await finishSync(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["create list1 Water plants", "update srv-1 Water the plants"])
        let server = await api.serverTasks(in: "list1")
        XCTAssertEqual(server.first { $0.id == "srv-1" }?.title, "Water the plants")
        XCTAssertEqual(liveTask("srv-1", in: state)?.title, "Water the plants")
        XCTAssertEqual(state.pendingEditConflicts, [])
    }

    // Case 2: deleting a new task while its create is being sent.
    func testDeletingANewTaskWhileItsCreateIsSentDeletesItOnGoogle() async throws {
        let state = await makeOfflineState()
        let createdResult = await state.addTask(title: "Water plants")
        let created = try XCTUnwrap(createdResult)
        await goOnlineAndPause(beforeWrite: 1)

        await state.deleteTask(try XCTUnwrap(liveTask(created.id, in: state)))
        await finishSync(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["create list1 Water plants", "delete srv-1"])
        let serverTitles = await api.serverTasks(in: "list1").map(\.title)
        XCTAssertFalse(serverTitles.contains("Water plants"))
        XCTAssertFalse(state.tasks.contains { $0.title == "Water plants" })
        XCTAssertEqual(state.pendingEditConflicts, [])
    }

    // Similar: deleting a task Google knows while its edit is being sent.
    func testDeletingATaskWhileItsEditIsSentDeletesIt() async throws {
        let state = await makeOfflineState()
        try await rename("t2", to: "Call Sam back", in: state)
        await goOnlineAndPause(beforeWrite: 1)

        await state.deleteTask(try XCTUnwrap(liveTask("t2", in: state)))
        await finishSync(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["update t2 Call Sam back", "delete t2"])
        let serverIDs = await api.serverTasks(in: "list1").map(\.id)
        XCTAssertFalse(serverIDs.contains("t2"))
        XCTAssertEqual(state.pendingEditConflicts, [])
    }

    // Similar: reordering a task while its edit is being sent.
    func testReorderingATaskWhileItsEditIsSentSendsBoth() async throws {
        let state = await makeOfflineState()
        try await rename("t3", to: "Book flights to Lisbon", in: state)
        await goOnlineAndPause(beforeWrite: 1)

        await state.moveTask(try XCTUnwrap(liveTask("t3", in: state)), toParent: nil, after: nil)
        await finishSync(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["update t3 Book flights to Lisbon", "move t3"])
        XCTAssertEqual(state.rootTasks.first?.id, "t3")
        XCTAssertEqual(state.pendingEditConflicts, [])
    }

    // Similar: editing a task while its move to another list is being sent.
    func testEditingATaskWhileItsMoveToAnotherListIsSentSendsBoth() async throws {
        let state = await makeOfflineState()
        await state.moveTask(try XCTUnwrap(liveTask("t2", in: state)), toList: "list2")
        await goOnlineAndPause(beforeWrite: 1)

        await state.selectList("list2")
        try await rename("t2", to: "Call Sam at work", in: state)
        await finishSync(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["move t2 to list2", "update t2 Call Sam at work"])
        let server = await api.serverTasks(in: "list2")
        XCTAssertEqual(server.first { $0.id == "t2" }?.title, "Call Sam at work")
        XCTAssertEqual(state.pendingEditConflicts, [])
    }

    // MARK: - After the last edit is sent (second #30 review)

    /// Opened on the saved tasks with one rename queued, now sent; the lists
    /// are being fetched again. Changes to the saved tasks still queue.
    private func launchAndPauseInTheFinalReload() async throws -> AppState {
        cacheStore.snapshot = TaskCacheSnapshot(
            accountEmail: nil,
            savedAt: Date(),
            taskLists: await api.serverLists(),
            tasksByListID: ["list1": await api.serverTasks(in: "list1")]
        )
        await api.setOffline(true)
        monitor.send(false)
        let state = makeState()
        try await rename("t2", to: "Call Sam today", in: state)
        await api.pauseFetch(ofList: nil)
        await api.setOffline(false)
        monitor.send(true)
        await waitUntil { [api] in await api!.isPaused }
        XCTAssertEqual(state.pendingEditCount, 0)
        return state
    }

    func testAnEditMadeDuringTheFinalReloadIsSent() async throws {
        let state = try await launchAndPauseInTheFinalReload()

        try await rename("t3", to: "Book flights to Lyon", in: state)
        XCTAssertEqual(state.pendingEditCount, 1)
        await finishSync(state)

        let server = await api.serverTasks(in: "list1").first { $0.id == "t3" }
        XCTAssertEqual(server?.title, "Book flights to Lyon")
        XCTAssertEqual(state.pendingEditCount, 0)
        XCTAssertEqual(state.pendingEditConflicts, [])
    }

    func testAListCreatedDuringTheFinalReloadStaysOnScreen() async throws {
        let state = try await launchAndPauseInTheFinalReload()
        try await rename("t3", to: "Book flights to Lyon", in: state)
        let created = await state.createTaskList(title: "Groceries")
        XCTAssertEqual(state.selectedListId, created?.id)

        await api.pause(beforeWrite: 3)
        await api.resume()
        await waitUntil { [api] in await api!.isPaused }
        XCTAssertTrue(state.taskLists.contains { $0.title == "Groceries" }, "not hidden by the older answer")
        XCTAssertEqual(state.selectedListId, created?.id)
        await finishSync(state)

        XCTAssertEqual(state.selectedListId, "srv-list-1")
        XCTAssertEqual(state.taskLists.filter { $0.title == "Groceries" }.map(\.id), ["srv-list-1"])
        XCTAssertEqual(state.pendingEditCount, 0)
    }

    // The menu-bar count fetches the lists one by one; an edit queued
    // meanwhile must not be hidden by a list fetched after it.
    func testACountSweepDoesNotHideAnEditQueuedHalfway() async throws {
        api = ServerTasksAPI(
            taskLists: [Self.list("list1", "Inbox"), Self.list("list2", "Work"), Self.list("list3", "Home")],
            tasksByListID: ["list1": [Self.task("t1", "Buy milk")], "list2": [], "list3": [Self.task("h1", "Clean")]]
        )
        let state = makeState()
        await state.loadTaskLists()
        await api.pauseFetch(ofList: "list2")
        state.menuBarCounterMode = .openTasks
        await waitUntil { [api] in await api!.isPaused }

        monitor.send(false)
        await state.moveTask(try XCTUnwrap(liveTask("t1", in: state)), toList: "list3")
        await api.resume()
        await waitUntil { await MainActor.run { !state.isMenuBarCountSweepInFlight } }

        XCTAssertTrue(state.cachedTasks(forListID: "list3")?.contains { $0.id == "t1" } == true)
        state.menuBarCounterMode = .off
    }
}
