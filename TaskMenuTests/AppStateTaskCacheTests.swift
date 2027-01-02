import XCTest
@testable import TaskMenu

/// `AppState` and the saved task cache: restoring at launch (and not for a
/// signed-out or different account), loading from Google afterwards,
/// launching offline, saving fetched and committed changes, skipping
/// partial caches and demo mode, and clearing on sign-out.
@MainActor
final class AppStateTaskCacheTests: XCTestCase {
    private var keychain: InMemoryKeychainService!
    private var userDefaults: UserDefaults!
    private var userDefaultsSuiteName: String!
    private var cacheStore: InMemoryTaskCacheStore!
    private var api: SwitchableTasksAPI!
    /// The injected clock: 14:00 local time on a fixed day, far from midnight.
    private let now: Date = {
        var components = DateComponents()
        components.year = 2026
        components.month = 12
        components.day = 10
        components.hour = 14
        return Calendar.current.date(from: components) ?? Date(timeIntervalSince1970: 1_800_000_000)
    }()

    override func setUp() async throws {
        keychain = InMemoryKeychainService()
        userDefaultsSuiteName = "dev.crazytan.TaskMenu.tests.taskcache.\(UUID().uuidString)"
        userDefaults = UserDefaults(suiteName: userDefaultsSuiteName)
        userDefaults.removePersistentDomain(forName: userDefaultsSuiteName)
        cacheStore = InMemoryTaskCacheStore()
        api = SwitchableTasksAPI(
            taskLists: [makeList("list1", "Inbox"), makeList("list2", "Work")],
            tasksByListID: [
                "list1": [makeTask("t1", "Server task")],
                "list2": [makeTask("w1", "Work task")],
            ]
        )
    }

    override func tearDown() async throws {
        try? keychain.deleteAll()
        if let userDefaultsSuiteName {
            userDefaults.removePersistentDomain(forName: userDefaultsSuiteName)
        }
        userDefaults = nil
        userDefaultsSuiteName = nil
        cacheStore = nil
        api = nil
    }

    // MARK: - Helpers

    /// The temporary folders `--testing-window` launches create.
    private nonisolated static func testingWindowFolders() -> Set<URL> {
        let directory = FileManager.default.temporaryDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return Set(names.filter { $0.hasPrefix("TaskMenu.TestingWindow.") }.map { directory.appendingPathComponent($0) })
    }

    private func makeList(_ id: String, _ title: String) -> TaskList {
        TaskList(id: id, title: title, selfLink: nil, updated: nil)
    }

    private func makeTask(_ id: String, _ title: String) -> TaskItem {
        TaskItem(
            id: id,
            title: title,
            notes: nil,
            status: .needsAction,
            due: nil,
            selfLink: nil,
            parent: nil,
            position: nil,
            updated: nil
        )
    }

    private func signIn() {
        try? keychain.save(key: Constants.Keychain.accessTokenKey, string: "test-access-token")
        try? keychain.save(key: Constants.Keychain.refreshTokenKey, string: "test-refresh-token")
        let futureExpiration = String(Date().addingTimeInterval(3600).timeIntervalSince1970)
        try? keychain.save(key: Constants.Keychain.expirationKey, string: futureExpiration)
    }

    private func makeState(
        cacheStore: (any TaskCacheStoring)? = nil,
        saveDelay: Duration = .zero,
        notifications: TestDueDateNotificationService = TestDueDateNotificationService(),
        currentDate: (@Sendable () -> Date)? = nil
    ) -> AppState {
        AppState(
            authService: GoogleAuthService(keychain: keychain, session: MockURLProtocol.mockSession()),
            api: api,
            userDefaults: userDefaults,
            dueDateNotificationService: notifications,
            widgetSnapshotPublisher: NoOpTaskWidgetSnapshotPublisher(),
            taskCacheStore: cacheStore ?? self.cacheStore,
            taskCacheSaveDelay: saveDelay,
            currentDate: currentDate ?? { [now] in now }
        )
    }

    private func savedSnapshot(
        email: String? = nil,
        savedAt: Date = Date(timeIntervalSince1970: 1_800_000_000)
    ) -> TaskCacheSnapshot {
        TaskCacheSnapshot(
            accountEmail: email,
            savedAt: savedAt,
            taskLists: [makeList("list1", "Inbox"), makeList("list2", "Work")],
            tasksByListID: ["list1": [makeTask("c1", "Saved task")]]
        )
    }

    /// Fails the test when `condition` never holds, rather than returning
    /// quietly and letting the assertions after it pass on stale state.
    private func waitUntil(
        timeout: TimeInterval = 2,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: @MainActor @escaping () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("waitUntil timed out", file: file, line: line)
                return
            }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    // MARK: - Restoring at launch

