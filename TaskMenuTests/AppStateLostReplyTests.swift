import XCTest
@testable import TaskMenu

/// Google applied a queued edit but its reply never arrived: a timeout,
/// Wi-Fi dropping, or the app quitting mid-request (#30 review, case 7).
/// The retry must not create a task or list twice, nor report the edit as a
/// conflict with itself.
@MainActor
final class AppStateLostReplyTests: OfflineEditTestCase {
    private func createOffline(_ title: String, in state: AppState) async throws -> TaskItem {
        let createdResult = await state.addTask(title: title)
        return try XCTUnwrap(createdResult)
    }

    /// The first sync loses a reply and stops as offline; the second retries.
    private func goOnlineTwice(_ state: AppState) async {
        await goOnline(state)
        await goOnline(state)
    }

    private func assertNoConflicts(_ state: AppState, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(state.pendingEditConflicts.map(\.reason), [], file: file, line: line)
        XCTAssertEqual(state.pendingEditCount, 0, file: file, line: line)
    }

    func testACreateWhoseReplyWasLostIsNotCreatedTwice() async throws {
        let state = await makeOfflineState()
        _ = try await createOffline("Water plants", in: state)
        await api.loseReply(startingWith: "create list1 Water plants")

        await goOnlineTwice(state)

        let server = await api.serverTasks(in: "list1")
        XCTAssertEqual(server.filter { $0.title == "Water plants" }.map(\.id), ["srv-1"])
        XCTAssertEqual(state.tasks.filter { $0.title == "Water plants" }.map(\.id), ["srv-1"])
        assertNoConflicts(state)
    }

    func testACreateInFlightWhenTheAppQuitIsNotCreatedTwiceAfterRelaunch() async throws {
        let state = await makeOfflineState()
        _ = try await createOffline("Water plants", in: state)
        await api.loseReply(startingWith: "create list1 Water plants", hanging: true)
        await api.setOffline(false)
        monitor.send(true)
        await waitUntil { await self.api.isPaused }

        // The app quits with the request in flight; the next launch reads
        // the saved queue and sends it again.
        let relaunched = makeState()
        await relaunched.waitForPendingEditSync()

        let server = await api.serverTasks(in: "list1")
        XCTAssertEqual(server.filter { $0.title == "Water plants" }.map(\.id), ["srv-1"])
        XCTAssertEqual(relaunched.tasks.filter { $0.title == "Water plants" }.map(\.id), ["srv-1"])
        XCTAssertEqual(relaunched.pendingEditConflicts.map(\.reason), [])

        await api.resume()
        await state.waitForPendingEditSync()
    }

    // Similar: the new task edited offline while its create waits for a retry.
    func testEditingANewTaskWhoseCreateReplyWasLostDoesNotCreateItTwice() async throws {
        let state = await makeOfflineState()
        _ = try await createOffline("Water plants", in: state)
        await api.loseReply(startingWith: "create list1 Water plants")
        await goOnline(state)
        await api.setOffline(true)
        monitor.send(false)

        var copy = try XCTUnwrap(state.tasks.first { $0.title == "Water plants" })
        copy.title = "Water the plants"
        await state.updateTask(copy)
        await goOnline(state)

        let server = await api.serverTasks(in: "list1")
        XCTAssertEqual(server.filter { $0.title.hasPrefix("Water") }.map(\.title), ["Water the plants"])
        assertNoConflicts(state)
    }

    // Similar: a new task completed offline.
    func testACompletedNewTaskWhoseCreateReplyWasLostIsCreatedOnceAndCompleted() async throws {
        let state = await makeOfflineState()
        let created = try await createOffline("Water plants", in: state)
        await state.toggleTask(created)
        await api.loseReply(startingWith: "create list1 Water plants")

        await goOnlineTwice(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["create list1 Water plants", "update srv-1 Water plants completed"])
        let server = await api.serverTasks(in: "list1")
        XCTAssertEqual(server.filter { $0.title == "Water plants" }.map(\.isCompleted), [true])
        assertNoConflicts(state)
    }

    // Similar: the create never reached Google, and a task with the same
    // title was already there. The retry creates it.
    func testARetriedCreateThatNeverReachedGoogleIsCreated() async throws {
        let state = await makeOfflineState()
        _ = try await createOffline("Call Sam", in: state)
        await api.failWrite(
            startingWith: "create list1 Call Sam",
            with: APIError.networkError(URLError(.networkConnectionLost))
        )

        await goOnlineTwice(state)

        let server = await api.serverTasks(in: "list1")
        XCTAssertEqual(Set(server.filter { $0.title == "Call Sam" }.map(\.id)), ["t2", "srv-1"])
        assertNoConflicts(state)
    }

    func testAListCreateWhoseReplyWasLostIsNotCreatedTwice() async throws {
        let state = await makeOfflineState()
        _ = await state.createTaskList(title: "Groceries")
        _ = try await createOffline("Eggs", in: state)
        await api.loseReply(startingWith: "createList Groceries")

        await goOnlineTwice(state)

        let lists = await api.serverLists()
        XCTAssertEqual(lists.filter { $0.title == "Groceries" }.map(\.id), ["srv-list-1"])
        let writes = await api.writes
        XCTAssertEqual(writes, ["createList Groceries", "create srv-list-1 Eggs"])
        assertNoConflicts(state)
    }

