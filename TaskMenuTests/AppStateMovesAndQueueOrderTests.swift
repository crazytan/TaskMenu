import XCTest
@testable import TaskMenu

/// Moves (drags and Move commands, sent one at a time through
/// `queuedMoves`) and the offline edit queue together (#30 review, "Also"):
/// Google gets them in the order they were made, reordering in reversed
/// My order sends the right place, and an online move's new `updated` stamp
/// does not turn the next offline edit into a false conflict.
@MainActor
final class AppStateMovesAndQueueOrderTests: OfflineEditTestCase {
    private func rename(_ id: String, to title: String, in state: AppState) async throws {
        var task = try XCTUnwrap(liveTask(id, in: state))
        task.title = title
        await state.updateTask(task)
    }

    private func dragToTop(_ id: String, in state: AppState) async throws {
        await state.moveTask(try XCTUnwrap(liveTask(id, in: state)), toParent: nil, after: nil)
    }

    private func assertNoConflicts(_ state: AppState, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(state.pendingEditConflicts.map(\.reason), [], file: file, line: line)
        XCTAssertEqual(state.pendingEditCount, 0, file: file, line: line)
    }

    func testAMoveThatFailsOfflineIsSentBeforeAnEditMadeWhileItWasInFlight() async throws {
        let state = makeState()
        await state.loadTaskLists()
        await api.pause(beforeWrite: 1)
        let move = Task { try await self.dragToTop("t3", in: state) }
        await waitUntil { await self.api.isPaused }
        await api.setOffline(true)

        try await rename("t2", to: "Call Sam today", in: state)
        await api.resume()
        try await move.value
        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["move t3", "update t2 Call Sam today"])
        XCTAssertEqual(state.rootTasks.map(\.id), ["t3", "t1", "t2"])
        assertNoConflicts(state)
    }

    func testMovesMadeWhileEditsWaitJoinTheQueueInOrder() async throws {
        let state = await makeOfflineState()
        try await rename("t2", to: "Call Sam today", in: state)
        try await dragToTop("t3", in: state)
        try await rename("t1", to: "Buy oat milk", in: state)

        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["update t2 Call Sam today", "move t3", "update t1 Buy oat milk"])
        assertNoConflicts(state)
    }

    func testAMoveCommandBurstStillOpenWhenTheSyncStartsJoinsTheQueue() async throws {
        let state = await makeOfflineState()
        state.moveCommandSyncDelay = .seconds(60)
        try await rename("t2", to: "Call Sam today", in: state)
        await state.moveTask(try XCTUnwrap(liveTask("t3", in: state)), by: .up)

        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["update t2 Call Sam today", "move t3 after t1"])
        XCTAssertEqual(state.rootTasks.map(\.id), ["t1", "t3", "t2"])
        assertNoConflicts(state)
    }

    func testReorderingInReversedMyOrderOfflineSendsTheRightPlace() async throws {
        let state = await makeOfflineState()
        state.setSortReversed(true)
        XCTAssertEqual(state.rootTasks.map(\.id), ["t3", "t2", "t1"])
        // On screen t3, t1, t2 afterwards: Google's order t2, t1, t3.
        await state.moveTask(try XCTUnwrap(liveTask("t1", in: state)), by: .up)
        await state.flushPendingMoves()
        XCTAssertEqual(state.rootTasks.map(\.id), ["t3", "t1", "t2"])

        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["move t1 after t2"])
        XCTAssertEqual(state.rootTasks.map(\.id), ["t3", "t1", "t2"])
        assertNoConflicts(state)
    }

    func testReorderingInReversedMyOrderOnlineSendsTheRightPlace() async throws {
        let state = makeState()
        await state.loadTaskLists()
        state.setSortReversed(true)

        await state.moveTask(try XCTUnwrap(liveTask("t3", in: state)), by: .down)
        await state.flushPendingMoves()

        // On screen t3, t2, t1 becomes t2, t3, t1: Google's order t1, t3, t2.
        let writes = await api.writes
        XCTAssertEqual(writes, ["move t3 after t1"])
        XCTAssertEqual(state.rootTasks.map(\.id), ["t2", "t3", "t1"])
    }

    // Google may give a moved task a new `updated` stamp: an online move
    // whose reply is ignored would leave the local copy behind, and the next
    // offline edit of the task would look like a change made elsewhere.
    func testAnOfflineEditAfterAnOnlineMoveIsNotAConflictWhenTheMoveChangesTheStamp() async throws {
        await api.setStampsMoves(true)
        let state = makeState()
        await state.loadTaskLists()
        try await dragToTop("t3", in: state)
        await api.setOffline(true)
        monitor.send(false)

        try await rename("t3", to: "Book flights to Lyon", in: state)
        await goOnline(state)

        let server = await api.serverTasks(in: "list1").first { $0.id == "t3" }
        XCTAssertEqual(server?.title, "Book flights to Lyon")
        assertNoConflicts(state)
    }

    func testAnOfflineEditAfterAnOnlineMoveToAnotherListIsNotAConflictWhenTheMoveChangesTheStamp() async throws {
        await api.setStampsMoves(true)
        let state = makeState()
        await state.loadTaskLists()
        await state.moveTask(try XCTUnwrap(liveTask("t2", in: state)), toList: "list2")
        await state.selectList("list2")
        await api.setOffline(true)
        monitor.send(false)

        try await rename("t2", to: "Call Sam today", in: state)
        await goOnline(state)

        let server = await api.serverTasks(in: "list2").first { $0.id == "t2" }
        XCTAssertEqual(server?.title, "Call Sam today")
        assertNoConflicts(state)
    }
}
