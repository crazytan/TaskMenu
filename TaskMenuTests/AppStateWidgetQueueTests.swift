import XCTest
@testable import TaskMenu

/// Completions tapped in the widget while offline: the app takes them from
/// the shared file into its queue, shows them, and sends them with
/// everything else, conflict check included.
@MainActor
final class AppStateWidgetQueueTests: OfflineEditTestCase {
    private var tempDirectory: URL!
    private var widgetStore: TaskWidgetPendingCompletionStore!

    override func setUp() async throws {
        try await super.setUp()
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppStateWidgetQueueTests-\(UUID().uuidString)")
        widgetStore = TaskWidgetPendingCompletionStore(directoryURL: tempDirectory)
        widgetCompletions = widgetStore
    }

    override func tearDown() async throws {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        tempDirectory = nil
        widgetStore = nil
        try await super.tearDown()
    }

    /// What the widget saves when a tap can't reach Google.
    private func widgetTapsOffline(
        _ taskID: String,
        title: String,
        list: String = "list1",
        updated: String = ServerTasksAPI.baseUpdated,
        account: String? = nil
    ) throws {
        try widgetStore.append([
            TaskWidgetPendingCompletion(
                listID: list,
                task: TaskWidgetTaskSnapshot(id: taskID, title: title, updated: updated),
                accountKey: TaskWidgetAccountKey.make(email: account)
            ),
        ])
    }

    private static let me = "me@example.com"

    private func saveProfile() {
        try? keychain.save(
            key: Constants.Keychain.accountProfileKey,
            data: (try? JSONEncoder().encode(GoogleAccountProfile(email: Self.me))) ?? Data()
        )
    }

    func testALoadedTaskIsQueuedAsAnUpdateAndShownCompleted() async throws {
        let state = await makeOfflineState()
        try widgetTapsOffline("t2", title: "Call Sam")

        state.importWidgetCompletions()

        XCTAssertEqual(liveTask("t2", in: state)?.isCompleted, true)
        XCTAssertTrue(state.isPending(taskID: "t2"))
        XCTAssertEqual(state.pendingEditCount, 1)
        XCTAssertEqual(editStore.snapshot?.queue.count, 1, "saved like any other queued edit")
        XCTAssertEqual(widgetStore.pendingTaskIDs(inList: "list1"), ["t2"], "the widget hides it until Google has it")

        await goOnline(state)
        XCTAssertEqual(widgetStore.read(), [])

        let writes = await api.writes
        XCTAssertEqual(writes, ["update t2 Call Sam completed"])
        XCTAssertEqual(state.pendingEditCount, 0)
    }

    func testAWidgetTapMergesWithAnEditAlreadyQueuedForThatTask() async throws {
        let state = await makeOfflineState()
        var renamed = try XCTUnwrap(liveTask("t2", in: state))
        renamed.title = "Call Sam back"
        await state.updateTask(renamed)
        try widgetTapsOffline("t2", title: "Call Sam back")

        state.importWidgetCompletions()

        XCTAssertEqual(state.pendingEditCount, 1)
        await goOnline(state)
        let writes = await api.writes
        XCTAssertEqual(writes, ["update t2 Call Sam back completed"])
    }