    func testSignedInLaunchShowsSavedTasksBeforeAnyNetworkCall() async {
        signIn()
        cacheStore.snapshot = savedSnapshot()

        let state = makeState()

        XCTAssertEqual(state.taskLists.map(\.id), ["list1", "list2"])
        XCTAssertEqual(state.selectedListId, "list1")
        XCTAssertEqual(state.tasks.map(\.id), ["c1"])
        XCTAssertEqual(state.savedTasksDate, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertTrue(state.hasCompletedInitialTaskLoad)
        let listCalls = await api.listTaskListsCallCount
        XCTAssertEqual(listCalls, 0)
    }

    func testRestoredSelectionKeepsTheStoredList() {
        signIn()
        cacheStore.snapshot = savedSnapshot()
        userDefaults.set("list2", forKey: Constants.UserDefaults.primarySelectedListIdKey)

        let state = makeState()

        XCTAssertEqual(state.selectedListId, "list2")
        // list2 was never fully fetched, so the pane shows the placeholder.
        XCTAssertTrue(state.tasks.isEmpty)
    }

    /// A task finished on the phone since must not remind at launch.
    func testASavedListOffScreenGivesNoRemindersUntilItIsFetched() async {
        for isFetchFailing in [false, true] {
            signIn()
            var snapshot = savedSnapshot()
            snapshot.tasksByListID["list2"] = [makeTask("finished", "Finished elsewhere")]
            cacheStore.snapshot = snapshot
            let service = TestDueDateNotificationService()
            let state = makeState(notifications: service)
            state.remindsAboutEveryList = true
            defer { state.dueDateNotificationsEnabled = false }
            await api.setTaskFetches(failing: isFetchFailing, delay: .milliseconds(20))

            await state.loadTaskLists()
            // As any change to a task does.
            state.dueDateNotificationsEnabled = false
            state.dueDateNotificationsEnabled = true
            await waitUntil { !state.isMenuBarCountSweepInFlight }
            // The syncs still queued run before this one.
            await state.addTask(title: "New")
            await state.waitForNotificationWork()

            let work = await service.syncCalls.filter { $0.list.id == "list2" }.map { $0.tasks.map(\.id) }
            if isFetchFailing {
                XCTAssertEqual(work, [])
            } else {
                XCTAssertFalse(work.isEmpty)
                XCTAssertTrue(work.allSatisfy { $0 == ["w1"] }, "\(work)")
            }
        }
    }

    /// Coming back to the iOS app. The lists screen counts every list's tasks.
    func testComingBackFetchesOtherListsOnlyAfterFiveMinutes() async {
        func refresh(_ state: AppState, skippingRecent: Bool) async {
            #if os(iOS)
            await state.refreshEverything(skippingRecent: skippingRecent)
            #else
            await state.loadTaskLists(skippingRecent: skippingRecent)
            #endif
            await waitUntil { !state.isMenuBarCountSweepInFlight }
        }
        signIn()
        nonisolated(unsafe) var date = now
        let state = makeState(currentDate: { date })
        state.menuBarCounterMode = .openTasks
        defer { state.menuBarCounterMode = .off }

        await refresh(state, skippingRecent: true)
        var calls = await api.listTasksCallsByListID
        XCTAssertEqual(calls, ["list1": 1, "list2": 1], "nothing was fetched yet")

        date += 60
        await refresh(state, skippingRecent: true)
        calls = await api.listTasksCallsByListID
        XCTAssertEqual(calls, ["list1": 2, "list2": 1], "only the list on screen")
        XCTAssertEqual(state.openTaskCount(ofListID: "list2"), 1)

        await refresh(state, skippingRecent: false)
        calls = await api.listTasksCallsByListID
        XCTAssertEqual(calls, ["list1": 3, "list2": 2], "pull to refresh")

        date += 5 * 60 + 1
        await refresh(state, skippingRecent: true)
        calls = await api.listTasksCallsByListID
        XCTAssertEqual(calls, ["list1": 4, "list2": 3], "over 5 minutes later")
        let listCalls = await api.listTaskListsCallCount
        XCTAssertEqual(listCalls, 4, "the lists themselves, each time")
    }

    /// Coming back to the iOS app after ticking a task in the widget: its list
    /// was fetched less than five minutes ago, but shows the task open.
    func testComingBackFetchesEveryListAfterAChangeInAWidget() async {
        signIn()
        let now = now
        let state = makeState(currentDate: { now })
        state.menuBarCounterMode = .openTasks
        defer { state.menuBarCounterMode = .off }
        await state.loadTaskLists(skippingRecent: true)
        await waitUntil { !state.isMenuBarCountSweepInFlight }

        state.widgetDidChangeTasks()
        await state.loadTaskLists(skippingRecent: true)
        await waitUntil { !state.isMenuBarCountSweepInFlight }
        var calls = await api.listTasksCallsByListID
        XCTAssertEqual(calls, ["list1": 2, "list2": 2], "the list off screen too")

        await state.loadTaskLists(skippingRecent: true)
        await waitUntil { !state.isMenuBarCountSweepInFlight }
        calls = await api.listTasksCallsByListID
        XCTAssertEqual(calls, ["list1": 3, "list2": 2], "once")
    }

    // MARK: - Review notes (#17)

    /// (4) The widget can sign the app out by deleting the shared
    /// credentials; the next launch must not leave that account's tasks on
    /// disk.
    func testSignedOutLaunchDeletesTheSavedTasks() {
        cacheStore.snapshot = savedSnapshot()

        let state = makeState()

        XCTAssertFalse(state.isSignedIn)
        XCTAssertNil(cacheStore.snapshot)
        XCTAssertGreaterThan(cacheStore.clearCount, 0)
    }

    /// Fetching the lists is not enough: until a list's own tasks are
    /// fetched they are the saved copy, so a change to them is never sent
    /// straight to Google (a toggle would PATCH the saved title, notes and
    /// due date over newer edits). It goes through the offline edit queue,
    /// whose replay checks Google's copy first: here Google no longer has
    /// the saved task, so the change waits in Review instead of being sent.
    func testChangesToSavedTasksGoThroughTheQueueWhenTheirFetchFails() async throws {
        signIn()
        cacheStore.snapshot = savedSnapshot(savedAt: now.addingTimeInterval(-25 * 60))
        await api.setTaskFetches(failing: true)
        let state = makeState()

        await state.bootstrapSignedInState()

        XCTAssertNil(state.savedTasksDate, "the lists themselves were fetched")
        XCTAssertEqual(state.tasks.map(\.id), ["c1"], "still the saved copy")
        XCTAssertTrue(state.canReorderTasks, "changes queue, so the saved copy is not read-only")
        XCTAssertEqual(state.errorMessage?.hasPrefix("Offline. Showing tasks saved at"), true)
        let saved = try XCTUnwrap(state.tasks.first)
        await state.toggleTask(saved)
        await state.waitForPendingEditSync()

        XCTAssertEqual(state.tasks.first?.isCompleted, true, "shown at once")
        XCTAssertEqual(state.pendingEditCount, 1, "waits until Google's copy can be checked")
        let mutations = await api.mutationCallCount
        XCTAssertEqual(mutations, 0, "nothing is sent from the saved copy")

        await api.setTaskFetches(failing: false)
        await state.syncPendingEdits()

        let mutationsAfterSync = await api.mutationCallCount
        XCTAssertEqual(mutationsAfterSync, 0, "Google has no c1: nothing is written over its copy")
        XCTAssertEqual(state.pendingEditCount, 0)
        XCTAssertEqual(state.pendingEditConflicts.count, 1)
        XCTAssertEqual(state.tasks.map(\.id), ["t1"])
    }

    /// While the fetch of a restored list's tasks is still running, a change
    /// to the saved copy goes to the queue too, and the fetch still lands.
    func testChangesWhileTheFetchIsInFlightQueueAndTheFetchStillLands() async {
        signIn()
        cacheStore.snapshot = savedSnapshot()
        await api.setTaskFetches(delay: .milliseconds(300))
        let state = makeState()

        let bootstrap = Task { await state.bootstrapSignedInState() }
        await waitUntil { state.savedTasksDate == nil && state.primaryPane.isLoading }

        if let saved = state.tasks.first { await state.toggleTask(saved) }
        await bootstrap.value
        await state.waitForPendingEditSync()

        let mutations = await api.mutationCallCount
        XCTAssertEqual(mutations, 0, "the saved task is not on Google: not sent")
        XCTAssertEqual(state.pendingEditConflicts.count, 1)
        XCTAssertEqual(state.tasks.map(\.id), ["t1"], "the fetch was applied")
    }

    /// The routing is per list: once a list's tasks are fetched, a change
    /// there is sent straight away; a change to another restored list whose
    /// fetch fails is queued.
    func testOnlyListsStillShowingTheirSavedCopyQueueChanges() async {
        signIn()
        cacheStore.snapshot = TaskCacheSnapshot(
            accountEmail: nil,
            savedAt: now.addingTimeInterval(-3_600),
            taskLists: [makeList("list1", "Inbox"), makeList("list2", "Work")],
            tasksByListID: ["list1": [makeTask("c1", "Saved task")], "list2": [makeTask("c2", "Old work")]]
        )
        let state = makeState()
        await state.bootstrapSignedInState()
        XCTAssertEqual(state.tasks.map(\.id), ["t1"], "list1 was fetched")
        if let fetched = state.tasks.first { await state.toggleTask(fetched) }
        let sentDirectly = await api.mutationCallCount
        XCTAssertEqual(sentDirectly, 1)
        XCTAssertEqual(state.pendingEditCount, 0)

        await api.setTaskFetches(failing: true)
        await state.selectList("list2")
        XCTAssertEqual(state.tasks.map(\.id), ["c2"])
        if let saved = state.tasks.first { await state.toggleTask(saved) }
        await state.waitForPendingEditSync()

        let mutations = await api.mutationCallCount
        XCTAssertEqual(mutations, 1, "the saved copy's change was not sent")
        XCTAssertEqual(state.pendingEditCount, 1)
    }

    /// In side-by-side mode each pane follows its own list.
    func testEachPaneRoutesChangesByItsOwnList() async {
        signIn()
        cacheStore.snapshot = TaskCacheSnapshot(
            accountEmail: nil,
            savedAt: now.addingTimeInterval(-3_600),
            taskLists: [makeList("list1", "Inbox"), makeList("list2", "Work")],
            tasksByListID: ["list1": [makeTask("c1", "Saved task")], "list2": [makeTask("c2", "Old work")]]
        )
        let state = makeState()
        await state.bootstrapSignedInState()
        await api.setTaskFetches(failing: true)
        state.sideBySideListsEnabled = true
        await state.selectList("list2", in: state.secondaryPane)

        if let fetched = state.primaryPane.tasks.first { await state.toggleTask(fetched, in: state.primaryPane) }
        if let saved = state.secondaryPane.tasks.first { await state.toggleTask(saved, in: state.secondaryPane) }
        await state.waitForPendingEditSync()

        let mutations = await api.mutationCallCount
        XCTAssertEqual(mutations, 1, "only the fetched list's change was sent")
        XCTAssertEqual(state.pendingEditCount, 1)
        XCTAssertTrue(state.canReorderTasks(in: state.secondaryPane))
    }

    /// Refresh (the header's ↻ for a pane, or the all-panes refresh the
    /// widget-change hook runs) fetches the list's tasks; once they land the
    /// app is back online and changes go straight to Google again, without
    /// waiting for the lists to be fetched by the next popover presentation.
    func testASuccessfulRefreshSendsChangesStraightToGoogleAgain() async {
        signIn()
        cacheStore.snapshot = savedSnapshot()
        await api.setOffline(true)
        let state = makeState()
        await state.bootstrapSignedInState()
        XCTAssertTrue(state.isOffline)

        await api.setOffline(false)
        await state.refreshTasks(in: state.primaryPane)

        XCTAssertEqual(state.tasks.map(\.id), ["t1"])
        XCTAssertFalse(state.isOffline)
        let added = await state.addTask(title: "Buy milk")
        XCTAssertNotNil(added)
        let mutations = await api.mutationCallCount
        XCTAssertEqual(mutations, 1)
        XCTAssertEqual(state.pendingEditCount, 0)
    }

    func testTheAllPanesRefreshEndsOfflineToo() async {
        signIn()
        cacheStore.snapshot = savedSnapshot()
        await api.setOffline(true)
        let state = makeState()
        await state.bootstrapSignedInState()

        await api.setOffline(false)
        await state.refreshTasks()

        XCTAssertEqual(state.tasks.map(\.id), ["t1"])
        XCTAssertFalse(state.isOffline)
    }

    /// The offline message goes once Google answers, whether through the
    /// lists (popover presentation) or a refresh of the tasks.
    func testTheOfflineMessageClearsOnceALoadSucceeds() async {
        signIn()
        cacheStore.snapshot = savedSnapshot(savedAt: now.addingTimeInterval(-25 * 60))
        await api.setOffline(true)
        let state = makeState()
        await state.bootstrapSignedInState()
        XCTAssertEqual(state.errorMessage?.hasPrefix("Offline. Showing tasks saved at"), true)

        await api.setOffline(false)
        await state.refreshForMenuPresentation()
        XCTAssertNil(state.errorMessage)
    }

    func testARefreshClearsTheOfflineMessage() async {
        signIn()
        cacheStore.snapshot = savedSnapshot(savedAt: now.addingTimeInterval(-25 * 60))
        await api.setOffline(true)
        let state = makeState()
        await state.bootstrapSignedInState()
        XCTAssertNotNil(state.errorMessage)

        await api.setOffline(false)
        await state.refreshTasks(in: state.primaryPane)
        XCTAssertNil(state.errorMessage)
    }

    /// Any other error is left for the user to read.
    func testASuccessfulLoadLeavesOtherErrorsAlone() async {
        signIn()
        cacheStore.snapshot = savedSnapshot()
        await api.setOffline(true)
        let state = makeState()
        await state.bootstrapSignedInState()
        state.errorMessage = "Server error 500: Backend Error"

        await api.setOffline(false)
        await state.refreshForMenuPresentation()

        XCTAssertEqual(state.errorMessage, "Server error 500: Backend Error")
    }

    /// Creating a list and moving a task on the saved copy queue instead of
    /// being refused; the list reaches Google once it answers.
    func testCreatingAListAndMovingATaskQueueOnTheSavedCopy() async {
        signIn()
        cacheStore.snapshot = TaskCacheSnapshot(
            accountEmail: nil,
            savedAt: now.addingTimeInterval(-3_600),
            taskLists: [makeList("list1", "Inbox"), makeList("list2", "Work")],
            tasksByListID: ["list1": [makeTask("c1", "First"), makeTask("c2", "Second")]]
        )
        await api.setOffline(true)
        let state = makeState()
        await state.bootstrapSignedInState()

        let created = await state.createTaskList(title: "Groceries")
        await state.moveTask(makeTask("c1", "First"), toParent: "c2", after: nil)

        XCTAssertNotNil(created)
        XCTAssertEqual(state.taskLists.map(\.title), ["Inbox", "Work", "Groceries"])
        XCTAssertGreaterThan(state.pendingEditCount, 0)
        let mutations = await api.mutationCallCount
        let listsCreated = await api.createTaskListCallCount
        XCTAssertEqual(mutations, 0)
        XCTAssertEqual(listsCreated, 0)

        await api.setOffline(false)
        await state.syncPendingEdits()
        let listsCreatedAfterSync = await api.createTaskListCallCount
        XCTAssertEqual(listsCreatedAfterSync, 1)
    }

    /// Renaming and deleting a list are refused while it is the saved copy,
    /// without a request: not even the task fetch that `deletionSummary`
    /// makes before asking.
    func testRenamingAndDeletingAListAreBlockedWhileReadOnly() async {
        signIn()
        cacheStore.snapshot = savedSnapshot()
        await api.setOffline(true)
        let state = makeState()
        await state.bootstrapSignedInState()
        await api.setOffline(false)
        let fetchesBefore = await api.listTasksCallCount

        let renamed = await state.renameTaskList("list2", to: "Projects")
        let summary = await state.deletionSummary(forList: "list2")
        let deleted = await state.deleteTaskList("list2")

        XCTAssertFalse(state.canManageTaskList("list2"))
        XCTAssertFalse(state.canDeleteTaskList("list2"))
        XCTAssertFalse(renamed)
        XCTAssertNil(summary)
        XCTAssertFalse(deleted)
        XCTAssertEqual(state.taskLists.map(\.title), ["Inbox", "Work"])
        let mutations = await api.mutationCallCount
        let fetchesAfter = await api.listTasksCallCount
        XCTAssertEqual(mutations, 0)
        XCTAssertEqual(fetchesAfter, fetchesBefore)
    }

    /// The gate is per list: once the lists load, a list whose tasks were
    /// fetched can be renamed, one still showing its saved copy cannot.
    func testRenamingFollowsEachListsReadOnlyState() async {
        signIn()
        cacheStore.snapshot = savedSnapshot()
        let state = makeState()
        await state.bootstrapSignedInState()

        XCTAssertTrue(state.canManageTaskList("list1"), "its tasks were fetched")
        XCTAssertFalse(state.canManageTaskList("list2"), "still the saved copy")
        let refused = await state.renameTaskList("list2", to: "Projects")
        XCTAssertFalse(refused)
        let renamed = await state.renameTaskList("list1", to: "Home")
        XCTAssertTrue(renamed)
        XCTAssertEqual(state.taskLists.map(\.title), ["Home", "Work"])
    }

    /// Renaming and deleting a list save the offline copy again, so the next
    /// offline launch shows the new name and not the deleted list. The
    /// deleted list is shown in no pane, so no reload saves it for them.
    func testRenamingAndDeletingAListKeepTheSavedCopyInStep() async {
        signIn()
        api = SwitchableTasksAPI(
            taskLists: [makeList("list1", "Inbox"), makeList("list2", "Work"), makeList("list3", "Errands")],
            tasksByListID: [
                "list1": [makeTask("t1", "Server task")],
                "list3": [makeTask("e1", "Errand")],
            ]
        )
        let state = makeState()
        await state.loadTaskLists()
        await state.selectList("list3")
        await state.selectList("list1")
        await waitUntil { self.cacheStore.snapshot?.tasksByListID["list3"] != nil }

        let renamed = await state.renameTaskList("list2", to: "Projects")
        let deleted = await state.deleteTaskList("list3")
        XCTAssertTrue(renamed)
        XCTAssertTrue(deleted)
        await waitUntil { self.cacheStore.snapshot?.taskLists.map(\.id) == ["list1", "list2"] }

        XCTAssertEqual(cacheStore.snapshot?.taskLists.map(\.title), ["Inbox", "Projects"])
        XCTAssertNil(cacheStore.snapshot?.tasksByListID["list3"])
        XCTAssertNil(cacheStore.snapshot?.savedAtByListID?["list3"])

        await api.setOffline(true)
        let relaunched = makeState()
        XCTAssertEqual(relaunched.taskLists.map(\.title), ["Inbox", "Projects"])
    }

    /// A list created offline has only a temporary id until Google creates
    /// it, so it can't be renamed or deleted before then.
    func testAListCreatedOfflineCannotBeRenamedOrDeletedUntilGoogleHasIt() async throws {
        signIn()
        let state = makeState()
        await state.loadTaskLists()
        await api.setOffline(true)

        let maybeCreated = await state.createTaskList(title: "Groceries")
        let created = try XCTUnwrap(maybeCreated)

        XCTAssertFalse(state.canManageTaskList(created.id))
        XCTAssertFalse(state.canDeleteTaskList(created.id))
        let renamed = await state.renameTaskList(created.id, to: "Shopping")
        XCTAssertFalse(renamed)
        let mutations = await api.mutationCallCount
        XCTAssertEqual(mutations, 0)

        await api.setOffline(false)
        await state.syncPendingEdits()
        let onGoogle = try XCTUnwrap(state.taskLists.first { $0.title == "Groceries" })
        XCTAssertTrue(state.canManageTaskList(onGoogle.id))
    }

    /// (2) A refresh that fails slowly (a network that drops packets rather
    /// than refusing them) still ends the loading state and says offline.
    func testASlowFailingRefreshEndsLoadingAndSaysOffline() async {
        signIn()
        cacheStore.snapshot = savedSnapshot(savedAt: now.addingTimeInterval(-25 * 60))
        await api.setOffline(true, failureDelay: .milliseconds(200))
        let state = makeState()
        await state.bootstrapSignedInState()
        XCTAssertFalse(state.isLoading)

        let refresh = Task { await state.refreshTasks(in: state.primaryPane) }
        await waitUntil { state.primaryPane.isLoading }
        XCTAssertTrue(state.isLoading)
        await refresh.value

        XCTAssertFalse(state.primaryPane.isLoading)
        XCTAssertFalse(state.secondaryPane.isLoading)
        XCTAssertFalse(state.isLoading)
        XCTAssertEqual(state.errorMessage?.hasPrefix("Offline. Showing tasks saved at"), true)

        await state.refreshForMenuPresentation()
        XCTAssertFalse(state.isLoading)
        XCTAssertFalse(state.primaryPane.isLoading)
    }

    /// (2) Google requests give up after a short idle time instead of
    /// URLSession's default minute, so an unreachable network fails fast.
    func testGoogleRequestsTimeOutQuickly() {
        let configuration = URLSession.googleAPI.configuration
        XCTAssertLessThanOrEqual(configuration.timeoutIntervalForRequest, 15)
        XCTAssertFalse(configuration.waitsForConnectivity)
    }

    /// Signing out can't reach the system's cache, so Google's answers must
    /// not go there, and what earlier versions left has to go.
    func testGoogleAnswersAreNotKeptInTheSystemCache() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TaskMenu.URLCache.\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        // A new cache object has nothing in memory: it answers from the disk.
        func onDisk(_ request: URLRequest) -> Bool {
            URLCache(memoryCapacity: 1_000_000, diskCapacity: 10_000_000, directory: directory)
                .cachedResponse(for: request) != nil
        }
        // Both saving and emptying finish in the background.
        func waitUntil(_ condition: () -> Bool) async throws -> Bool {
            for _ in 0..<100 where !condition() {
                try await Task.sleep(for: .milliseconds(100))
            }
            return condition()
        }
        let oldCache = URLCache(memoryCapacity: 1_000_000, diskCapacity: 10_000_000, directory: directory)
        let request = URLRequest(url: try XCTUnwrap(URL(string: "https://tasks.googleapis.com/tasks/v1/users/@me/lists")))
        let response = try XCTUnwrap(HTTPURLResponse(
            url: try XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil
        ))
        oldCache.storeCachedResponse(CachedURLResponse(response: response, data: Data("tasks".utf8)), for: request)
        let wasSaved = try await waitUntil { onDisk(request) }
        XCTAssertTrue(wasSaved)

        let session = URLSession.makeGoogleAPI(emptying: oldCache)

        XCTAssertNil(session.configuration.urlCache)
        let isGone = try await waitUntil { !onDisk(request) }
        XCTAssertTrue(isGone)
    }

