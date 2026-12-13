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

    private func makeState() -> AppState {
        AppState(
            authService: GoogleAuthService(keychain: keychain, session: MockURLProtocol.mockSession()),
            api: api,
            userDefaults: userDefaults,
            dueDateNotificationService: TestDueDateNotificationService(),
            updateChecker: DisabledUpdateChecker(),
            widgetSnapshotPublisher: NoOpTaskWidgetSnapshotPublisher(),
            taskCacheStore: cacheStore,
            taskCacheSaveDelay: .zero,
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

    private func waitUntil(_ condition: @MainActor @escaping () -> Bool) async {
        for _ in 0..<50 {
            if condition() { return }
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

        // A commit to list1 while list2's placeholder is shown.
        await api.setOffline(false)
        _ = await state.createTaskList(title: "Errands")
        await waitUntil { self.cacheStore.saveCount > 0 }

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
    private(set) var listTaskListsCallCount = 0

    init(taskLists: [TaskList], tasksByListID: [String: [TaskItem]]) {
        self.taskLists = taskLists
        self.tasksByListID = tasksByListID
    }

    func setOffline(_ offline: Bool) {
        isOffline = offline
    }

    private func failIfOffline() throws {
        if isOffline {
            throw APIError.networkError(URLError(.notConnectedToInternet))
        }
    }

    func listTaskLists() async throws -> [TaskList] {
        listTaskListsCallCount += 1
        try failIfOffline()
        return taskLists
    }

    func createTaskList(title: String) async throws -> TaskList {
        try failIfOffline()
        let list = TaskList(id: "list-\(taskLists.count + 1)", title: title, selfLink: nil, updated: nil)
        taskLists.append(list)
        return list
    }

    func listTasks(listId: String, showCompleted: Bool, showHidden: Bool) async throws -> [TaskItem] {
        try failIfOffline()
        return tasksByListID[listId] ?? []
    }

    func createTask(listId: String, title: String, notes: String?, due: String?, parentId: String?) async throws -> TaskItem {
        try failIfOffline()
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
        try failIfOffline()
        return task
    }

    func deleteTask(listId: String, taskId: String) async throws {
        try failIfOffline()
        tasksByListID[listId]?.removeAll { $0.id == taskId }
    }

    func moveTask(
        listId: String,
        taskId: String,
        parentId: String?,
        previousTaskId: String?,
        destinationListId: String?
    ) async throws -> TaskItem {
        try failIfOffline()
        guard let task = tasksByListID[listId]?.first(where: { $0.id == taskId }) else {
            throw APIError.serverError(404, nil)
        }
        return task
    }
}
