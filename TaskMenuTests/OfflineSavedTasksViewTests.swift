import AppKit
import XCTest
@testable import TaskMenu

/// What the list page offers while it shows saved tasks offline (#17
/// review): no quick add, no completion circles, no editor, with the
/// "Offline, changes are unavailable" hint; all back after a load succeeds.
/// And the refresh button comes back after a refresh that fails slowly.
@MainActor
final class OfflineSavedTasksViewTests: XCTestCase {
    private var window: NSWindow?
    private var suiteName: String!

    override func tearDown() async throws {
        window?.close()
        window = nil
        if let suiteName { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
    }

    private func makeState(api: FlakyTasksAPI, savedLists: [TaskList] = [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)]) -> AppState {
        suiteName = "dev.crazytan.TaskMenu.tests.offlineview.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        let keychain = InMemoryKeychainService()
        try? keychain.save(key: Constants.Keychain.accessTokenKey, string: "test-access-token")
        try? keychain.save(key: Constants.Keychain.refreshTokenKey, string: "test-refresh-token")
        try? keychain.save(key: Constants.Keychain.expirationKey, string: String(Date().addingTimeInterval(3600).timeIntervalSince1970))
        let store = InMemoryTaskCacheStore()
        store.snapshot = TaskCacheSnapshot(
            accountEmail: nil,
            savedAt: Date().addingTimeInterval(-25 * 60),
            taskLists: savedLists,
            tasksByListID: ["list1": [FlakyTasksAPI.task("c1", "Saved task"), FlakyTasksAPI.task("c2", "Another")]]
        )
        return AppState(
            authService: GoogleAuthService(keychain: keychain, session: MockURLProtocol.mockSession()),
            api: api,
            userDefaults: defaults,
            dueDateNotificationService: TestDueDateNotificationService(),
            updateChecker: DisabledUpdateChecker(),
            widgetSnapshotPublisher: NoOpTaskWidgetSnapshotPublisher(),
            taskCacheStore: store,
            taskCacheSaveDelay: .zero
        )
    }