    /// (3) A restored list that isn't fetched again keeps its own save time,
    /// and offline it says that older time.
    func testAListNotFetchedAgainKeepsItsSaveTime() async {
        signIn()
        let listTwoTime = now.addingTimeInterval(-7 * 86_400)
        cacheStore.snapshot = TaskCacheSnapshot(
            accountEmail: nil,
            savedAt: now.addingTimeInterval(-3_600),
            taskLists: [makeList("list1", "Inbox"), makeList("list2", "Work")],
            tasksByListID: ["list1": [makeTask("c1", "Saved task")], "list2": [makeTask("c2", "Old work")]],
            savedAtByListID: ["list1": now.addingTimeInterval(-3_600), "list2": listTwoTime]
        )
        let state = makeState()
        await state.bootstrapSignedInState()
        await waitUntil { self.cacheStore.snapshot?.savedAt(forList: "list1") == self.now }

        XCTAssertEqual(cacheStore.snapshot?.savedAt(forList: "list1"), now, "fetched now")
        XCTAssertEqual(cacheStore.snapshot?.savedAt(forList: "list2"), listTwoTime, "not fetched: keeps its time")

        // Relaunch offline on list2: the message gives list2's own time.
        userDefaults.set("list2", forKey: Constants.UserDefaults.primarySelectedListIdKey)
        await api.setOffline(true)
        let relaunched = makeState()
        await relaunched.bootstrapSignedInState()
        XCTAssertEqual(relaunched.errorMessage, AppState.offlineMessage(savedAt: listTwoTime, now: now))
    }

