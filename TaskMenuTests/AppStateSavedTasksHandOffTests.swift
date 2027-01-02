import XCTest
@testable import TaskMenu

/// The hand-off from the saved task cache (#17) to the offline edit queue:
/// tasks restored from the cache at an offline launch can be changed, the
/// changes queue instead of being refused, they are kept with the saved
/// tasks so a second offline launch still shows them, and they reach Google
/// once it is back.
@MainActor
final class AppStateSavedTasksHandOffTests: OfflineEditTestCase {
    /// What Google had when the saved copy was written: list1 and list2,
    /// with list1's tasks.
    private func saveGooglesTasks(savedAt: Date = Date().addingTimeInterval(-25 * 60)) async {
        cacheStore.snapshot = TaskCacheSnapshot(
            accountEmail: nil,
            savedAt: savedAt,
            taskLists: await api.serverLists(),
            tasksByListID: ["list1": await api.serverTasks(in: "list1")]
        )
    }

    /// An offline launch: no connection, and the saved copy on screen.
    private func launchOffline() async -> AppState {
        await api.setOffline(true)
        monitor.send(false)
        let state = makeState()
        await state.bootstrapSignedInState()
        return state
    }

    private func waitFor(
        _ what: String,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: @escaping () async -> Bool
    ) async {
        for _ in 0..<400 {
            if await condition() { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("timed out waiting for \(what)", file: file, line: line)
    }

    func testSavedTasksShownOfflineAcceptEditsAndQueueThem() async throws {
        await saveGooglesTasks()
        let state = await launchOffline()
        XCTAssertNotNil(state.savedTasksDate, "the saved copy is on screen")
        XCTAssertTrue(state.canReorderTasks(in: state.primaryPane), "saved tasks are not read-only once edits can queue")

        let added = await state.addTask(title: "Pick up keys")
        let callSam = try XCTUnwrap(liveTask("t2", in: state))
        await state.toggleTask(callSam)

        XCTAssertNotNil(added)
        XCTAssertTrue(state.tasks.contains { $0.title == "Pick up keys" })
        XCTAssertEqual(liveTask("t2", in: state)?.isCompleted, true)
        XCTAssertEqual(state.pendingEditCount, 2)
        XCTAssertTrue(state.isOffline)
    }

    func testEditsQueuedOnSavedTasksReachGoogleWhenItIsBack() async throws {
        await saveGooglesTasks()
        let state = await launchOffline()
        _ = await state.addTask(title: "Pick up keys")
        let callSam = try XCTUnwrap(liveTask("t2", in: state))
        await state.toggleTask(callSam)

        await goOnline(state)

        let server = await api.serverTasks(in: "list1")
        XCTAssertTrue(server.contains { $0.title == "Pick up keys" })
        XCTAssertEqual(server.first { $0.id == "t2" }?.isCompleted, true)
        XCTAssertEqual(state.pendingEditCount, 0)
        XCTAssertNil(state.savedTasksDate, "Google's tasks replace the saved copy")
    }

    func testEditsQueuedOfflineAreSavedWithTheTasks() async throws {
        await saveGooglesTasks()
        let state = await launchOffline()
        _ = await state.addTask(title: "Pick up keys")
        let callSam = try XCTUnwrap(liveTask("t2", in: state))
        await state.toggleTask(callSam)

        await waitFor("the saved copy to hold the queued edits") { [cacheStore] in
            let saved = cacheStore?.snapshot?.tasksByListID["list1"] ?? []
            return saved.contains { $0.title == "Pick up keys" }
                && saved.first { $0.id == "t2" }?.isCompleted == true
        }
    }

    func testASecondOfflineLaunchStillShowsTheQueuedEdits() async throws {
        await saveGooglesTasks()
        let first = await launchOffline()
        let maybeAdded = await first.addTask(title: "Pick up keys")
        let added = try XCTUnwrap(maybeAdded)
        await waitFor("the saved copy to hold the new task") { [cacheStore] in
            cacheStore?.snapshot?.tasksByListID["list1"]?.contains { $0.title == "Pick up keys" } == true
        }

        // Quit and launch again, still without a connection.
        let second = await launchOffline()

        XCTAssertTrue(second.tasks.contains { $0.title == "Pick up keys" })
        XCTAssertTrue(second.isPending(taskID: added.id), "the restored task still shows Waiting to sync")
        XCTAssertEqual(second.pendingEditCount, 1)
    }

    func testAListCreatedOfflineIsSavedWithTheLists() async {
        await saveGooglesTasks()
        let state = await launchOffline()

        let list = await state.createTaskList(title: "Errands")

        XCTAssertNotNil(list)
        await waitFor("the saved copy to hold the new list") { [cacheStore] in
            cacheStore?.snapshot?.taskLists.contains { $0.title == "Errands" } == true
        }
    }

    // Only the moved task is known of a list never fetched (second #30 review).
    func testATaskMovedToAListNeverFetchedIsStillThereAfterAnOfflineRelaunch() async throws {
        await saveGooglesTasks()
        let first = await launchOffline()
        await first.moveTask(try XCTUnwrap(liveTask("t2", in: first)), toList: "list2")
        await waitFor("the saved copy without the task in its old list") { [cacheStore] in
            cacheStore?.snapshot?.tasksByListID["list1"]?.contains { $0.id == "t2" } == false
        }

        let notifications = TestDueDateNotificationService()
        let second = makeState(notifications: notifications)
        await second.selectList("list2")

        XCTAssertEqual(second.tasks.map(\.id), ["t2"])
        XCTAssertTrue(second.isPending(taskID: "t2"))
        // Its reminders stay as they are: the rest of the list is unknown.
        second.dueDateNotificationsEnabled = true
        await goOnline(second)
        XCTAssertEqual(Set(second.tasks.map(\.id)), ["t2", "w1"])
        await second.waitForNotificationWork()
        let syncedPartially = await notifications.syncCalls.contains { $0.list.id == "list2" && $0.tasks.count == 1 }
        XCTAssertFalse(syncedPartially)
    }
}
