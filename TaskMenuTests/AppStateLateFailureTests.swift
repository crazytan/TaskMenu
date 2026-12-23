import XCTest
@testable import TaskMenu

/// A request sent directly stalls, the user changes the same task again, and
/// only then does the first request answer or fail (second #30 review). The
/// newer change must win, and neither may undo what the other did not touch.
@MainActor
final class AppStateLateFailureTests: OfflineEditTestCase {
    private let lost = APIError.networkError(URLError(.networkConnectionLost))

    private func makeOnlineState() async -> AppState {
        let state = makeState()
        await state.loadTaskLists()
        await state.selectList("list2")
        await state.selectList("list1")
        return state
    }

    private func rename(_ id: String, to title: String, in state: AppState) async throws {
        var task = try XCTUnwrap(liveTask(id, in: state))
        task.title = title
        await state.updateTask(task)
    }

    /// Starts `edit` and returns once its request is stalled at Google.
    private func stall(_ edit: @escaping @MainActor () async throws -> Void) async -> Task<Void, Error> {
        await api.pause(beforeWrite: 1)
        let request = Task { try await edit() }
        await waitUntil { [api] in await api!.isPaused }
        return request
    }

    private func assertNoConflicts(_ state: AppState, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(state.pendingEditConflicts.map(\.reason), [], file: file, line: line)
        XCTAssertEqual(state.pendingEditCount, 0, file: file, line: line)
    }

    func testALateFailureDoesNotOverwriteANewerQueuedEdit() async throws {
        let state = await makeOnlineState()
        let older = await stall { try await self.rename("t2", to: "Older", in: state) }
        await api.setOffline(true)
        monitor.send(false)
        try await rename("t2", to: "Newer", in: state)

        await api.resume()
        try await older.value
        XCTAssertEqual(liveTask("t2", in: state)?.title, "Newer")
        await goOnline(state)

        let server = await api.serverTasks(in: "list1").first { $0.id == "t2" }
        XCTAssertEqual(server?.title, "Newer")
        XCTAssertEqual(liveTask("t2", in: state)?.title, "Newer")
        assertNoConflicts(state)
    }

    // The connection is back, and the sync starts, before the first fails.
    func testTheSyncWaitsForAnOlderRequestStillUnanswered() async throws {
        let state = await makeOnlineState()
        await api.failWrite(startingWith: "update t2 Older", with: lost)
        let older = await stall { try await self.rename("t2", to: "Older", in: state) }
        monitor.send(false)
        try await rename("t2", to: "Newer", in: state)
        monitor.send(true)
        try await Task.sleep(for: .milliseconds(50))

        await api.resume()
        try await older.value
        await goOnline(state)

        let server = await api.serverTasks(in: "list1").first { $0.id == "t2" }
        XCTAssertEqual(server?.title, "Newer")
        assertNoConflicts(state)
    }

    func testALateFailureKeepsWhatTheNewerEditDidNotTouch() async throws {
        let state = await makeOnlineState()
        let renaming = await stall { try await self.rename("t2", to: "Call Sam today", in: state) }
        await api.setOffline(true)
        monitor.send(false)
        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))

        await api.resume()
        try await renaming.value
        XCTAssertEqual(liveTask("t2", in: state)?.title, "Call Sam today")
        XCTAssertEqual(liveTask("t2", in: state)?.isCompleted, true)
        await goOnline(state)

        let server = await api.serverTasks(in: "list1").first { $0.id == "t2" }
        XCTAssertEqual(server?.title, "Call Sam today")
        XCTAssertEqual(server?.isCompleted, true)
        assertNoConflicts(state)
    }

    // The first request gets through after all.
    func testALateAnswerDoesNotOverwriteANewerQueuedEdit() async throws {
        let state = await makeOnlineState()
        let older = await stall { try await self.rename("t2", to: "Older", in: state) }
        monitor.send(false)
        try await rename("t2", to: "Newer", in: state)

        await api.resume()
        try await older.value
        XCTAssertEqual(liveTask("t2", in: state)?.title, "Newer")
        await goOnline(state)

        let server = await api.serverTasks(in: "list1").first { $0.id == "t2" }
        XCTAssertEqual(server?.title, "Newer")
        assertNoConflicts(state)
    }

    // Two quick clicks while online: the first request fails, the second
    // must still win.
    func testAFailedCompletionDoesNotUndoReopeningTheTask() async throws {
        let state = await makeOnlineState()
        await api.failWrite(startingWith: "update t2 Call Sam completed", with: lost)
        let completing = await stall { await state.toggleTask(try XCTUnwrap(self.liveTask("t2", in: state))) }
        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))

        await api.resume()
        try await completing.value
        await goOnline(state)

        let server = await api.serverTasks(in: "list1").first { $0.id == "t2" }
        XCTAssertEqual(server?.isCompleted, false)
        XCTAssertEqual(liveTask("t2", in: state)?.isCompleted, false)
        assertNoConflicts(state)
    }

    // A move to another list fails late; a subtask was edited there meanwhile.
    func testAMoveThatFailsLateIsSentBeforeAnEditInTheNewList() async throws {
        let state = await makeOnlineState()
        let moving = await stall { await state.moveTask(try XCTUnwrap(self.liveTask("t1", in: state)), toList: "list2") }
        await api.setOffline(true)
        monitor.send(false)
        await state.selectList("list2")
        try await rename("t1a", to: "Oat milk", in: state)

        await api.resume()
        try await moving.value
        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["move t1 to list2", "update t1a Oat milk"])
        assertNoConflicts(state)
    }
}
