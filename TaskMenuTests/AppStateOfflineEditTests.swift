import XCTest
@testable import TaskMenu

/// Editing while Google cannot be reached: every kind of edit shows on
/// screen at once and is queued instead of failing; the queue is saved,
/// restored, explained in the strip, and cleared on sign-out; demo mode and
/// another account's queue never take part.
@MainActor
final class AppStateOfflineEditTests: OfflineEditTestCase {
    func testCompletingOfflineShowsAtOnceAndQueuesWithoutCallingGoogle() async throws {
        let state = await makeOfflineState()
        let task = try XCTUnwrap(liveTask("t2", in: state))

        await state.toggleTask(task)

        XCTAssertEqual(liveTask("t2", in: state)?.isCompleted, true)
        XCTAssertEqual(state.pendingEditCount, 1)
        XCTAssertTrue(state.isOffline)
        XCTAssertNil(state.errorMessage)
        let writes = await api.writes
        XCTAssertEqual(writes, [])
    }

    func testUncompletingOfflineIsQueued() async throws {
        let state = makeState()
        await state.loadTaskLists()
        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))
        await api.setOffline(true)
        monitor.send(false)

        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))

        XCTAssertEqual(liveTask("t2", in: state)?.isCompleted, false)
        XCTAssertEqual(state.pendingEditCount, 1)
    }

    func testCompletingAParentOfflineAlsoCompletesAndQueuesItsSubtasks() async throws {
        let state = await makeOfflineState()

        await state.toggleTask(try XCTUnwrap(liveTask("t1", in: state)))

        XCTAssertEqual(liveTask("t1", in: state)?.isCompleted, true)
        XCTAssertEqual(liveTask("t1a", in: state)?.isCompleted, true)
        XCTAssertEqual(state.pendingEditCount, 2)
    }

    func testEditingOfflineIsQueued() async throws {
        let state = await makeOfflineState()
        var edited = try XCTUnwrap(liveTask("t2", in: state))
        edited.title = "Call Sam back"
        edited.notes = "About the trip"

        await state.updateTask(edited)

        XCTAssertEqual(liveTask("t2", in: state)?.title, "Call Sam back")
        XCTAssertEqual(liveTask("t2", in: state)?.notes, "About the trip")
        XCTAssertEqual(state.pendingEditCount, 1)
    }

    func testDeletingOfflineIsQueued() async throws {
        let state = await makeOfflineState()

        await state.deleteTask(try XCTUnwrap(liveTask("t1", in: state)))

        XCTAssertNil(liveTask("t1", in: state))
        XCTAssertNil(liveTask("t1a", in: state))
        XCTAssertEqual(state.pendingEditCount, 1)
    }

    func testAddingATaskOfflineShowsItFirstWithATemporaryID() async throws {
        let state = await makeOfflineState()

        let createdResult = await state.addTask(title: "Water plants")

        let created = try XCTUnwrap(createdResult)

        XCTAssertTrue(PendingEditQueue.isTemporaryID(created.id))
        XCTAssertEqual(state.rootTasks.first?.title, "Water plants")
        XCTAssertEqual(state.pendingEditCount, 1)
    }

    func testAddingASubtaskOfflineShowsItUnderItsParent() async throws {
        let state = await makeOfflineState()

        let createdResult = await state.addSubtask(title: "Oat milk", parentId: "t1")

        let created = try XCTUnwrap(createdResult)

        XCTAssertEqual(state.subtasks(of: "t1").first?.id, created.id)
        XCTAssertEqual(state.pendingEditCount, 1)
    }

    func testReorderingOfflineIsQueued() async throws {
        let state = await makeOfflineState()

        await state.moveTask(try XCTUnwrap(liveTask("t3", in: state)), toParent: nil, after: nil)

        XCTAssertEqual(state.rootTasks.map(\.id), ["t3", "t1", "t2"])
        XCTAssertEqual(state.pendingEditCount, 1)
    }

    func testMovingToAnotherListOfflineIsQueued() async throws {
        let state = await makeOfflineState()

        await state.moveTask(try XCTUnwrap(liveTask("t1", in: state)), toList: "list2")

        XCTAssertNil(liveTask("t1", in: state))
        XCTAssertEqual(state.cachedTasks(forListID: "list2")?.first?.id, "t1")
        XCTAssertEqual(state.pendingEditCount, 1)
    }

    func testCreatingAListOfflineSelectsItAndQueuesIt() async throws {
        let state = await makeOfflineState()

        let listResult = await state.createTaskList(title: "Groceries")

        let list = try XCTUnwrap(listResult)

        XCTAssertTrue(PendingEditQueue.isTemporaryID(list.id))
        XCTAssertEqual(state.taskLists.last?.title, "Groceries")
        XCTAssertEqual(state.selectedListId, list.id)
        XCTAssertEqual(state.tasks, [])
        XCTAssertNil(state.errorMessage)
        XCTAssertEqual(state.pendingEditCount, 1)

        _ = await state.addTask(title: "Eggs")
        XCTAssertEqual(state.tasks.map(\.title), ["Eggs"])
        XCTAssertEqual(state.pendingEditCount, 2)
    }

    func testANetworkErrorWhileOnlineKeepsTheEditAndQueuesIt() async throws {
        let state = makeState()
        await state.loadTaskLists()
        await api.setOffline(true)

        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))

        XCTAssertEqual(liveTask("t2", in: state)?.isCompleted, true)
        XCTAssertEqual(state.pendingEditCount, 1)
        XCTAssertTrue(state.isOffline)
    }

    func testTheQueueIsSavedAndRestoredAtTheNextLaunch() async throws {
        let state = await makeOfflineState()
        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))
        _ = await state.addTask(title: "Water plants")
        XCTAssertEqual(editStore.snapshot?.queue.count, 2)
        await waitUntil { [cacheStore] in
            cacheStore!.snapshot?.tasksByListID["list1"]?.contains { $0.title == "Water plants" } == true
        }

        let relaunched = makeState()

        XCTAssertEqual(relaunched.pendingEditCount, 2)
        XCTAssertEqual(relaunched.tasks.first(where: { $0.id == "t2" })?.isCompleted, true)
        XCTAssertEqual(relaunched.rootTasks.first?.title, "Water plants")
    }

    func testTheStripSaysHowManyChangesAreWaiting() async throws {
        let state = await makeOfflineState()
        XCTAssertNil(state.pendingEditStatusMessage)

        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))
        XCTAssertEqual(state.pendingEditStatusMessage, "Offline. 1 change will sync when you're back online.")

        await state.toggleTask(try XCTUnwrap(liveTask("t3", in: state)))
        _ = await state.addTask(title: "Water plants")
        XCTAssertEqual(state.pendingEditStatusMessage, "Offline. 3 changes will sync when you're back online.")
    }

    func testDemoModeNeverQueues() async throws {
        let state = AppState(
            authService: GoogleAuthService(keychain: InMemoryKeychainService(), session: MockURLProtocol.mockSession()),
            api: api,
            userDefaults: userDefaults,
            dueDateNotificationService: TestDueDateNotificationService(),
            updateChecker: DisabledUpdateChecker(),
            widgetSnapshotPublisher: NoOpTaskWidgetSnapshotPublisher(),
            pendingEditStore: editStore,
            networkMonitor: monitor
        )
        monitor.send(false)
        state.enterDemoMode()
        await waitUntil { await MainActor.run { !state.tasks.isEmpty } }

        let task = try XCTUnwrap(state.tasks.first(where: { !$0.isCompleted }))
        await state.toggleTask(task)

        XCTAssertEqual(state.tasks.first(where: { $0.id == task.id })?.isCompleted, true)
        XCTAssertEqual(state.pendingEditCount, 0)
        XCTAssertNil(editStore.snapshot)
    }

    func testSignOutClearsTheQueue() async throws {
        let state = await makeOfflineState()
        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))
        XCTAssertTrue(state.requiresSignOutConfirmation)
        XCTAssertEqual(state.unsyncedChangeCount, 1)

        state.signOut()

        XCTAssertEqual(state.pendingEditCount, 0)
        XCTAssertFalse(state.requiresSignOutConfirmation)
        XCTAssertNil(editStore.snapshot)
        XCTAssertGreaterThan(editStore.clearCount, 0)
    }

    func testSignOutNeedsNoConfirmationWithNothingQueued() async {
        let state = await makeOfflineState()
        XCTAssertFalse(state.requiresSignOutConfirmation)
        XCTAssertEqual(state.unsyncedChangeCount, 0)
    }

    func testAQueueSavedForAnotherAccountIsNotSentOrDeletedAtLaunchUnasked() {
        var queue = PendingEditQueue()
        let original = Self.task("t2", "Call Sam")
        var completed = original
        completed.isCompleted = true
        queue.enqueue(.update(listID: "list1", before: original, after: completed))
        editStore.snapshot = PendingEditSnapshot(
            accountEmail: "someone.else@example.com",
            queue: queue,
            conflicts: []
        )
        keychainSaveProfile(email: "me@example.com")

        let state = makeState()

        XCTAssertEqual(state.pendingEditCount, 0)
        XCTAssertEqual(state.otherAccountEdits?.count, 1)
        XCTAssertEqual(editStore.snapshot?.kept?.first?.queue, queue)

        state.resolveOtherAccountEdits(deleting: true)
        XCTAssertNil(editStore.snapshot)
        XCTAssertTrue(state.isSignedIn)
    }

    private func keychainSaveProfile(email: String) {
        try? keychain.save(
            key: Constants.Keychain.accountProfileKey,
            data: (try? JSONEncoder().encode(GoogleAccountProfile(email: email))) ?? Data()
        )
    }

    // MARK: - Second #30 review

    // The two changes cancel out; the time this Mac gave the task must go
    // with them, or the reorder looks like a conflict.
    func testReorderingATaskCompletedAndReopenedOfflineIsNotAConflict() async throws {
        let state = await makeOfflineState()
        await state.toggleTask(try XCTUnwrap(liveTask("t3", in: state)))
        await state.toggleTask(try XCTUnwrap(liveTask("t3", in: state)))
        XCTAssertEqual(state.pendingEditCount, 0)
        await state.moveTask(try XCTUnwrap(liveTask("t3", in: state)), toParent: nil, after: nil)

        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["move t3"])
        XCTAssertEqual(state.pendingEditConflicts, [])
        XCTAssertEqual(state.rootTasks.first?.id, "t3")
    }

    // MARK: Quitting

    /// As in the app: saved tasks are written a second after a change.
    private func makeStateWithProductionDelay() -> AppState {
        AppState(
            authService: GoogleAuthService(keychain: keychain, session: MockURLProtocol.mockSession()),
            api: api,
            userDefaults: userDefaults,
            dueDateNotificationService: TestDueDateNotificationService(),
            updateChecker: DisabledUpdateChecker(),
            widgetSnapshotPublisher: NoOpTaskWidgetSnapshotPublisher(),
            taskCacheStore: cacheStore,
            pendingEditStore: editStore,
            networkMonitor: monitor
        )
    }

    /// Wi-Fi is up but Google does not answer; the app quits meanwhile.
    func testAnEditWhoseRequestHangsWhenTheAppQuitsIsNotLost() async throws {
        let state = makeState()
        await state.loadTaskLists()
        await api.pause(beforeWrite: 1)
        var task = try XCTUnwrap(liveTask("t2", in: state))
        task.title = "Call Sam today"
        let saving = Task { [task] in await state.updateTask(task) }
        await waitUntil { await self.api.isPaused }

        // Quit: only what is on disk after this survives.
        state.prepareForTermination()
        let savedAtQuit = editStore.snapshot

        // The request dies with the app.
        await api.setOffline(true)
        await api.resume()
        _ = await saving.value
        await state.waitForPendingEditSync()
        editStore.snapshot = savedAtQuit
        await api.setOffline(false)
        let relaunched = makeState()
        await relaunched.loadTaskLists()
        await relaunched.syncPendingEdits()

        let server = await api.serverTasks(in: "list1").first { $0.id == "t2" }
        XCTAssertEqual(server?.title, "Call Sam today", "the edit was never written to disk")
    }

    /// Offline, add a task and quit at once.
    func testATaskAddedOfflineJustBeforeQuittingIsOnScreenAfterRelaunch() async throws {
        let state = makeStateWithProductionDelay()
        await state.loadTaskLists()
        try await Task.sleep(for: .milliseconds(1500))
        await api.setOffline(true)
        monitor.send(false)
        _ = await state.addTask(title: "Water plants")
        state.prepareForTermination()

        let relaunched = makeStateWithProductionDelay()
        XCTAssertEqual(relaunched.pendingEditCount, 1)
        XCTAssertTrue(
            relaunched.tasks.contains { $0.title == "Water plants" },
            "queued but not shown; on screen: \(relaunched.tasks.map(\.title))"
        )
    }

    /// Offline, Move Up and quit within half a second.
    func testAMoveCommandJustBeforeQuittingIsNotLost() async throws {
        let state = await makeOfflineState()
        await state.moveTask(try XCTUnwrap(liveTask("t3", in: state)), by: .up)
        XCTAssertEqual(state.rootTasks.map(\.id), ["t1", "t3", "t2"])

        state.prepareForTermination()
        let savedAtQuit = editStore.snapshot
        await state.flushPendingMoves()
        editStore.snapshot = savedAtQuit
        let relaunched = makeState()
        await goOnline(relaunched)
        await relaunched.loadTaskLists()

        let order = await api.serverTasks(in: "list1").filter { $0.parent == nil }
            .sorted { ($0.position ?? "") < ($1.position ?? "") }.map(\.id)
        XCTAssertEqual(order, ["t1", "t3", "t2"], "the move was never written to disk")
    }

    // MARK: A second change while the first has no answer

    private func stalledRename() async throws -> (AppState, Task<Void, Never>) {
        let state = makeState()
        await state.loadTaskLists()
        await api.pause(beforeWrite: 1)
        var task = try XCTUnwrap(liveTask("t2", in: state))
        task.title = "Call Sam today"
        let saving = Task { [task] in _ = await state.updateTask(task) }
        await waitUntil { await self.api.isPaused }
        return (state, saving)
    }

    func testDeletingATaskWhileItsSaveIsInFlightIsNotAConflict() async throws {
        let (state, saving) = try await stalledRename()
        await state.deleteTask(try XCTUnwrap(liveTask("t2", in: state)))
        await api.resume()
        await saving.value
        await state.syncPendingEdits()

        XCTAssertEqual(state.pendingEditConflicts.map(\.reason), [])
        let left = await api.serverTasks(in: "list1").map(\.id)
        XCTAssertFalse(left.contains("t2"), "the deleted task is still on Google")
    }

    func testMovingATaskToAnotherListWhileItsSaveIsInFlightIsNotAConflict() async throws {
        let (state, saving) = try await stalledRename()
        await state.moveTask(try XCTUnwrap(liveTask("t2", in: state)), toList: "list2")
        await api.resume()
        await saving.value
        await state.syncPendingEdits()

        XCTAssertEqual(state.pendingEditConflicts.map(\.reason), [])
        let moved = await api.serverTasks(in: "list2").first { $0.id == "t2" }
        XCTAssertEqual(moved?.title, "Call Sam today", "the move did not reach Google")
    }
}