    /// (7) Signing out inside the save debounce cancels the save, so no file
    /// is left behind.
    func testSigningOutDuringTheSaveDelayLeavesNoFile() async throws {
        signIn()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TaskMenuTests.TaskCache.\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileStore = FileTaskCacheStore(directoryURL: directory)
        let state = makeState(cacheStore: fileStore, saveDelay: .milliseconds(200))

        await state.loadTaskLists()
        state.signOut()
        try await Task.sleep(nanoseconds: 400_000_000)

        XCTAssertFalse(FileManager.default.fileExists(atPath: fileStore.fileURL.path))
    }

    #if os(macOS) // The iOS app's testing mode has its own tests.
    /// (6) The testing window keeps tasks in memory unless `--offline` asks
    /// for a saved task cache.
    func testTheTestingWindowSavesNothingUnlessOffline() {
        XCTAssertTrue(TaskMenuAppDelegate.testingWindowTaskCacheStore(arguments: ["TaskMenu", "--testing-window"]) is NoOpTaskCacheStore)
        XCTAssertTrue(TaskMenuAppDelegate.testingWindowTaskCacheStore(arguments: ["TaskMenu", "--testing-window", "--offline"]) is FileTaskCacheStore)
    }

    /// `--testing-window --offline` seeds a saved copy, then signs its
    /// session in after `init`; the saved copy must survive the signed-out
    /// `init` clearing the store, so the launch opens on it.
    func testTheOfflineTestingWindowOpensOnItsSavedTasks() {
        // The launch makes its own temporary cache and widget folders; remove
        // them afterwards rather than leave two behind on every run.
        let foldersBefore = Self.testingWindowFolders()
        addTeardownBlock {
            for folder in Self.testingWindowFolders().subtracting(foldersBefore) {
                try? FileManager.default.removeItem(at: folder)
            }
        }
        let state = TaskMenuAppDelegate.makeTestingWindowAppState(
            arguments: ["TaskMenu", "--testing-window", "--offline"]
        )

        XCTAssertTrue(state.isSignedIn)
        XCTAssertNotNil(state.savedTasksDate)
        XCTAssertFalse(state.taskLists.isEmpty)
        XCTAssertFalse(state.tasks.isEmpty)
    }
    #endif

