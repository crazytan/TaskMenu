import XCTest
@testable import TaskMenu

/// Deleting a list while a change that uses it has not reached Google
/// (second #30 review): a task already moved out of it on screen is still in
/// it there, and would be deleted with it.
@MainActor
final class AppStateListDeletionWithQueueTests: OfflineEditTestCase {
    private let busy = APIError.serverError(503, "Backend error")

    /// Both lists fetched, "Write report" moved from Work to Inbox, and
    /// Google answering the move with a 503: it stays queued, online.
    private func makeStateWithAMoveOutOfWorkQueued() async throws -> AppState {
        let state = makeState()
        await state.loadTaskLists()
        await state.selectList("list2")
        await api.setOffline(true)
        monitor.send(false)
        await state.moveTask(try XCTUnwrap(liveTask("w1", in: state)), toList: "list1")
        await api.failWrite(startingWith: "move w1", with: busy)
        await goOnline(state)
        XCTAssertEqual(state.pendingEditCount, 1)
        return state
    }

    func testDeletingAListSendsAMoveOutOfItFirst() async throws {
        let state = try await makeStateWithAMoveOutOfWorkQueued()

        let summary = await state.deletionSummary(forList: "list2")
        let deleted = await state.deleteTaskList("list2")

        XCTAssertEqual(summary?.taskCount, 0)
        XCTAssertTrue(deleted)
        let writes = await api.writes
        XCTAssertEqual(writes, ["move w1 to list1", "deleteList list2"])
        let inbox = await api.serverTasks(in: "list1")
        XCTAssertTrue(inbox.contains { $0.id == "w1" })
    }

    func testAListIsNotDeletedWhileAMoveOutOfItCannotBeSent() async throws {
        let state = try await makeStateWithAMoveOutOfWorkQueued()
        await api.failWrite(startingWith: "move w1", with: busy)

        let deleted = await state.deleteTaskList("list2")

        XCTAssertFalse(deleted)
        XCTAssertNotNil(state.errorMessage)
        XCTAssertTrue(state.taskLists.contains { $0.id == "list2" })
        let work = await api.serverTasks(in: "list2")
        XCTAssertEqual(work.map(\.id), ["w1"])
    }

    func testTheDeleteQuestionIsNotAskedWhileAMoveOutOfTheListCannotBeSent() async throws {
        let state = try await makeStateWithAMoveOutOfWorkQueued()
        await api.failWrite(startingWith: "move w1", with: busy)

        let summary = await state.deletionSummary(forList: "list2")

        XCTAssertNil(summary)
        XCTAssertNotNil(state.errorMessage)
    }

    // The same while the move's own request has no answer yet.
    func testAListIsNotDeletedWhileAMoveOutOfItIsBeingSent() async throws {
        let state = makeState()
        await state.loadTaskLists()
        await state.selectList("list2")
        await api.pause(beforeWrite: 1)
        let task = try XCTUnwrap(liveTask("w1", in: state))
        let move = Task { await state.moveTask(task, toList: "list1") }
        await waitUntil { [api] in await api!.isPaused }

        let deleted = await state.deleteTaskList("list2")
        await api.resume()
        await move.value

        XCTAssertFalse(deleted)
        let inbox = await api.serverTasks(in: "list1")
        XCTAssertTrue(inbox.contains { $0.id == "w1" })
    }
}
