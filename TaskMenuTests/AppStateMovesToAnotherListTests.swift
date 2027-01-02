import XCTest
@testable import TaskMenu

/// Offline edits around a move to another list (#30 review, cases 4–6):
/// each edit reaches Google in the list the task is in at that point, and
/// none ends as a false "deleted elsewhere" conflict.
@MainActor
final class AppStateMovesToAnotherListTests: OfflineEditTestCase {
    /// Both lists fetched from Google, then cut off, showing list1.
    private func makeOfflineStateWithBothLists() async -> AppState {
        let state = makeState()
        await state.loadTaskLists()
        await state.selectList("list2")
        await state.selectList("list1")
        await api.setOffline(true)
        monitor.send(false)
        return state
    }

    private func edit(_ id: String, in state: AppState, _ change: (inout TaskItem) -> Void) async throws {
        var task = try XCTUnwrap(liveTask(id, in: state))
        change(&task)
        await state.updateTask(task)
    }

    private func assertNoConflicts(_ state: AppState, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(state.pendingEditConflicts.map(\.reason), [], file: file, line: line)
        XCTAssertEqual(state.pendingEditCount, 0, file: file, line: line)
    }

    // Case 4: move offline, then delete it in the new list.
    func testDeletingATaskMovedToAnotherListDeletesIt() async throws {
        let state = await makeOfflineStateWithBothLists()
        await state.moveTask(try XCTUnwrap(liveTask("t2", in: state)), toList: "list2")
        await state.selectList("list2")

        await state.deleteTask(try XCTUnwrap(liveTask("t2", in: state)))
        await goOnline(state)

        let list1 = await api.serverTasks(in: "list1")
        let list2 = await api.serverTasks(in: "list2")
        XCTAssertFalse(list1.contains { $0.id == "t2" })
        XCTAssertFalse(list2.contains { $0.id == "t2" })
        XCTAssertNil(state.cachedTasks(forListID: "list1")?.first { $0.id == "t2" })
        assertNoConflicts(state)
    }