    func testSignedOutLaunchIgnoresTheSavedTasks() {
        cacheStore.snapshot = savedSnapshot()

        let state = makeState()

        XCTAssertFalse(state.isSignedIn)
        XCTAssertTrue(state.taskLists.isEmpty)
        XCTAssertNil(state.savedTasksDate)
    }

    func testSnapshotForAnotherAccountIsDiscarded() {
        signIn()
        try? keychain.save(
            key: Constants.Keychain.accountProfileKey,
            data: (try? JSONEncoder().encode(GoogleAccountProfile(email: "me@example.com"))) ?? Data()
        )
        cacheStore.snapshot = savedSnapshot(email: "someone.else@example.com")

        let state = makeState()

        XCTAssertTrue(state.taskLists.isEmpty)
        XCTAssertNil(cacheStore.snapshot)
    }

    // MARK: - Loading after a restore

    func testBootstrapStillLoadsFromGoogleAfterRestoring() async {
        signIn()
        cacheStore.snapshot = savedSnapshot()
        let state = makeState()

        await state.bootstrapSignedInState()

        XCTAssertNil(state.savedTasksDate)
        XCTAssertEqual(state.tasks.map(\.id), ["t1"])
        XCTAssertNil(state.errorMessage)
    }

    func testOfflineLaunchKeepsSavedTasksAndSaysSo() async {
        signIn()
        cacheStore.snapshot = savedSnapshot(savedAt: now.addingTimeInterval(-25 * 60))
        await api.setOffline(true)
        let state = makeState()

        await state.bootstrapSignedInState()

        XCTAssertTrue(state.isSignedIn)
        XCTAssertEqual(state.tasks.map(\.id), ["c1"])
        XCTAssertNotNil(state.savedTasksDate)
        XCTAssertEqual(state.errorMessage?.hasPrefix("Offline. Showing tasks saved at"), true)
    }

