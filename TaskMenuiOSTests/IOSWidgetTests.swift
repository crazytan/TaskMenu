import XCTest
@testable import TaskMenu

/// What the app does for its widget: opening what was tapped, taking over
/// tasks ticked without a connection, and the sample tasks of testing mode.
@MainActor
final class IOSWidgetTests: XCTestCase {
    private var directory: URL!
    private var store: TaskWidgetSnapshotStore!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("IOSWidgetTests-\(UUID().uuidString)")
        store = TaskWidgetSnapshotStore(directoryURL: directory)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Links

    func testATapOpensItsList() throws {
        let requests = OpenRequests()
        requests.open(try XCTUnwrap(TaskWidgetDeepLink.url(forListID: "l")))
        XCTAssertEqual(requests.target, .init(selection: .list("l")))
    }

    func testATapOpensItsView() throws {
        for view in FixedView.allCases {
            let requests = OpenRequests()
            requests.open(try XCTUnwrap(TaskWidgetDeepLink.url(for: view)))
            XCTAssertEqual(requests.target, .init(selection: .view(view.id)))
        }
    }

    func testOtherLinksOpenNothing() throws {
        let requests = OpenRequests()
        for link in ["https://example.com", "taskmenu://widget/list?id=", "taskmenu://settings"] {
            requests.open(try XCTUnwrap(URL(string: link)))
            XCTAssertNil(requests.target, link)
        }
    }

    // MARK: - What the app shares

    private func makeState(api: ServerTasksAPI) throws -> AppState {
        let suite = "IOSWidgetTests"
        let userDefaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        userDefaults.removePersistentDomain(forName: suite)
        let state = AppState(
            authService: GoogleAuthService(keychain: InMemoryKeychainService(), legacyKeychain: nil),
            api: api,
            userDefaults: userDefaults,
            dueDateNotificationService: TestDueDateNotificationService(),
            widgetSnapshotPublisher: TaskWidgetSnapshotPublisher(store: store),
            widgetPendingCompletions: store.pendingCompletions
        )
        state.isSignedIn = true
        state.googleAccountProfile = GoogleAccountProfile(email: "me@example.com")
        return state
    }

    private func makeAPI() -> ServerTasksAPI {
        ServerTasksAPI(
            taskLists: [OfflineEditTestCase.list("home", "Home")],
            tasksByListID: ["home": [
                OfflineEditTestCase.task("milk", "Milk"),
                OfflineEditTestCase.task("trip", "Trip", position: 1),
                OfflineEditTestCase.task("tickets", "Tickets", parent: "trip"),
            ]]
        )
    }

    func testTheWidgetCountsLikeTheListsScreen() async throws {
        let state = try makeState(api: makeAPI())
        await state.refreshEverything()

        let content = TaskWidgetTimelineLoader.cachedContent(
            listID: "home", listTitle: nil, sortOrder: .myOrder, rowBudget: 1, snapshot: store.read()
        )
        XCTAssertEqual(content.openTaskCount, 3)
        XCTAssertEqual(state.openTaskCount(ofListID: "home"), 3)
    }

    func testATaskTickedInTheWidgetOfflineIsSentByTheApp() async throws {
        let api = makeAPI()
        let state = try makeState(api: api)
        await state.refreshEverything()
        let outcome = await TaskWidgetCompletionCoordinator.complete(
            listID: "home", taskID: "trip", store: store, keychain: InMemoryKeychainService(), api: OfflineTestingWindowTasksAPI()
        )
        XCTAssertEqual(outcome.result, .queued)

        XCTAssertTrue(state.importWidgetCompletions())
        XCTAssertEqual(state.openTaskCount(ofListID: "home"), 1, "done here at once")
        await state.syncPendingEdits()

        let open = try await api.listTasks(listId: "home", showCompleted: true, showHidden: true).filter { !$0.isCompleted }
        XCTAssertEqual(open.map(\.id), ["milk"])
        XCTAssertTrue(store.pendingCompletions.read().isEmpty)
    }

    func testAChangeInTheWidgetIsSignalled() async {
        let signal = TaskWidgetChangeSignal(notificationName: "IOSWidgetTests.\(UUID().uuidString)")
        let changes = signal.changes()
        signal.post()
        var iterator = changes.makeAsyncIterator()
        let change: Void? = await iterator.next()
        XCTAssertNotNil(change)
    }

    // MARK: - Testing mode

    func testUnitTestsLeaveTheRealWidgetAlone() {
        XCTAssertNil(AppStateFactory.widgetStore(for: LaunchOptions()).directoryURL)
    }

    #if DEBUG
    private func seedSnapshot() throws {
        try store.write(TaskWidgetSnapshot(
            generatedAt: Date(), authentication: .signedIn, defaultListID: "work",
            lists: [TaskWidgetListSnapshot(id: "work", title: "Work", refreshedAt: .distantPast, tasks: [
                TaskWidgetTaskSnapshot(id: "report", title: "Report"),
                TaskWidgetTaskSnapshot(id: "chart", title: "Chart", parent: "report"),
            ])]
        ))
    }

    func testTickingASampleTaskTakesItAndItsSubtasksOffTheWidget() async throws {
        try seedSnapshot()
        let outcome = await TaskWidgetCompletionCoordinator.complete(
            listID: "work", taskID: "report", store: store, keychain: WidgetTestingKeychain(store: store),
            api: WidgetTestingAPI(store: store, isOffline: false)
        )
        XCTAssertEqual(outcome.result, .success)
        XCTAssertEqual(store.read().lists.first?.tasks, [])
    }

    func testAWidgetTooEarlyForTheSamplesLeavesThemToTheApp() async throws {
        try store.write(TaskWidgetSnapshot(
            generatedAt: Date(), authentication: .signedIn, defaultListID: "work",
            lists: [TaskWidgetListSnapshot(id: "work", title: "Work", tasks: [])]
        ))
        _ = await TaskWidgetTimelineLoader.loadLive(
            listID: "work", listTitle: nil, sortOrder: .myOrder, rowBudget: 3, store: store,
            keychain: WidgetTestingKeychain(store: store), api: WidgetTestingAPI(store: store, isOffline: false)
        )
        XCTAssertNil(store.read().lists.first?.refreshedAt, "still for the app to fill")
    }

    func testWithoutAConnectionASampleTickWaitsForTheApp() async throws {
        try seedSnapshot()
        let outcome = await TaskWidgetCompletionCoordinator.complete(
            listID: "work", taskID: "report", store: store, keychain: WidgetTestingKeychain(store: store),
            api: WidgetTestingAPI(store: store, isOffline: true)
        )
        XCTAssertEqual(outcome.result, .queued)
        XCTAssertEqual(store.pendingCompletions.pendingTaskIDs(inList: "work"), ["report", "chart"])
    }
    #endif
}