    func testATaskTheAppHasNotLoadedIsCompletedStatusOnly() async throws {
        let state = await makeOfflineState()
        // list2 was never opened in the app.
        try widgetTapsOffline("w1", title: "Write report", list: "list2")

        state.importWidgetCompletions()

        XCTAssertEqual(state.pendingEditCount, 1)
        XCTAssertTrue(state.isPending(taskID: "w1"))
        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["complete w1"], "never a full update: the widget has no notes to send")
        let server = await api.serverTasks(in: "list2")
        XCTAssertEqual(server.first?.isCompleted, true)
    }

    func testAWidgetTapOnATaskChangedElsewhereGoesToReview() async throws {
        let state = await makeOfflineState()
        try widgetTapsOffline("w1", title: "Write report", list: "list2")
        state.importWidgetCompletions()
        await api.editElsewhere("w1", in: "list2", title: "Write the annual report")

        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, [])
        let conflict = try XCTUnwrap(state.pendingEditConflicts.first)
        XCTAssertEqual(conflict.reason, .changedElsewhere)
        XCTAssertEqual(conflict.changeDescription, "Marked completed from the widget")
    }

    func testKeepingMineSendsTheWidgetCompletion() async throws {
        let state = await makeOfflineState()
        try widgetTapsOffline("w1", title: "Write report", list: "list2")
        state.importWidgetCompletions()
        await api.editElsewhere("w1", in: "list2", title: "Write the annual report")
        await goOnline(state)
        let conflict = try XCTUnwrap(state.pendingEditConflicts.first)

        await state.resolveConflict(conflict.id, keepingMine: true)

        let writes = await api.writes
        XCTAssertEqual(writes, ["complete w1"])
        let server = await api.serverTasks(in: "list2")
        XCTAssertEqual(server.first?.title, "Write the annual report", "status only: the other device's title stays")
        XCTAssertEqual(state.pendingEditConflicts, [])
    }

    func testAWidgetTapOnATaskDeletedElsewhereGoesToReview() async throws {
        let state = await makeOfflineState()
        try widgetTapsOffline("w1", title: "Write report", list: "list2")
        state.importWidgetCompletions()
        await api.deleteElsewhere("w1", in: "list2")

        await goOnline(state)

        XCTAssertEqual(state.pendingEditConflicts.first?.reason, .deletedElsewhere)
    }

    func testWidgetCompletionsWaitingAtLaunchAreTaken() async throws {
        saveProfile()
        try widgetTapsOffline("w1", title: "Write report", list: "list2", account: Self.me)

        let state = makeState()

        XCTAssertEqual(state.pendingEditCount, 1)
        XCTAssertEqual(makeState().pendingEditCount, 1, "not queued again by the next launch")
    }

    func testSyncAndSignOutSendsWidgetCompletionsToo() async throws {
        let state = await makeOfflineState()
        try widgetTapsOffline("t3", title: "Book flights")
        await api.setOffline(false)

        await state.signOutAfterSync()
        await state.waitForPendingEditSync()

        let writes = await api.writes
        XCTAssertEqual(writes, ["update t3 Book flights completed"])
        XCTAssertFalse(state.isSignedIn)
    }

    func testSigningOutDropsWidgetCompletionsStillWaiting() async throws {
        let state = await makeOfflineState()
        try widgetTapsOffline("t3", title: "Book flights")

        state.signOut()

        XCTAssertEqual(widgetStore.read(), [])
    }

    func testNothingIsTakenWhileSignedOut() async throws {
        let state = await makeOfflineState()
        state.signOut()
        try widgetTapsOffline("t3", title: "Book flights")

        state.importWidgetCompletions()

        XCTAssertEqual(widgetStore.read().count, 1)
        XCTAssertEqual(state.pendingEditCount, 0)
    }

    // MARK: - #41 review

    private func rename(_ id: String, to title: String, in state: AppState) async throws {
        var task = try XCTUnwrap(liveTask(id, in: state))
        task.title = title
        await state.updateTask(task)
    }

    func testATapTakenInWhileTheTasksEditIsBeingSentIsNotLost() async throws {
        let state = await makeOfflineState()
        try await rename("t2", to: "Call Sam back", in: state)
        await api.pause(beforeWrite: 1)
        await api.setOffline(false)
        monitor.send(true)
        await waitUntil { [api] in await api!.isPaused }

        try widgetTapsOffline("t2", title: "Call Sam")
        state.importWidgetCompletions()
        await api.resume()
        await state.waitForPendingEditSync()

        let server = await api.serverTasks(in: "list1").first { $0.id == "t2" }
        XCTAssertEqual(server?.title, "Call Sam back")
        XCTAssertEqual(server?.isCompleted, true)
        XCTAssertEqual(state.pendingEditConflicts, [])
    }

    /// The widget had a newer copy than the app: completing it must not send
    /// the app's old title over the new one.
    func testATapOnACopyNewerThanTheAppsKeepsTheOtherDevicesChange() async throws {
        let state = await makeOfflineState()
        await api.editElsewhere("t2", in: "list1", title: "Call Sam at noon")
        try widgetTapsOffline("t2", title: "Call Sam at noon", updated: ServerTasksAPI.elsewhereUpdated)

        state.importWidgetCompletions()
        XCTAssertEqual(liveTask("t2", in: state)?.isCompleted, true, "still shown completed")
        XCTAssertTrue(state.isPending(taskID: "t2"))
        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["complete t2"])
        XCTAssertEqual(liveTask("t2", in: state)?.title, "Call Sam at noon")
    }

    func testKeepingMineOnSuchATapKeepsTheOtherDevicesTitle() async throws {
        let state = await makeOfflineState()
        try widgetTapsOffline("t2", title: "Call Sam?", updated: "2026-12-10T12:00:00.000Z")
        state.importWidgetCompletions()
        await api.editElsewhere("t2", in: "list1", title: "Call Sam at noon")
        await goOnline(state)
        let conflict = try XCTUnwrap(state.pendingEditConflicts.first)

        await state.resolveConflict(conflict.id, keepingMine: true)

        let server = await api.serverTasks(in: "list1").first { $0.id == "t2" }
        XCTAssertEqual(server?.title, "Call Sam at noon")
        XCTAssertEqual(server?.isCompleted, true)
    }

    /// An edit made in the app after such a tap was made on the old copy.
    func testAnEditMadeAfterSuchATapIsStillCheckedAgainstTheOtherDevices() async throws {
        let state = await makeOfflineState()
        await api.editElsewhere("t2", in: "list1", title: "Call Sam at noon")
        try widgetTapsOffline("t2", title: "Call Sam at noon", updated: ServerTasksAPI.elsewhereUpdated)
        state.importWidgetCompletions()
        try await rename("t2", to: "Call Sam back", in: state)

        await goOnline(state)

        let server = await api.serverTasks(in: "list1").first { $0.id == "t2" }
        XCTAssertEqual(server?.title, "Call Sam at noon", "not overwritten unseen")
        XCTAssertEqual(server?.isCompleted, true)
        XCTAssertEqual(state.pendingEditConflicts.map(\.reason), [.changedElsewhere])
    }

    func testATaskAlreadyCompletedOnGoogleNeedsNoReview() async throws {
        let state = await makeOfflineState()
        try widgetTapsOffline("t2", title: "Call Sam")
        try widgetTapsOffline("w1", title: "Write report", list: "list2")
        state.importWidgetCompletions()
        for (id, list) in [("t2", "list1"), ("w1", "list2")] {
            await api.editElsewhere(id, in: list, title: "Changed too")
            await api.completeElsewhere(id, in: list)
        }

        await goOnline(state)

        XCTAssertEqual(state.pendingEditConflicts, [])
        XCTAssertEqual(state.pendingEditCount, 0)
        XCTAssertEqual(widgetStore.read(), [])
        let server = await api.serverTasks(in: "list1").first { $0.id == "t2" }
        XCTAssertEqual(server?.title, "Changed too")
    }

    // MARK: Hidden until Google has it

    func testATaskStaysHiddenInTheWidgetAcrossARelaunch() async throws {
        saveProfile()
        let state = await makeOfflineState()
        try widgetTapsOffline("t2", title: "Call Sam", account: Self.me)
        state.importWidgetCompletions()

        _ = makeState()

        XCTAssertEqual(widgetStore.pendingTaskIDs(inList: "list1"), ["t2"])
    }

    func testReopeningTheTaskInTheAppShowsItInTheWidgetAgain() async throws {
        let state = await makeOfflineState()
        try await rename("t2", to: "Call Sam back", in: state)
        try widgetTapsOffline("t2", title: "Call Sam")
        state.importWidgetCompletions()
        XCTAssertEqual(widgetStore.pendingTaskIDs(inList: "list1"), ["t2"])

        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))

        XCTAssertEqual(widgetStore.read(), [])
    }

    func testATaskWaitingForReviewStaysHiddenUntilDecided() async throws {
        let state = await makeOfflineState()
        try widgetTapsOffline("w1", title: "Write report", list: "list2")
        state.importWidgetCompletions()
        await api.editElsewhere("w1", in: "list2", title: "Write the annual report")
        await goOnline(state)
        XCTAssertEqual(widgetStore.pendingTaskIDs(inList: "list2"), ["w1"])

        let conflict = try XCTUnwrap(state.pendingEditConflicts.first)
        await state.resolveConflict(conflict.id, keepingMine: false)

        XCTAssertEqual(widgetStore.read(), [])
    }

    // MARK: Accounts

    /// A session that expired with only widget taps waiting: the app has no
    /// queue of its own to recognize the account by.
    private func expireWithAWidgetTap() async throws -> AppState {
        saveProfile()
        let state = await makeOfflineState()
        await api.setOffline(false)
        await api.failWrite(startingWith: "renameList", with: APIError.unauthorized)
        monitor.send(true)
        await state.loadTaskLists()
        await state.renameTaskList("list1", to: "Errands")
        XCTAssertFalse(state.isSignedIn)
        XCTAssertNil(editStore.snapshot)
        try widgetTapsOffline("w1", title: "Write report", list: "list2", account: Self.me)
        return state
    }

    func testWidgetTapsSurviveAnExpiredSessionForTheSameAccount() async throws {
        let state = try await expireWithAWidgetTap()

        await state.completeSignIn(profile: GoogleAccountProfile(email: "Me@Example.com"))
        await state.waitForPendingEditSync()

        let writes = await api.writes
        XCTAssertEqual(writes, ["complete w1"])
        XCTAssertEqual(widgetStore.read(), [])
    }

    func testWidgetTapsOfAnotherAccountAreDroppedOnlyAfterAsking() async throws {
        let state = try await expireWithAWidgetTap()

        await state.completeSignIn(profile: GoogleAccountProfile(email: "someone.else@example.com"))
        XCTAssertFalse(state.isSignedIn)
        XCTAssertEqual(
            state.otherAccountEdits,
            OtherAccountEdits(count: 1, ownerEmail: nil, currentEmail: "someone.else@example.com"),
            "the widget's file has no email address"
        )
        XCTAssertEqual(widgetStore.read().map(\.task.id), ["w1"])

        await state.resolveOtherAccountEdits(deleting: true)?.value
        await state.waitForPendingEditSync()

        let writes = await api.writes
        XCTAssertEqual(writes, [])
        XCTAssertEqual(widgetStore.read(), [])
    }

    func testWidgetTapsOfAnotherAccountSurviveCancellingAndASignOut() async throws {
        let state = try await expireWithAWidgetTap()
        await state.completeSignIn(profile: GoogleAccountProfile(email: "someone.else@example.com"))
        state.resolveOtherAccountEdits(deleting: false)
        XCTAssertEqual(widgetStore.read().map(\.task.id), ["w1"])

        // Signed in to the other account with the question unanswered.
        signIn()
        try? keychain.save(
            key: Constants.Keychain.accountProfileKey,
            data: try JSONEncoder().encode(GoogleAccountProfile(email: "someone.else@example.com"))
        )
        let relaunched = makeState()
        XCTAssertEqual(relaunched.otherAccountEdits?.count, 1)
        relaunched.signOut()
        XCTAssertEqual(widgetStore.read().map(\.task.id), ["w1"])
    }

    func testWidgetTapsWaitWhileTheAccountIsUnknownAndItsListsDiffer() async throws {
        let state = try await expireWithAWidgetTap()
        await api.switchAccount(taskLists: [Self.list("other1", "Theirs")], tasksByListID: ["other1": []])

        await state.completeSignIn(profile: nil)
        state.importWidgetCompletions()
        await state.waitForPendingEditSync()

        XCTAssertEqual(state.pendingEditCount, 0)
        XCTAssertEqual(widgetStore.read().map(\.task.id), ["w1"])
    }

    func testTheWidgetIsToldWhichAccountItShows() async throws {
        let publisher = RecordingTaskWidgetSnapshotPublisher()
        widgetPublisher = publisher
        saveProfile()
        let state = makeState()
        await state.loadTaskLists()

        XCTAssertEqual(publisher.accountKey, TaskWidgetAccountKey.make(email: Self.me))
        XCTAssertFalse(publisher.accountKey?.contains("me@") ?? true)
    }

    // MARK: Tasks and lists created offline

    func testATapOnATaskCreatedOfflineCompletesItOnceGoogleHasIt() async throws {
        let state = await makeOfflineState()
        let created = await state.addTask(title: "Water plants")
        let id = try XCTUnwrap(created?.id)
        await goOnline(state)

        // The widget still showed the copy with the temporary id.
        try widgetTapsOffline(id, title: "Water plants")
        state.importWidgetCompletions()
        await state.syncPendingEdits()

        XCTAssertEqual(state.pendingEditConflicts, [])
        let server = await api.serverTasks(in: "list1").first { $0.title == "Water plants" }
        XCTAssertEqual(server?.isCompleted, true)
        XCTAssertEqual(widgetStore.read(), [])
    }

    func testATapInAListCreatedOfflineCompletesTheTaskOnceGoogleHasBoth() async throws {
        let state = await makeOfflineState()
        let list = await state.createTaskList(title: "Garden")
        let listID = try XCTUnwrap(list?.id)
        let created = await state.addTask(title: "Water plants")
        let id = try XCTUnwrap(created?.id)
        await goOnline(state)

        try widgetTapsOffline(id, title: "Water plants", list: listID)
        state.importWidgetCompletions()
        await state.syncPendingEdits()

        XCTAssertEqual(state.pendingEditConflicts, [])
        let realID = try XCTUnwrap(state.taskLists.first { $0.title == "Garden" }?.id)
        let server = await api.serverTasks(in: realID)
        XCTAssertEqual(server.map(\.isCompleted), [true])
    }

    func testATapOnATemporaryIDNobodyKnowsDoesNotBlockTheQueue() async throws {
        let state = await makeOfflineState()
        try widgetTapsOffline("local-gone", title: "Water plants")

        state.importWidgetCompletions()

        XCTAssertEqual(state.pendingEditCount, 0)
        XCTAssertEqual(widgetStore.read(), [], "shown again, since it was not completed")
    }

    // MARK: Reminders

    func testCompletingInTheWidgetTakesTheReminderAway() async throws {
        let notifications = TestDueDateNotificationService()
        let state = makeState(notifications: notifications)
        await state.loadTaskLists()
        await api.setOffline(true)
        monitor.send(false)
        let before = await notifications.syncCalls.count
        try widgetTapsOffline("t2", title: "Call Sam")

        state.importWidgetCompletions()
        await waitUntil { await notifications.syncCalls.count > before }

        let last = await notifications.latestSyncCall()
        XCTAssertEqual(last?.list.id, "list1")
        XCTAssertEqual(last?.tasks.first { $0.id == "t2" }?.isCompleted, true)
    }

    // MARK: Quitting between the two files

    func testTheSharedFileIsOnlyChangedAfterTheAppSavedItsQueue() async throws {
        saveProfile()
        let state = await makeOfflineState()
        try widgetTapsOffline("w1", title: "Write report", list: "list2")
        // What is left on disk if the app quits right after its own save.
        state.importWidgetCompletions()
        let saved = try XCTUnwrap(editStore.snapshot)
        XCTAssertEqual(saved.queue.count, 1)
        XCTAssertEqual(widgetStore.read().count, 1)

        cacheStore.snapshot = nil
        let relaunched = makeState()
        XCTAssertEqual(relaunched.pendingEditCount, 1)
        await goOnline(relaunched)
        let writes = await api.writes
        XCTAssertEqual(writes, ["complete w1"], "sent once")
        XCTAssertEqual(widgetStore.read(), [])
    }

    /// The app's copy was the newer one: a completion never sends its title.
    func testKeepingMineOnATapOnAnOlderCopySendsOnlyTheCompletion() async throws {
        let state = await makeOfflineState()
        try widgetTapsOffline("t2", title: "Call", updated: "2026-12-09T10:00:00.000Z")
        state.importWidgetCompletions()
        await api.editElsewhere("t2", in: "list1", title: "Call Sam at noon")
        await goOnline(state)
        let conflict = try XCTUnwrap(state.pendingEditConflicts.first)

        await state.resolveConflict(conflict.id, keepingMine: true)

        let server = await api.serverTasks(in: "list1").first { $0.id == "t2" }
        XCTAssertEqual(server?.title, "Call Sam at noon")
        XCTAssertEqual(server?.isCompleted, true)
    }

    /// Only the widget was behind: nothing changed elsewhere since the app's
    /// copy, so there is nothing to review.
    func testATapOnAnOlderCopyThanTheAppsIsSentWithoutReview() async throws {
        let state = await makeOfflineState()
        try widgetTapsOffline("t2", title: "Call", updated: "2026-12-09T10:00:00.000Z")
        state.importWidgetCompletions()

        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["complete t2"])
        XCTAssertEqual(state.pendingEditConflicts, [])
    }

    /// The first edit counts as sent because Google already has it, but the
    /// other device changed more: the next edit must still be checked.
    func testAnEditGoogleAlreadyHasDoesNotHideWhatElseChanged() async throws {
        let state = await makeOfflineState()
        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))
        await api.editElsewhere("t2", in: "list1", title: "Call Sam at noon")
        await api.completeElsewhere("t2", in: "list1")
        await api.pauseFetch(ofList: "list1")
        await api.setOffline(false)
        monitor.send(true)
        await waitUntil { [api] in await api!.isPaused }
        try await rename("t2", to: "Call Sam back", in: state)

        await api.resume()
        await state.waitForPendingEditSync()

        let server = await api.serverTasks(in: "list1").first { $0.id == "t2" }
        XCTAssertEqual(server?.title, "Call Sam at noon", "not overwritten unseen")
        XCTAssertEqual(state.pendingEditConflicts.map(\.reason), [.changedElsewhere])
    }

    /// Reopened in the app: the widget's snapshot has the task again too.
    func testReopeningTheTaskPutsItBackInTheWidgetsSnapshot() async throws {
        let snapshots = TaskWidgetSnapshotStore(directoryURL: widgetStore.directoryURL)
        widgetPublisher = TaskWidgetSnapshotPublisher(store: snapshots)
        let state = await makeOfflineState()
        func shown() -> [String] {
            snapshots.read().lists.first { $0.id == "list1" }?.tasks.map(\.id) ?? []
        }
        XCTAssertTrue(shown().contains("t2"))
        try widgetTapsOffline("t2", title: "Call Sam")
        state.importWidgetCompletions()
        XCTAssertFalse(shown().contains("t2"))

        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))

        XCTAssertTrue(shown().contains("t2"))
    }

    func testACompletionTakenBeforeTheSessionExpiredIsSentOnce() async throws {
        saveProfile()
        let state = await makeOfflineState()
        try widgetTapsOffline("w1", title: "Write report", list: "list2", account: Self.me)
        state.importWidgetCompletions()
        await api.setOffline(false)
        await api.failWrite(startingWith: "complete w1", with: APIError.unauthorized)
        monitor.send(true)
        await state.waitForPendingEditSync()
        XCTAssertFalse(state.isSignedIn)
        XCTAssertEqual(widgetStore.pendingTaskIDs(inList: "list2"), ["w1"])

        await state.completeSignIn(profile: GoogleAccountProfile(email: Self.me))
        await state.waitForPendingEditSync()

        let server = await api.serverTasks(in: "list2").first { $0.id == "w1" }
        XCTAssertEqual(server?.isCompleted, true)
        XCTAssertEqual(state.pendingEditConflicts, [])
        XCTAssertEqual(state.pendingEditCount, 0)
        XCTAssertEqual(widgetStore.read(), [])
    }

    // MARK: - Other versions than the app's

    /// Completed when the app last looked, reopened elsewhere since, and
    /// completed again in the widget.
    func testATapOnATaskReopenedElsewhereCompletesItAgain() async throws {
        await api.completeElsewhere("t2", in: "list1")
        let state = await makeOfflineState()
        XCTAssertEqual(liveTask("t2", in: state)?.isCompleted, true)
        let reopenedAt = "2026-12-11T12:00:00.000Z"
        await api.changeElsewhere("t2", in: "list1", updated: reopenedAt) { $0.isCompleted = false }
        try widgetTapsOffline("t2", title: "Call Sam", updated: reopenedAt)

        XCTAssertTrue(state.importWidgetCompletions())
        XCTAssertEqual(widgetStore.pendingTaskIDs(inList: "list1"), ["t2"])
        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["complete t2"])
        let server = await api.serverTasks(in: "list1").first { $0.id == "t2" }
        XCTAssertEqual(server?.isCompleted, true)
        XCTAssertEqual(widgetStore.read(), [])
    }

    /// The widget had the older copy: the completion is the newer news.
    func testATapOnAnOlderCopyOfACompletedTaskIsSettled() async throws {
        await api.completeElsewhere("t2", in: "list1")
        let state = await makeOfflineState()
        try widgetTapsOffline("t2", title: "Call Sam")

        XCTAssertFalse(state.importWidgetCompletions())
        XCTAssertEqual(state.pendingEditCount, 0)
        XCTAssertEqual(widgetStore.read(), [])
    }

    func testDeletingATaskAfterATapOnANewerCopyIsAConflict() async throws {
        let state = await makeOfflineState()
        await api.editElsewhere("t2", in: "list1", title: "Call Sam at noon")
        try widgetTapsOffline("t2", title: "Call Sam at noon", updated: ServerTasksAPI.elsewhereUpdated)
        state.importWidgetCompletions()
        await state.deleteTask(try XCTUnwrap(liveTask("t2", in: state)))

        await goOnline(state)

        XCTAssertEqual(state.pendingEditConflicts.map(\.reason), [.changedElsewhere])
        let server = await api.serverTasks(in: "list1")
        XCTAssertTrue(server.contains { $0.id == "t2" })
    }

    func testDeletingATaskCompletedInTheWidgetIsSentWhenNothingElseChanged() async throws {
        for updated in [ServerTasksAPI.baseUpdated, "2026-12-10T09:00:00.000Z"] {
            try await tearDown()
            try await setUp()
            let state = await makeOfflineState()
            try widgetTapsOffline("t2", title: "Call Sam", updated: updated)
            state.importWidgetCompletions()
            await state.deleteTask(try XCTUnwrap(liveTask("t2", in: state)))

            await goOnline(state)

            let writes = await api.writes
            XCTAssertEqual(writes, ["delete t2"])
            XCTAssertEqual(state.pendingEditConflicts, [])
        }
    }
}