    func testPopoverPresentationReloadsListsWhileShowingSavedTasks() async {
        signIn()
        cacheStore.snapshot = savedSnapshot()
        await api.setOffline(true)
        let state = makeState()
        await state.bootstrapSignedInState()

        await api.setOffline(false)
        await state.refreshForMenuPresentation()

        XCTAssertNil(state.savedTasksDate)
        XCTAssertEqual(state.tasks.map(\.id), ["t1"])
    }

    // MARK: - Saving

    func testFetchedTasksAreSaved() async {
        signIn()
        let state = makeState()

        await state.loadTaskLists()
        await waitUntil { self.cacheStore.saveCount > 0 && self.cacheStore.snapshot?.tasksByListID["list1"] != nil }

        let snapshot = cacheStore.snapshot
        XCTAssertEqual(snapshot?.taskLists.map(\.id), ["list1", "list2"])
        XCTAssertEqual(snapshot?.tasksByListID["list1"]?.map(\.id), ["t1"])
        XCTAssertEqual(snapshot?.savedAt, now)
    }

    func testCommittedChangeIsSaved() async {
        signIn()
        let state = makeState()
        await state.loadTaskLists()

        _ = await state.addTask(title: "New task")
        await waitUntil {
            self.cacheStore.snapshot?.tasksByListID["list1"]?.contains { $0.title == "New task" } == true
        }

        XCTAssertEqual(
            cacheStore.snapshot?.tasksByListID["list1"]?.contains { $0.title == "New task" },
            true
        )
    }