    func testAnEditWhoseReplyWasLostIsNotAConflictWithItself() async throws {
        let state = await makeOfflineState()
        var task = try XCTUnwrap(liveTask("t2", in: state))
        task.title = "Call Sam today"
        await state.updateTask(task)
        await api.loseReply(startingWith: "update t2")

        await goOnlineTwice(state)

        let server = await api.serverTasks(in: "list1").first { $0.id == "t2" }
        XCTAssertEqual(server?.title, "Call Sam today")
        assertNoConflicts(state)
    }

    func testAMoveToAnotherListWhoseReplyWasLostIsNotAConflict() async throws {
        let state = await makeOfflineState()
        await state.moveTask(try XCTUnwrap(liveTask("t2", in: state)), toList: "list2")
        await api.loseReply(startingWith: "move t2")

        await goOnlineTwice(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["move t2 to list2"])
        let list2 = await api.serverTasks(in: "list2")
        XCTAssertTrue(list2.contains { $0.id == "t2" })
        assertNoConflicts(state)
    }

    // MARK: - Requests sent directly, while online (second #30 review)

    private func makeOnlineState() async -> AppState {
        let state = makeState()
        await state.loadTaskLists()
        await state.selectList("list2")
        await state.selectList("list1")
        return state
    }

    func testATaskAddedOnlineWhoseReplyWasLostIsNotCreatedTwice() async throws {
        let state = await makeOnlineState()
        await api.loseReply(startingWith: "create list1 Water plants")
        _ = await state.addTask(title: "Water plants")

        await goOnline(state)

        let server = await api.serverTasks(in: "list1")
        XCTAssertEqual(server.filter { $0.title == "Water plants" }.map(\.id), ["srv-1"])
        assertNoConflicts(state)
    }

    func testASubtaskAddedOnlineWhoseReplyWasLostIsNotCreatedTwice() async throws {
        let state = await makeOnlineState()
        await api.loseReply(startingWith: "create list1 Oat milk")
        _ = await state.addSubtask(title: "Oat milk", parentId: "t1")

        await goOnline(state)

        let server = await api.serverTasks(in: "list1")
        XCTAssertEqual(server.filter { $0.title == "Oat milk" }.map(\.id), ["srv-1"])
        XCTAssertEqual(server.first { $0.id == "srv-1" }?.parent, "t1")
        assertNoConflicts(state)
    }

    func testAListAddedOnlineWhoseReplyWasLostIsNotCreatedTwice() async throws {
        let state = await makeOnlineState()
        await api.loseReply(startingWith: "createList Groceries")
        _ = await state.createTaskList(title: "Groceries")

        await goOnline(state)

        let lists = await api.serverLists()
        XCTAssertEqual(lists.filter { $0.title == "Groceries" }.map(\.id), ["srv-list-1"])
        assertNoConflicts(state)
    }

    func testUncompletingATaskWhoseCompletionLostItsReplyReopensItOnGoogle() async throws {
        let state = await makeOnlineState()
        await api.loseReply(startingWith: "update t2")
        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))
        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))

        await goOnline(state)

        let server = await api.serverTasks(in: "list1").first { $0.id == "t2" }
        XCTAssertEqual(server?.isCompleted, false)
        XCTAssertEqual(liveTask("t2", in: state)?.isCompleted, false)
        assertNoConflicts(state)
    }

    // The same, with the reply lost while the queue was being sent.
    func testUncompletingATaskWhoseQueuedCompletionLostItsReplyReopensItOnGoogle() async throws {
        let state = await makeOfflineState()
        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))
        await api.loseReply(startingWith: "update t2")
        await goOnline(state)
        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))

        await goOnline(state)

        let server = await api.serverTasks(in: "list1").first { $0.id == "t2" }
        XCTAssertEqual(server?.isCompleted, false)
        assertNoConflicts(state)
    }

    func testRenamingATaskWhoseRenameLostItsReplyIsNotAConflict() async throws {
        let state = await makeOnlineState()
        await api.loseReply(startingWith: "update t2")
        for title in ["First", "Second"] {
            var task = try XCTUnwrap(liveTask("t2", in: state))
            task.title = title
            await state.updateTask(task)
        }

        await goOnline(state)

        let server = await api.serverTasks(in: "list1").first { $0.id == "t2" }
        XCTAssertEqual(server?.title, "Second")
        assertNoConflicts(state)
    }

    func testDeletingATaskWhoseMoveToAnotherListLostItsReplyDeletesIt() async throws {
        let state = await makeOnlineState()
        await api.loseReply(startingWith: "move t2")
        await state.moveTask(try XCTUnwrap(liveTask("t2", in: state)), toList: "list2")
        await state.selectList("list2")
        await state.deleteTask(try XCTUnwrap(liveTask("t2", in: state)))

        await goOnline(state)

        let left = await api.serverTasks(in: "list1") + api.serverTasks(in: "list2")
        XCTAssertFalse(left.contains { $0.id == "t2" })
        assertNoConflicts(state)
    }
}
