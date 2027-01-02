import XCTest
@testable import TaskMenu

/// Completing, deleting and moving several tasks at once: shown at once, then
/// sent to Google one after the other through the edit queue, online too.
@MainActor
final class AppStateSeveralTasksTests: OfflineEditTestCase {
    private func makeOnlineState() async -> AppState {
        let state = makeState()
        await state.loadTaskLists()
        return state
    }

    private func tasks(_ ids: [String], in state: AppState) -> [TaskItem] {
        ids.compactMap { liveTask($0, in: state) }
    }

    func testCompletingShowsAtOnceAndReachesGoogleInOrder() async throws {
        let state = await makeOnlineState()
        await api.pause(beforeWrite: 1)
        await state.setTasksCompleted(true, tasks(["t1", "t3"], in: state))

        XCTAssertEqual(state.tasks.filter(\.isCompleted).map(\.id).sorted(), ["t1", "t1a", "t3"])
        await waitUntil { await self.api.isPaused }
        await api.resume()
        await state.waitForPendingEditSync()

        let server = await api.serverTasks(in: "list1")
        XCTAssertEqual(server.filter(\.isCompleted).map(\.id).sorted(), ["t1", "t1a", "t3"])
        let written = await api.writes.map { $0.split(separator: " ")[1] }
        XCTAssertEqual(written, ["t1", "t1a", "t3"])
        XCTAssertEqual(state.pendingEditCount, 0)
    }

    func testTasksAlreadyDoneAreLeftAlone() async throws {
        let state = await makeOnlineState()
        await state.setTasksCompleted(true, tasks(["t2"], in: state))
        await state.waitForPendingEditSync()
        await state.setTasksCompleted(true, tasks(["t2", "t3"], in: state))
        await state.waitForPendingEditSync()
        let writes = await api.writes
        XCTAssertEqual(writes.count, 2)
    }

    func testAParentAndItsSubtaskAreDeletedOnce() async throws {
        let state = await makeOnlineState()
        await state.deleteTasks(tasks(["t1", "t1a", "t3"], in: state))
        XCTAssertEqual(state.tasks.map(\.id), ["t2"])
        await state.waitForPendingEditSync()
        let writes = await api.writes
        XCTAssertEqual(writes, ["delete t1", "delete t3"])
    }

    func testMovedTasksKeepTheirOrderAndSubtasks() async throws {
        let state = await makeOnlineState()
        await state.moveTasks(tasks(["t1", "t2", "t3"], in: state), toList: "list2")
        XCTAssertEqual(state.tasks, [])
        await state.waitForPendingEditSync()

        await state.selectList("list2")
        XCTAssertEqual(state.rootTasks.map(\.id), ["t1", "t2", "t3", "w1"])
        XCTAssertEqual(state.subtasks(of: "t1").map(\.id), ["t1a"])
        let left = await api.serverTasks(in: "list1")
        XCTAssertEqual(left, [])
    }

    func testASubtaskSelectedOnItsOwnStays() async throws {
        let state = await makeOnlineState()
        await state.moveTasks(tasks(["t1a", "t2"], in: state), toList: "list2")
        await state.waitForPendingEditSync()
        XCTAssertEqual(state.tasks.map(\.id), ["t1", "t1a", "t3"])
        let writes = await api.writes
        XCTAssertEqual(writes, ["move t2 to list2"])
    }

    /// One request per task would stop at the first that no longer finds its
    /// list on screen.
    func testSwitchingListsMidwayLosesNothing() async throws {
        let state = await makeOnlineState()
        await api.pause(beforeWrite: 2)
        await state.deleteTasks(tasks(["t2", "t3"], in: state))
        await waitUntil { await self.api.isPaused }
        let switching = Task { await state.selectList("list2") }
        await Task.yield()
        await api.resume()
        await switching.value
        await state.waitForPendingEditSync()
        let left = await api.serverTasks(in: "list1").map(\.id)
        XCTAssertEqual(left, ["t1", "t1a"])
    }

    func testOfflineTheyWaitForTheConnection() async throws {
        let state = await makeOfflineState()
        await state.setTasksCompleted(true, tasks(["t2", "t3"], in: state))
        var writes = await api.writes
        XCTAssertEqual(writes, [])
        XCTAssertEqual(state.tasks.filter(\.isCompleted).map(\.id).sorted(), ["t2", "t3"])

        await goOnline(state)
        writes = await api.writes
        XCTAssertEqual(writes.count, 2)
    }
}