    func testPlaceholderForUnfetchedListIsNotSaved() async {
        signIn()
        cacheStore.snapshot = savedSnapshot()
        userDefaults.set("list2", forKey: Constants.UserDefaults.primarySelectedListIdKey)
        let state = makeState()
        await api.setOffline(true)
        await state.bootstrapSignedInState()

        // A save (the lists load) while list2's placeholder is shown: its
        // tasks don't load.
        await api.setOffline(false)
        await api.setTaskFetches(failing: true)
        await state.refreshForMenuPresentation()
        await waitUntil { self.cacheStore.saveCount > 0 }
        XCTAssertNil(state.savedTasksDate, "the lists loaded")

        XCTAssertNil(cacheStore.snapshot?.tasksByListID["list2"])
    }

    func testDemoModeNeverSaves() async {
        let state = makeState()
        state.enterDemoMode()
        await waitUntil { !state.taskLists.isEmpty }
        try? await Task.sleep(nanoseconds: 50_000_000)

        XCTAssertEqual(cacheStore.saveCount, 0)
    }

    // MARK: - Clearing

    func testSignOutClearsTheSavedTasks() async {
        signIn()
        cacheStore.snapshot = savedSnapshot()
        let state = makeState()

        state.signOut()

        XCTAssertNil(cacheStore.snapshot)
        XCTAssertNil(state.savedTasksDate)
        XCTAssertGreaterThan(cacheStore.clearCount, 0)
    }

    // MARK: - Offline message

