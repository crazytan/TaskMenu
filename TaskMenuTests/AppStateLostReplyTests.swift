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

    // MARK: - Telling the new task from others with its title

    /// A refresh while the reply hangs already shows the new task.
    func testATaskAFetchShowedBeforeItsReplyWasLostIsNotCreatedTwice() async throws {
        let state = await makeOnlineState()
        await api.loseReply(startingWith: "create list1 Water plants", hanging: true)
        let adding = Task { await state.addTask(title: "Water plants") }
        await waitUntil { [api] in await api!.isPaused }
        await state.refreshTasks()
        XCTAssertNotNil(liveTask("srv-1", in: state))

        await api.resume()
        let added = await adding.value
        XCTAssertEqual(added?.id, "srv-1")
        XCTAssertEqual(state.pendingEditCount, 0, "Google has it: nothing left to send")
        XCTAssertEqual(state.tasks.filter { $0.title == "Water plants" }.count, 1)
        await goOnline(state)

        let server = await api.serverTasks(in: "list1")
        XCTAssertEqual(server.filter { $0.title == "Water plants" }.map(\.id), ["srv-1"])
    }

    func testAListAFetchShowedBeforeItsReplyWasLostIsNotCreatedTwice() async throws {
        let state = await makeOnlineState()
        await api.loseReply(startingWith: "createList Groceries", hanging: true)
        let adding = Task { await state.createTaskList(title: "Groceries") }
        await waitUntil { [api] in await api!.isPaused }
        await state.loadTaskLists()

        await api.resume()
        let added = await adding.value
        XCTAssertEqual(added?.id, "srv-list-1")
        await goOnline(state)

        let lists = await api.serverLists()
        XCTAssertEqual(lists.filter { $0.title == "Groceries" }.count, 1)
        XCTAssertEqual(state.taskLists.filter { $0.title == "Groceries" }.count, 1)
        XCTAssertEqual(state.selectedListId, "srv-list-1")
    }

    /// The session ends on the retry, so the tasks known here are forgotten.
    /// The old task with the same title is not the new one.
    func testAnOldTaskWithTheSameTitleIsNotTakenForTheNewOne() async throws {
        var old = Self.task("old", "Buy milk", position: 3)
        old.isCompleted = true
        for (firstError, secondError) in [
            (APIError.unauthorized, nil),
            (APIError.networkError(URLError(.networkConnectionLost)), APIError.unauthorized),
        ] as [(APIError, APIError?)] {
            try await tearDown()
            try await setUp()
            api = ServerTasksAPI(
                taskLists: [Self.list("list1", "Inbox")],
                tasksByListID: ["list1": [Self.task("t2", "Call Sam", position: 1), old]]
            )
            let me = GoogleAccountProfile(email: "me@example.com")
            try keychain.save(key: Constants.Keychain.accountProfileKey, data: JSONEncoder().encode(me))
            let state = await makeOfflineState()
            _ = try await createOffline("Buy milk", in: state)
            await api.failWrite(startingWith: "create list1 Buy milk", with: firstError)
            await goOnline(state)
            if let secondError {
                await api.failWrite(startingWith: "create list1 Buy milk", with: secondError)
                await goOnline(state)
            }
            XCTAssertFalse(state.isSignedIn)

            signIn()
            await state.completeSignIn(profile: me)
            await state.waitForPendingEditSync()

            let server = await api.serverTasks(in: "list1").filter { $0.title == "Buy milk" }
            XCTAssertEqual(server.count, 2, "\(firstError)")
            XCTAssertEqual(server.first { $0.id == "old" }?.isCompleted, true, "\(firstError)")
            XCTAssertEqual(state.pendingEditCount, 0)
        }
    }

    /// The first of two new tasks with one title got its reply, the second
    /// never reached Google; the app quits in between.
    func testTheFirstOfTwoTasksWithOneTitleIsNotTakenForTheSecond() async throws {
        let state = await makeOfflineState()
        _ = try await createOffline("Eggs", in: state)
        _ = try await createOffline("Eggs", in: state)
        await api.pause(beforeWrite: 2)
        await api.setOffline(false)
        monitor.send(true)
        await waitUntil { [api] in await api!.isPaused }
        await api.setOffline(true)
        await api.resume()
        await state.waitForPendingEditSync()
        XCTAssertEqual(state.pendingEditCount, 1)

        await api.setOffline(false)
        let relaunched = makeState()
        await relaunched.syncPendingEdits()

        let server = await api.serverTasks(in: "list1")
        XCTAssertEqual(server.filter { $0.title == "Eggs" }.count, 2)
    }

    /// Google's list was not read yet, so an older task with that title may
    /// be there: it is read before the new one is sent.
    func testATaskAddedBeforeItsListWasFetchedIsNotTakenForAnOlderOne() async throws {
        let state = makeState()
        await state.loadTaskLists()
        await api.pauseFetch(ofList: "list2")
        let selecting = Task { await state.selectList("list2") }
        await waitUntil { [api] in await api!.isPaused }
        await api.failWrite(
            startingWith: "create list2 Write report",
            with: APIError.networkError(URLError(.networkConnectionLost))
        )
        _ = await state.addTask(title: "Write report")
        await state.waitForPendingEditSync()
        await api.resume()
        await selecting.value
        await goOnline(state)

        let server = await api.serverTasks(in: "list2")
        XCTAssertEqual(server.filter { $0.title == "Write report" }.count, 2)
        XCTAssertEqual(state.tasks.filter { $0.title == "Write report" }.count, 2)
    }
}
