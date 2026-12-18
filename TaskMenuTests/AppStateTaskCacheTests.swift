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

    private func makeState(cacheStore: (any TaskCacheStoring)? = nil, saveDelay: Duration = .zero) -> AppState {
        AppState(
            authService: GoogleAuthService(keychain: keychain, session: MockURLProtocol.mockSession()),
            api: api,
            userDefaults: userDefaults,
            dueDateNotificationService: TestDueDateNotificationService(),
            updateChecker: DisabledUpdateChecker(),
            widgetSnapshotPublisher: NoOpTaskWidgetSnapshotPublisher(),
            taskCacheStore: cacheStore ?? self.cacheStore,
            taskCacheSaveDelay: saveDelay,
            currentDate: { [now] in now }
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

    /// (1) Saved tasks shown offline are read-only: nothing is sent, and
    /// editing comes back once Google answers.
    func testSavedTasksShownOfflineAreReadOnlyUntilALoadSucceeds() async {
        signIn()
        cacheStore.snapshot = savedSnapshot()
        await api.setOffline(true)
        let state = makeState()
        await state.bootstrapSignedInState()
        XCTAssertFalse(state.canEditTasks)

        let added = await state.addTask(title: "Buy milk")
        let saved = try? XCTUnwrap(state.tasks.first)
        if let saved { await state.toggleTask(saved) }
        XCTAssertNil(added)
        XCTAssertEqual(state.tasks.map(\.id), ["c1"], "the list is unchanged")
        XCTAssertEqual(state.tasks.first?.isCompleted, false)
        let mutations = await api.mutationCallCount
        XCTAssertEqual(mutations, 0, "nothing is sent while read-only")

        await api.setOffline(false)
        await state.refreshForMenuPresentation()
        XCTAssertTrue(state.canEditTasks)
    }

    /// Fetching the lists is not enough: until a list's own tasks are
    /// fetched they are the saved copy, so they stay read-only and nothing is
    /// sent (a toggle would PATCH the saved title, notes and due date over
    /// newer edits).
    func testListsLoadingKeepsSavedTasksReadOnlyWhenTheirFetchFails() async {
        signIn()
        cacheStore.snapshot = savedSnapshot(savedAt: now.addingTimeInterval(-25 * 60))
        await api.setTaskFetches(failing: true)
        let state = makeState()

        await state.bootstrapSignedInState()

        XCTAssertNil(state.savedTasksDate, "the lists themselves were fetched")
        XCTAssertEqual(state.tasks.map(\.id), ["c1"], "still the saved copy")
        XCTAssertFalse(state.canEditTasks)
        XCTAssertFalse(state.canReorderTasks)
        XCTAssertEqual(state.errorMessage?.hasPrefix("Offline. Showing tasks saved at"), true)
        if let saved = state.tasks.first {
            await state.toggleTask(saved)
            await state.updateTask(saved)
            await state.deleteTask(saved)
        }
        let added = await state.addTask(title: "Buy milk")
        XCTAssertNil(added)
        let mutations = await api.mutationCallCount
        XCTAssertEqual(mutations, 0, "nothing is sent from the saved copy")
        XCTAssertEqual(state.tasks.first?.isCompleted, false)

        await api.setTaskFetches(failing: false)
        await state.refreshTasks()

        XCTAssertEqual(state.tasks.map(\.id), ["t1"])
        XCTAssertTrue(state.canEditTasks)
    }

    /// While the fetch of a restored list's tasks is still running, the
    /// list stays read-only; a toggle neither sends anything nor discards
    /// the fetch.
    func testSavedTasksStayReadOnlyWhileTheirFetchIsInFlight() async {
        signIn()
        cacheStore.snapshot = savedSnapshot()
        await api.setTaskFetches(delay: .milliseconds(300))
        let state = makeState()

        let bootstrap = Task { await state.bootstrapSignedInState() }
        await waitUntil { state.savedTasksDate == nil && state.primaryPane.isLoading }

        XCTAssertFalse(state.canEditTasks)
        if let saved = state.tasks.first { await state.toggleTask(saved) }
        let mutations = await api.mutationCallCount
        XCTAssertEqual(mutations, 0)

        await bootstrap.value
        XCTAssertEqual(state.tasks.map(\.id), ["t1"], "the fetch was applied")
        XCTAssertTrue(state.canEditTasks)
    }

    /// Each restored list unlocks on its own fetch: after reconnecting on one
    /// list, switching to another restored list whose fetch fails keeps that
    /// one read-only.
    func testAnotherRestoredListStaysReadOnlyUntilItsOwnTasksAreFetched() async {
        signIn()
        cacheStore.snapshot = TaskCacheSnapshot(
            accountEmail: nil,
            savedAt: now.addingTimeInterval(-3_600),
            taskLists: [makeList("list1", "Inbox"), makeList("list2", "Work")],
            tasksByListID: ["list1": [makeTask("c1", "Saved task")], "list2": [makeTask("c2", "Old work")]]
        )
        let state = makeState()
        await state.bootstrapSignedInState()
        XCTAssertTrue(state.canEditTasks, "list1 was fetched")

        await api.setTaskFetches(failing: true)
        await state.selectList("list2")

        XCTAssertEqual(state.tasks.map(\.id), ["c2"])
        XCTAssertFalse(state.canEditTasks)
        if let saved = state.tasks.first { await state.toggleTask(saved) }
        let mutations = await api.mutationCallCount
        XCTAssertEqual(mutations, 0)

        await api.setTaskFetches(failing: false)
        await state.refreshTasks()
        XCTAssertEqual(state.tasks.map(\.id), ["w1"])
        XCTAssertTrue(state.canEditTasks)
    }

    /// In side-by-side mode each pane follows its own list.
    func testEachPaneIsReadOnlyByItsOwnList() async {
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

        XCTAssertTrue(state.canEditTasks(in: state.primaryPane))
        XCTAssertFalse(state.canEditTasks(in: state.secondaryPane))
        XCTAssertFalse(state.canReorderTasks(in: state.secondaryPane))
    }

    /// Refresh (the header's ↻ for a pane, or the all-panes refresh the
    /// widget-change hook runs) fetches the list's tasks; once they land the
    /// list is editable again and the offline hint goes, without waiting for
    /// the lists to be fetched by the next popover presentation.
    func testASuccessfulRefreshEndsReadOnlyForItsList() async {
        signIn()
        cacheStore.snapshot = savedSnapshot()
        await api.setOffline(true)
        let state = makeState()
        await state.bootstrapSignedInState()
        XCTAssertTrue(state.isOfflineWithSavedTasks)
        XCTAssertFalse(state.canEditTasks)

        await api.setOffline(false)
        await state.refreshTasks(in: state.primaryPane)

        XCTAssertEqual(state.tasks.map(\.id), ["t1"])
        XCTAssertTrue(state.canEditTasks)
        XCTAssertFalse(state.isOfflineWithSavedTasks)
        let added = await state.addTask(title: "Buy milk")
        XCTAssertNotNil(added)
    }

    func testTheAllPanesRefreshEndsReadOnlyToo() async {
        signIn()
        cacheStore.snapshot = savedSnapshot()
        await api.setOffline(true)
        let state = makeState()
        await state.bootstrapSignedInState()

        await api.setOffline(false)
        await state.refreshTasks()

        XCTAssertTrue(state.canEditTasks)
        XCTAssertFalse(state.isOfflineWithSavedTasks)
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

    /// Creating a list and moving a task within its list are blocked in
    /// read-only mode at the state level too, not only by the view.
    func testCreatingAListAndMovingATaskAreBlockedWhileReadOnly() async {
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
        await api.setOffline(false)

        let created = await state.createTaskList(title: "Groceries")
        await state.moveTask(makeTask("c2", "Second"), toParent: nil, after: nil)
        await state.moveTask(makeTask("c1", "First"), toParent: "c2", after: nil)

        XCTAssertFalse(state.canCreateTaskList)
        XCTAssertNil(created)
        XCTAssertEqual(state.taskLists.map(\.id), ["list1", "list2"])
        XCTAssertEqual(state.tasks.map(\.id), ["c1", "c2"])
        XCTAssertNil(state.tasks.first?.parent)
        let mutations = await api.mutationCallCount
        let listsCreated = await api.createTaskListCallCount
        XCTAssertEqual(mutations, 0)
        XCTAssertEqual(listsCreated, 0)
    }

    /// Renaming and deleting a list are refused while it is read-only,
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

    /// Creating a list comes back once Google answers a refresh, even
    /// though the lists themselves are still the saved copy.
    func testCreatingAListComesBackAfterARefreshSucceeds() async {
        signIn()
        cacheStore.snapshot = savedSnapshot()
        await api.setOffline(true)
        let state = makeState()
        await state.bootstrapSignedInState()
        XCTAssertFalse(state.canCreateTaskList)

        await api.setOffline(false)
        await state.refreshTasks(in: state.primaryPane)

        XCTAssertNotNil(state.savedTasksDate)
        XCTAssertTrue(state.canCreateTaskList)
        let created = await state.createTaskList(title: "Groceries")
        XCTAssertNotNil(created)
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
        // tasks don't load. (Creating a list here, as this test once did, is
        // blocked while the lists are the saved copy.)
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