    func testOfflineMessageSaysTimeTodayAndDateOtherwise() {
        let calendar = Calendar.current
        let today = AppState.offlineMessage(savedAt: now.addingTimeInterval(-60), now: now, calendar: calendar)
        let earlier = AppState.offlineMessage(savedAt: now.addingTimeInterval(-3 * 86_400), now: now, calendar: calendar)

        XCTAssertTrue(today.hasPrefix("Offline. Showing tasks saved at "))
        XCTAssertTrue(earlier.hasPrefix("Offline. Showing tasks saved "))
        XCTAssertFalse(earlier.hasPrefix("Offline. Showing tasks saved at "))
    }
}

/// Records saves and clears without touching disk.
final class InMemoryTaskCacheStore: TaskCacheStoring, @unchecked Sendable {
    var snapshot: TaskCacheSnapshot?
    private(set) var saveCount = 0
    private(set) var clearCount = 0

    func load() -> TaskCacheSnapshot? { snapshot }

    func save(_ snapshot: TaskCacheSnapshot) {
        saveCount += 1
        self.snapshot = snapshot
    }

    func clear() {
        clearCount += 1
        snapshot = nil
    }
}

/// In-memory Tasks API whose every call fails with a network error while
/// `isOffline` is set.
private actor SwitchableTasksAPI: TasksAPIProtocol {
    private var taskLists: [TaskList]
    private var tasksByListID: [String: [TaskItem]]
    private var isOffline = false
    private var failureDelay: Duration?
    /// Fails only task fetches, so the lists load but no list's tasks do.
    private var failsTaskFetches = false
    /// Holds every task fetch this long before it answers.
    private var taskFetchDelay: Duration?
    private(set) var listTaskListsCallCount = 0
    /// Creates, updates, deletes and moves asked for, offline or not.
    private(set) var mutationCallCount = 0
    private(set) var createTaskListCallCount = 0
    private(set) var listTasksCallCount = 0
    private(set) var listTasksCallsByListID: [String: Int] = [:]

    init(taskLists: [TaskList], tasksByListID: [String: [TaskItem]]) {
        self.taskLists = taskLists
        self.tasksByListID = tasksByListID
    }

    /// `failureDelay` makes each offline call wait before failing, like a
    /// network that drops packets instead of refusing them.
    func setOffline(_ offline: Bool, failureDelay: Duration? = nil) {
        isOffline = offline
        self.failureDelay = failureDelay
    }

    func setTaskFetches(failing: Bool = false, delay: Duration? = nil) {
        failsTaskFetches = failing
        taskFetchDelay = delay
    }

    private func failIfOffline() async throws {
        if isOffline {
            if let failureDelay { try? await Task.sleep(for: failureDelay) }
            throw APIError.networkError(URLError(.notConnectedToInternet))
        }
    }

    func listTaskLists() async throws -> [TaskList] {
        listTaskListsCallCount += 1
        try await failIfOffline()
        return taskLists
    }

    func createTaskList(title: String) async throws -> TaskList {
        createTaskListCallCount += 1
        try await failIfOffline()
        let list = TaskList(id: "list-\(taskLists.count + 1)", title: title, selfLink: nil, updated: nil)
        taskLists.append(list)
        return list
    }

    func renameTaskList(listId: String, title: String) async throws -> TaskList {
        mutationCallCount += 1
        try await failIfOffline()
        guard let index = taskLists.firstIndex(where: { $0.id == listId }) else {
            throw APIError.serverError(404, nil)
        }
        let renamed = TaskList(id: listId, title: title, selfLink: nil, updated: nil)
        taskLists[index] = renamed
        return renamed
    }

    func deleteTaskList(listId: String) async throws {
        mutationCallCount += 1
        try await failIfOffline()
        taskLists.removeAll { $0.id == listId }
        tasksByListID[listId] = nil
    }

    func listTasks(listId: String, showCompleted: Bool, showHidden: Bool) async throws -> [TaskItem] {
        listTasksCallCount += 1
        listTasksCallsByListID[listId, default: 0] += 1
        if let taskFetchDelay { try? await Task.sleep(for: taskFetchDelay) }
        try await failIfOffline()
        if failsTaskFetches {
            throw APIError.networkError(URLError(.notConnectedToInternet))
        }
        return tasksByListID[listId] ?? []
    }

    func createTask(listId: String, title: String, notes: String?, due: String?, parentId: String?) async throws -> TaskItem {
        mutationCallCount += 1
        try await failIfOffline()
        let task = TaskItem(
            id: UUID().uuidString,
            title: title,
            notes: notes,
            status: .needsAction,
            due: due,
            selfLink: nil,
            parent: parentId,
            position: nil,
            updated: nil
        )
        tasksByListID[listId, default: []].insert(task, at: 0)
        return task
    }

    func updateTask(listId: String, taskId: String, task: TaskItem) async throws -> TaskItem {
        mutationCallCount += 1
        try await failIfOffline()
        return task
    }

    func deleteTask(listId: String, taskId: String) async throws {
        mutationCallCount += 1
        try await failIfOffline()
        tasksByListID[listId]?.removeAll { $0.id == taskId }
    }

    func moveTask(
        listId: String,
        taskId: String,
        parentId: String?,
        previousTaskId: String?,
        destinationListId: String?
    ) async throws -> TaskItem {
        mutationCallCount += 1
        try await failIfOffline()
        guard let task = tasksByListID[listId]?.first(where: { $0.id == taskId }) else {
            throw APIError.serverError(404, nil)
        }
        return task
    }
}