    // Case 5: edit, move to another list, edit again.
    func testEditingATaskAgainAfterMovingItToAnotherListSendsBothEdits() async throws {
        let state = await makeOfflineStateWithBothLists()
        try await edit("t2", in: state) { $0.title = "Call Sam today" }
        await state.moveTask(try XCTUnwrap(liveTask("t2", in: state)), toList: "list2")
        await state.selectList("list2")

        try await edit("t2", in: state) { $0.notes = "About the trip" }
        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["update t2 Call Sam today", "move t2 to list2", "update t2 Call Sam today"])
        let server = await api.serverTasks(in: "list2").first { $0.id == "t2" }
        XCTAssertEqual(server?.title, "Call Sam today")
        XCTAssertEqual(server?.notes, "About the trip")
        assertNoConflicts(state)
    }

    // Case 6: an edit in list B, a parent moved into B, then its subtask edited.
    func testEditingASubtaskOfATaskMovedIntoAListAlreadyCheckedIsSent() async throws {
        let state = await makeOfflineStateWithBothLists()
        await state.selectList("list2")
        try await edit("w1", in: state) { $0.title = "Write the report" }
        await state.selectList("list1")
        await state.moveTask(try XCTUnwrap(liveTask("t1", in: state)), toList: "list2")
        await state.selectList("list2")

        try await edit("t1a", in: state) { $0.title = "Oat milk" }
        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["update w1 Write the report", "move t1 to list2", "update t1a Oat milk"])
        let server = await api.serverTasks(in: "list2").first { $0.id == "t1a" }
        XCTAssertEqual(server?.title, "Oat milk")
        assertNoConflicts(state)
    }

    // Similar: deleting that subtask instead of editing it.
    func testDeletingASubtaskOfATaskMovedIntoAListAlreadyCheckedDeletesIt() async throws {
        let state = await makeOfflineStateWithBothLists()
        await state.selectList("list2")
        try await edit("w1", in: state) { $0.title = "Write the report" }
        await state.selectList("list1")
        await state.moveTask(try XCTUnwrap(liveTask("t1", in: state)), toList: "list2")
        await state.selectList("list2")

        await state.deleteTask(try XCTUnwrap(liveTask("t1a", in: state)))
        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["update w1 Write the report", "move t1 to list2", "delete t1a"])
        let list2 = await api.serverTasks(in: "list2")
        XCTAssertFalse(list2.contains { $0.id == "t1a" })
        assertNoConflicts(state)
    }

    // Similar: edited, moved to another list, then deleted there.
    func testDeletingAnEditedTaskMovedToAnotherListDeletesIt() async throws {
        let state = await makeOfflineStateWithBothLists()
        try await edit("t2", in: state) { $0.title = "Call Sam today" }
        await state.moveTask(try XCTUnwrap(liveTask("t2", in: state)), toList: "list2")
        await state.selectList("list2")

        await state.deleteTask(try XCTUnwrap(liveTask("t2", in: state)))
        await goOnline(state)

        let list1 = await api.serverTasks(in: "list1")
        let list2 = await api.serverTasks(in: "list2")
        XCTAssertFalse(list1.contains { $0.id == "t2" })
        XCTAssertFalse(list2.contains { $0.id == "t2" })
        assertNoConflicts(state)
    }

    // Similar: moved to another list and back, then deleted.
    func testDeletingATaskMovedToAnotherListAndBackDeletesIt() async throws {
        let state = await makeOfflineStateWithBothLists()
        await state.moveTask(try XCTUnwrap(liveTask("t2", in: state)), toList: "list2")
        await state.selectList("list2")
        await state.moveTask(try XCTUnwrap(liveTask("t2", in: state)), toList: "list1")
        await state.selectList("list1")

        await state.deleteTask(try XCTUnwrap(liveTask("t2", in: state)))
        await goOnline(state)

        let list1 = await api.serverTasks(in: "list1")
        let list2 = await api.serverTasks(in: "list2")
        XCTAssertFalse(list1.contains { $0.id == "t2" })
        XCTAssertFalse(list2.contains { $0.id == "t2" })
        assertNoConflicts(state)
    }
    // A move to another list gives the moved task and its subtasks a new
    // `updated` on Google (measured 2026-12-22), while the reply carries only
    // the task: a subtask edited afterwards is not a change made elsewhere.
    func testEditingASubtaskAfterItsParentMovedToAnotherListOnlineIsSent() async throws {
        let state = makeState()
        await state.loadTaskLists()
        await state.selectList("list2")
        await state.selectList("list1")
        await state.moveTask(try XCTUnwrap(liveTask("t1", in: state)), toList: "list2")
        await api.setOffline(true)
        monitor.send(false)
        await state.selectList("list2")

        try await edit("t1a", in: state) { $0.title = "Oat milk" }
        await goOnline(state)

        let server = await api.serverTasks(in: "list2").first { $0.id == "t1a" }
        XCTAssertEqual(server?.title, "Oat milk")
        assertNoConflicts(state)
    }

    func testEditingASubtaskAfterItsParentMovedToAnotherListOfflineIsSent() async throws {
        let state = await makeOfflineStateWithBothLists()
        await state.moveTask(try XCTUnwrap(liveTask("t1", in: state)), toList: "list2")
        await state.selectList("list2")

        try await edit("t1a", in: state) { $0.title = "Oat milk" }
        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["move t1 to list2", "update t1a Oat milk"])
        assertNoConflicts(state)
    }

    func testDeletingASubtaskAfterItsParentMovedToAnotherListOnlineDeletesIt() async throws {
        let state = makeState()
        await state.loadTaskLists()
        await state.selectList("list2")
        await state.selectList("list1")
        await state.moveTask(try XCTUnwrap(liveTask("t1", in: state)), toList: "list2")
        await api.setOffline(true)
        monitor.send(false)
        await state.selectList("list2")

        await state.deleteTask(try XCTUnwrap(liveTask("t1a", in: state)))
        await goOnline(state)

        let list2 = await api.serverTasks(in: "list2")
        XCTAssertFalse(list2.contains { $0.id == "t1a" })
        assertNoConflicts(state)
    }

    // The guard: a subtask really changed on another device after the move
    // is still a conflict.
    func testASubtaskChangedElsewhereAfterItsParentMovedIsStillAConflict() async throws {
        let state = makeState()
        await state.loadTaskLists()
        await state.selectList("list2")
        await state.selectList("list1")
        await state.moveTask(try XCTUnwrap(liveTask("t1", in: state)), toList: "list2")
        await api.setOffline(true)
        monitor.send(false)
        await state.selectList("list2")
        await api.editElsewhere("t1a", in: "list2", title: "Skim milk")

        try await edit("t1a", in: state) { $0.notes = "2 litres" }
        await goOnline(state)

        XCTAssertEqual(state.pendingEditConflicts.map(\.reason), [.changedElsewhere])
        let server = await api.serverTasks(in: "list2").first { $0.id == "t1a" }
        XCTAssertEqual(server?.title, "Skim milk")
    }

    // MARK: - Moves of the parent (second #30 review)

    func testEditingASubtaskOnBothSidesOfItsParentsMoveSendsBothEdits() async throws {
        let state = await makeOfflineStateWithBothLists()
        try await edit("t1a", in: state) { $0.title = "Oat milk" }
        await state.moveTask(try XCTUnwrap(liveTask("t1", in: state)), toList: "list2")
        await state.selectList("list2")
        try await edit("t1a", in: state) { $0.title = "Soy milk" }

        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["update t1a Oat milk", "move t1 to list2", "update t1a Soy milk"])
        assertNoConflicts(state)
    }

    func testDeletingAnEditedSubtaskAfterItsParentsMoveDeletesIt() async throws {
        let state = await makeOfflineStateWithBothLists()
        try await edit("t1a", in: state) { $0.title = "Oat milk" }
        await state.moveTask(try XCTUnwrap(liveTask("t1", in: state)), toList: "list2")
        await state.selectList("list2")
        await state.deleteTask(try XCTUnwrap(liveTask("t1a", in: state)))

        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["move t1 to list2", "delete t1a"])
        let list2 = await api.serverTasks(in: "list2")
        XCTAssertEqual(Set(list2.map(\.id)), ["w1", "t1"])
        assertNoConflicts(state)
    }

    // Nested offline under a task that then moves: the delete must find it.
    func testDeletingATaskNestedThenMovedWithItsNewParentDeletesIt() async throws {
        let state = await makeOfflineStateWithBothLists()
        await state.moveTask(try XCTUnwrap(liveTask("t2", in: state)), toParent: "t1", after: nil)
        await state.moveTask(try XCTUnwrap(liveTask("t1", in: state)), toList: "list2")
        await state.selectList("list2")
        await state.deleteTask(try XCTUnwrap(liveTask("t2", in: state)))

        await goOnline(state)

        let left = await api.serverTasks(in: "list1") + api.serverTasks(in: "list2")
        XCTAssertFalse(left.contains { $0.id == "t2" })
        assertNoConflicts(state)
    }

    func testMovingATaskToAnotherListOfflineRemovesItsReminderFromTheOldList() async throws {
        let notifications = TestDueDateNotificationService()
        let state = makeState(notifications: notifications)
        await state.loadTaskLists()
        await state.selectList("list2")
        await state.selectList("list1")
        await api.setOffline(true)
        monitor.send(false)

        await state.moveTask(try XCTUnwrap(liveTask("t1", in: state)), toList: "list2")

        await state.waitForNotificationWork()
        let removed = await notifications.removedTaskIDs
        let fromLists = await notifications.removedListIDs
        XCTAssertEqual(removed.map(Set.init), [["t1", "t1a"]])
        XCTAssertEqual(fromLists, ["list1"])
        let latest = await notifications.latestSyncCall()
        XCTAssertEqual(latest?.list.id, "list2")
        XCTAssertEqual(latest?.tasks.contains { $0.id == "t1" }, true)
    }

    // MARK: - Moving a subtask after its parent's move

    /// t1 with two subtasks moves to list2, then t1a goes behind t1b there.
    private func reorderSubtasksAfterTheirParentsMove() async throws -> AppState {
        api = ServerTasksAPI(
            taskLists: [Self.list("list1", "Inbox"), Self.list("list2", "Work")],
            tasksByListID: [
                "list1": [
                    Self.task("t1", "Buy milk", position: 0),
                    Self.task("t1a", "Whole milk", parent: "t1", position: 0),
                    Self.task("t1b", "Oat milk", parent: "t1", position: 1),
                ],
                "list2": [Self.task("w1", "Write report", position: 0)],
            ]
        )
        let state = makeState()
        await state.loadTaskLists()
        await state.selectList("list2")
        await state.selectList("list1")
        await api.setOffline(true)
        monitor.send(false)
        await state.moveTask(try XCTUnwrap(liveTask("t1", in: state)), toList: "list2")
        await state.selectList("list2")
        await state.waitForPendingEditSync()
        await state.moveTask(try XCTUnwrap(liveTask("t1a", in: state)), toParent: "t1", after: "t1b")
        XCTAssertEqual(state.pendingEditCount, 2)
        return state
    }

    func testReorderingASubtaskAfterItsParentMovedToAnotherListIsSent() async throws {
        let state = try await reorderSubtasksAfterTheirParentsMove()

        await goOnline(state)

        XCTAssertEqual(state.pendingEditConflicts, [])
        let server = await api.serverTasks(in: "list2")
        XCTAssertEqual(
            tasksSortedByGooglePosition(server.filter { $0.parent == "t1" }).map(\.id),
            ["t1b", "t1a"]
        )
    }

    /// The queue holds the subtask under the parent Google has it in, not
    /// the one it is moved to.
    func testMovingASubtaskOutAfterItsParentMovedToAnotherListIsSent() async throws {
        let state = try await reorderSubtasksAfterTheirParentsMove()
        await state.moveTask(try XCTUnwrap(liveTask("t1b", in: state)), toParent: nil, after: nil)

        await goOnline(state)

        XCTAssertEqual(state.pendingEditConflicts, [])
        let server = await api.serverTasks(in: "list2")
        XCTAssertEqual(server.filter { $0.id == "t1b" }.map(\.parent), [nil])
    }

    func testReorderingASubtaskChangedElsewhereAfterItsParentMovedIsStillAConflict() async throws {
        let state = try await reorderSubtasksAfterTheirParentsMove()
        await api.editElsewhere("t1a", in: "list1", title: "Skimmed milk")

        await goOnline(state)

        XCTAssertEqual(state.pendingEditConflicts.map(\.reason), [.changedElsewhere])
        let writes = await api.writes
        XCTAssertEqual(writes, ["move t1 to list2"])
    }
}