    private func makeList(_ state: AppState) -> TaskListAppKitViewController {
        let list = TaskListAppKitViewController(appState: state, pane: state.primaryPane, onOpenSettings: {}, onRequestClose: {})
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 520), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = list
        window.setContentSize(NSSize(width: 360, height: 520))
        window.layoutIfNeeded()
        self.window = window
        return list
    }

    private func wait(_ what: String, file: StaticString = #filePath, line: UInt = #line, until condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(2)
        while !condition() {
            if Date() > deadline {
                XCTFail("timed out waiting for \(what)", file: file, line: line)
                return
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func testSavedTasksShownOfflineOfferNoChangesUntilALoadSucceeds() async {
        let api = FlakyTasksAPI()
        await api.setOffline(true)
        let state = makeState(api: api)
        let list = makeList(state)
        await state.bootstrapSignedInState()
        await wait("the rows") { list.completionTogglesEnabled.count == 2 }
        await wait("the offline hint") { list.quickAddPlaceholder == AppState.offlineEditingHint }

        XCTAssertFalse(list.isQuickAddEnabled)
        XCTAssertEqual(list.quickAddPlaceholder, AppState.offlineEditingHint)
        XCTAssertEqual(list.completionTogglesEnabled, [false, false])
        XCTAssertFalse(list.canOpenTasks())

        await api.setOffline(false)
        await state.refreshForMenuPresentation()
        await wait("editing to come back") { list.isQuickAddEnabled }
        XCTAssertEqual(list.quickAddPlaceholder, "Add a task to Inbox")
        XCTAssertTrue(list.completionTogglesEnabled.allSatisfy { $0 })
        XCTAssertTrue(list.canOpenTasks())
    }

    /// After reconnecting, pressing Refresh is enough: quick add, the
    /// completion circles and the editor come back once the tasks load,
    /// without reopening the popover.
    func testRefreshAfterReconnectingEndsReadOnly() async {
        let api = FlakyTasksAPI()
        await api.setOffline(true)
        let state = makeState(api: api)
        let list = makeList(state)
        await state.bootstrapSignedInState()
        await wait("the offline hint") { list.quickAddPlaceholder == AppState.offlineEditingHint }
        XCTAssertFalse(list.isQuickAddEnabled)

        await api.setOffline(false)
        list.pressRefreshButton()
        await wait("quick add to come back") { list.isQuickAddEnabled }
        await wait("the fetched rows") { state.tasks.map(\.id) == ["t1", "t2"] }

        XCTAssertEqual(list.quickAddPlaceholder, "Add a task to Inbox")
        await wait("the completion circles") { list.completionTogglesEnabled == [true, true] }
        XCTAssertTrue(list.canOpenTasks())
    }

    /// The "…" menu's Rename and Delete are off while the pane's list is
    /// read-only, and come back with the rest once Refresh loads it.
    func testRenameAndDeleteListAreOffWhileReadOnly() async {
        let lists = [
            TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil),
            TaskList(id: "list2", title: "Work", selfLink: nil, updated: nil),
        ]
        let api = FlakyTasksAPI(lists: lists)
        await api.setOffline(true)
        let state = makeState(api: api, savedLists: lists)
        let list = makeList(state)
        await state.bootstrapSignedInState()
        await state.selectList("list2")
        await wait("the Work list") { self.menuItem(of: list, startingWith: "Work")?.state == .on }

        XCTAssertEqual(menuItem(of: list, startingWith: "Rename List")?.isEnabled, false)
        XCTAssertEqual(menuItem(of: list, startingWith: "Delete List")?.isEnabled, false)

        await api.setOffline(false)
        list.pressRefreshButton()
        await wait("quick add to come back") { list.isQuickAddEnabled }
        XCTAssertEqual(menuItem(of: list, startingWith: "Rename List")?.isEnabled, true)
        XCTAssertEqual(menuItem(of: list, startingWith: "Delete List")?.isEnabled, true)
    }

    /// The picker's New List… is off, saying why, while read-only, and
    /// comes back once Refresh reaches Google, before the lists themselves
    /// are fetched again.
    func testNewListIsOffWhileReadOnlyAndBackAfterRefresh() async {
        let api = FlakyTasksAPI()
        await api.setOffline(true)
        let state = makeState(api: api)
        let list = makeList(state)
        await state.bootstrapSignedInState()
        await wait("the offline hint") { menuItem(of: list, startingWith: "New List")?.subtitle == AppState.offlineEditingHint }

        XCTAssertEqual(menuItem(of: list, startingWith: "New List")?.isEnabled, false)

        await api.setOffline(false)
        list.pressRefreshButton()
        await wait("New List… to come back") { menuItem(of: list, startingWith: "New List")?.isEnabled == true }
        XCTAssertNil(menuItem(of: list, startingWith: "New List")?.subtitle)
        XCTAssertNotNil(state.savedTasksDate, "only the tasks were fetched")
    }

    private func menuItem(of list: TaskListAppKitViewController, startingWith prefix: String) -> NSMenuItem? {
        list.listPickerMenu?.items.first { $0.title.hasPrefix(prefix) }
    }

    func testTheRefreshButtonComesBackAfterASlowFailure() async {
        let api = FlakyTasksAPI()
        await api.setOffline(true, failureDelay: .milliseconds(200))
        let state = makeState(api: api)
        let list = makeList(state)
        await state.bootstrapSignedInState()

        let refresh = Task { await state.refreshTasks(in: state.primaryPane) }
        await wait("the refresh to start") { !list.isRefreshButtonEnabled }
        await refresh.value
        await wait("the refresh button to come back") { list.isRefreshButtonEnabled }
        XCTAssertFalse(state.primaryPane.isLoading)
    }
}

/// One list of saved tasks; every call fails with a network error while
/// offline, after `failureDelay` if set.
private actor FlakyTasksAPI: TasksAPIProtocol {
    private let lists: [TaskList]
    private var isOffline = false
    private var failureDelay: Duration?
    private var tasks = [task("t1", "Server task"), task("t2", "Second")]

    static func task(_ id: String, _ title: String) -> TaskItem {
        TaskItem(id: id, title: title, notes: nil, status: .needsAction, due: nil, selfLink: nil, parent: nil, position: nil, updated: nil)
    }

    init(lists: [TaskList] = [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)]) {
        self.lists = lists
    }

    func setOffline(_ offline: Bool, failureDelay: Duration? = nil) {
        isOffline = offline
        self.failureDelay = failureDelay
    }

    private func failIfOffline() async throws {
        guard isOffline else { return }
        if let failureDelay { try? await Task.sleep(for: failureDelay) }
        throw APIError.networkError(URLError(.timedOut))
    }

    func listTaskLists() async throws -> [TaskList] {
        try await failIfOffline()
        return lists
    }
    func createTaskList(title: String) async throws -> TaskList {
        try await failIfOffline()
        return TaskList(id: "list2", title: title, selfLink: nil, updated: nil)
    }
    func renameTaskList(listId: String, title: String) async throws -> TaskList {
        try await failIfOffline()
        return TaskList(id: listId, title: title, selfLink: nil, updated: nil)
    }
    func deleteTaskList(listId: String) async throws {
        try await failIfOffline()
    }
    func listTasks(listId: String, showCompleted: Bool, showHidden: Bool) async throws -> [TaskItem] {
        try await failIfOffline()
        return tasks
    }
    func createTask(listId: String, title: String, notes: String?, due: String?, parentId: String?) async throws -> TaskItem {
        try await failIfOffline()
        return Self.task(UUID().uuidString, title)
    }
    func updateTask(listId: String, taskId: String, task: TaskItem) async throws -> TaskItem {
        try await failIfOffline()
        return task
    }
    func deleteTask(listId: String, taskId: String) async throws {
        try await failIfOffline()
    }
    func moveTask(listId: String, taskId: String, parentId: String?, previousTaskId: String?, destinationListId: String?) async throws -> TaskItem {
        try await failIfOffline()
        return Self.task(taskId, "Moved")
    }
}
