import XCTest
@testable import TaskMenu

/// Tests for AppState behavior: toggleTask, refreshTasks, cache management, error handling.
/// Uses MockURLProtocol to simulate API responses without hitting the network.
/// Uses MockURLProtocol.requestLog to inspect requests (avoids captured var issues with Swift 6 concurrency).
@MainActor
final class AppStateBehaviorTests: XCTestCase {
    nonisolated(unsafe) private static var capturedCreateTaskListBody: Data?
    private var keychain: InMemoryKeychainService!
    private var state: AppState!
    private var userDefaults: UserDefaults!
    private var userDefaultsSuiteName: String!
    private var dueDateNotificationService: TestDueDateNotificationService!

    override func setUp() async throws {
        MockURLProtocol.reset()

        keychain = InMemoryKeychainService()
        userDefaultsSuiteName = "dev.crazytan.TaskMenu.tests.appstate.behavior.\(UUID().uuidString)"
        userDefaults = UserDefaults(suiteName: userDefaultsSuiteName)
        userDefaults.removePersistentDomain(forName: userDefaultsSuiteName)
        dueDateNotificationService = TestDueDateNotificationService()
        // Pre-load valid tokens so validAccessToken() returns immediately
        try? keychain.save(key: Constants.Keychain.accessTokenKey, string: "test-access-token")
        try? keychain.save(key: Constants.Keychain.refreshTokenKey, string: "test-refresh-token")
        let futureExpiration = String(Date().addingTimeInterval(3600).timeIntervalSince1970)
        try? keychain.save(key: Constants.Keychain.expirationKey, string: futureExpiration)

        let session = MockURLProtocol.mockSession()
        let authService = GoogleAuthService(keychain: keychain, session: session)
        let api = GoogleTasksAPI(authService: authService, session: session)
        state = AppState(
            authService: authService,
            api: api,
            userDefaults: userDefaults,
            dueDateNotificationService: dueDateNotificationService
        )
    }

    override func tearDown() async throws {
        MockURLProtocol.reset()
        try? keychain.deleteAll()
        if let userDefaultsSuiteName {
            userDefaults.removePersistentDomain(forName: userDefaultsSuiteName)
        }
        userDefaults = nil
        userDefaultsSuiteName = nil
        dueDateNotificationService = nil
    }

    // MARK: - Helpers

    private func makeTask(
        id: String = "t1",
        title: String = "Test",
        status: TaskItem.TaskStatus = .needsAction,
        parent: String? = nil,
        position: String? = nil
    ) -> TaskItem {
        TaskItem(
            id: id,
            title: title,
            notes: nil,
            status: status,
            due: nil,
            selfLink: nil,
            parent: parent,
            position: position,
            updated: nil
        )
    }

    private func stubResponse(statusCode: Int = 200, json: String) {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: statusCode, httpVersion: nil, headerFields: nil)!
            return (response, json.data(using: .utf8)!)
        }
    }

    private func makeState(
        api: any TasksAPIProtocol,
        menuBarCountRefreshInterval: Duration = .seconds(300),
        currentDate: @escaping @Sendable () -> Date = { Date() }
    ) -> AppState {
        let authService = GoogleAuthService(keychain: keychain, session: MockURLProtocol.mockSession())
        return AppState(
            authService: authService,
            api: api,
            userDefaults: userDefaults,
            dueDateNotificationService: dueDateNotificationService,
            currentDate: currentDate,
            menuBarCountRefreshInterval: menuBarCountRefreshInterval
        )
    }

    private func waitUntil(_ condition: @MainActor @escaping () -> Bool) async {
        for _ in 0..<50 {
            if condition() { return }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func waitUntil(_ condition: @escaping () async -> Bool) async {
        for _ in 0..<50 {
            if await condition() { return }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    // MARK: - toggleTask: Optimistic Update

    func testToggleTaskCompletesSuccessfully() async {
        state.selectedListId = "list1"
        state.tasks = [makeTask()]

        stubResponse(json: #"{"id":"t1","title":"Test","status":"completed"}"#)

        await state.toggleTask(state.tasks[0])

        XCTAssertTrue(state.tasks[0].isCompleted)
        XCTAssertNil(state.errorMessage)
    }

    func testToggleTaskUncompletesSuccessfully() async {
        state.selectedListId = "list1"
        state.tasks = [makeTask(status: .completed)]

        stubResponse(json: #"{"id":"t1","title":"Test","status":"needsAction"}"#)

        await state.toggleTask(state.tasks[0])

        XCTAssertFalse(state.tasks[0].isCompleted)
        XCTAssertNil(state.errorMessage)
    }

    // MARK: - toggleTask: Subtask Cascade

    func testToggleTaskCompletingParentCascadesToIncompleteSubtasks() async {
        state.selectedListId = "list1"
        state.tasks = [
            makeTask(id: "parent"),
            makeTask(id: "child-open", parent: "parent"),
            makeTask(id: "child-done", status: .completed, parent: "parent")
        ]

        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json: String
            if request.url!.absoluteString.contains("/tasks/parent") {
                json = #"{"id":"parent","title":"Test","status":"completed"}"#
            } else {
                json = #"{"id":"child-open","title":"Test","status":"completed","parent":"parent"}"#
            }
            return (response, json.data(using: .utf8)!)
        }

        await state.toggleTask(state.tasks[0])

        XCTAssertTrue(state.tasks.allSatisfy(\.isCompleted))
        XCTAssertNil(state.errorMessage)
        // Parent is patched first, then the cascaded child; already-completed child is untouched.
        let patchedURLs = MockURLProtocol.requestLog.compactMap { $0.url?.absoluteString }
        XCTAssertEqual(patchedURLs.count, 2)
        XCTAssertTrue(patchedURLs[0].contains("/tasks/parent"))
        XCTAssertTrue(patchedURLs[1].contains("/tasks/child-open"))
    }

    func testToggleTaskParentFailureRevertsCascadeAndSkipsChildUpdates() async {
        state.selectedListId = "list1"
        state.tasks = [
            makeTask(id: "parent"),
            makeTask(id: "child-open", parent: "parent")
        ]

        stubResponse(statusCode: 500, json: #"{"error":"Internal Server Error"}"#)

        await state.toggleTask(state.tasks[0])

        XCTAssertFalse(state.tasks[0].isCompleted)
        XCTAssertFalse(state.tasks[1].isCompleted)
        XCTAssertNotNil(state.errorMessage)
        XCTAssertEqual(MockURLProtocol.requestLog.count, 1)
    }

    func testToggleTaskUncompletingParentDoesNotCascade() async {
        state.selectedListId = "list1"
        state.tasks = [
            makeTask(id: "parent", status: .completed),
            makeTask(id: "child-done", status: .completed, parent: "parent")
        ]

        stubResponse(json: #"{"id":"parent","title":"Test","status":"needsAction"}"#)

        await state.toggleTask(state.tasks[0])

        XCTAssertFalse(state.tasks[0].isCompleted)
        XCTAssertTrue(state.tasks[1].isCompleted)
        XCTAssertEqual(MockURLProtocol.requestLog.count, 1)
    }

    // MARK: - toggleTask: Revert on Failure

    func testToggleTaskRevertsOnServerError() async {
        state.selectedListId = "list1"
        let task = makeTask()
        state.tasks = [task]

        stubResponse(statusCode: 500, json: #"{"error":"Internal Server Error"}"#)

        await state.toggleTask(task)

        // Should revert to original needsAction status
        XCTAssertFalse(state.tasks[0].isCompleted)
        XCTAssertEqual(state.tasks[0].status, .needsAction)
        XCTAssertNotNil(state.errorMessage)
        XCTAssertTrue(state.errorMessage!.contains("500"))
    }

    func testToggleTaskRevertsCompletedTaskOnFailure() async {
        state.selectedListId = "list1"
        let task = makeTask(status: .completed)
        state.tasks = [task]

        stubResponse(statusCode: 500, json: "")

        await state.toggleTask(task)

        // Should revert to original completed status
        XCTAssertTrue(state.tasks[0].isCompleted)
    }

    // MARK: - toggleTask: Cache Management

    func testToggleTaskCompletingKeepsTaskInList() async {
        state.selectedListId = "list1"
        let task = makeTask()
        state.tasks = [task]

        stubResponse(json: #"{"id":"t1","title":"Test","status":"completed"}"#)

        await state.toggleTask(task)

        XCTAssertTrue(state.tasks.contains(where: { $0.id == "t1" && $0.isCompleted }))
    }

    func testToggleTaskRemovesFromCacheWhenUncompleting() async {
        state.selectedListId = "list1"
        let task = makeTask(id: "t1", status: .completed)
        state.tasks = [task]

        stubResponse(json: #"{"id":"t1","title":"Test","status":"needsAction"}"#)

        await state.toggleTask(task)

        XCTAssertFalse(state.tasks[0].isCompleted)
    }

    func testToggleTaskPreventsDuplicateCacheEntries() async {
        state.selectedListId = "list1"
        let task = makeTask()
        state.tasks = [task]

        // Toggle to completed
        stubResponse(json: #"{"id":"t1","title":"Test","status":"completed"}"#)
        await state.toggleTask(task)

        // Toggle back
        stubResponse(json: #"{"id":"t1","title":"Test","status":"needsAction"}"#)
        await state.toggleTask(state.tasks[0])

        // Toggle to completed again
        stubResponse(json: #"{"id":"t1","title":"Test","status":"completed"}"#)
        await state.toggleTask(state.tasks[0])

        // Task should appear exactly once
        let matchingTasks = state.tasks.filter { $0.id == "t1" }
        XCTAssertEqual(matchingTasks.count, 1)
    }

    // MARK: - toggleTask: Guard

    func testToggleTaskWithNoSelectedListDoesNothing() async {
        state.selectedListId = nil
        let task = makeTask()
        state.tasks = [task]

        await state.toggleTask(task)

        // Task should remain unchanged
        XCTAssertFalse(state.tasks[0].isCompleted)
    }

    // MARK: - refreshTasks: Always Fresh

    func testRefreshTasksFetchesFresh() async {
        state.selectedListId = "list1"
        state.taskLists = [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)]

        stubResponse(json: #"{"items":[{"id":"t1","title":"Task","status":"needsAction"},{"id":"t2","title":"Done","status":"completed"}]}"#)

        await state.refreshTasks()

        XCTAssertEqual(state.tasks.count, 2)
        XCTAssertFalse(state.isLoading)
    }

    func testRefreshTasksGuardWithNoSelectedList() async {
        state.selectedListId = nil

        await state.refreshTasks()

        XCTAssertTrue(state.tasks.isEmpty)
        XCTAssertFalse(state.isLoading)
    }

    // MARK: - createTaskList

    /// `POST …/users/@me/lists` creates the list and its JSON body is captured
    /// in `capturedCreateTaskListBody`; a fetch for the new list's tasks is
    /// empty; every other request (a switch back to list1) is served by
    /// `otherJSON`.
    private func stubCreateTaskListResponses(
        createStatusCode: Int = 200,
        createJSON: String = #"{"id":"list-new","title":"Errands"}"#,
        otherJSON: String = #"{"items":[]}"#
    ) {
        Self.capturedCreateTaskListBody = nil
        MockURLProtocol.requestHandler = { request in
            let path = request.url?.path ?? ""
            let response = { (status: Int) in
                HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            }
            if request.httpMethod == "POST", path.hasSuffix("/users/@me/lists") {
                Self.capturedCreateTaskListBody = requestBodyData(from: request)
                return (response(createStatusCode), Data(createJSON.utf8))
            }
            if path.contains("/lists/list-new/") {
                return (response(200), Data(#"{"items":[]}"#.utf8))
            }
            return (response(200), Data(otherJSON.utf8))
        }
    }

    func testCreateTaskListAppendsSelectsAndLoadsTheNewList() async throws {
        state.isSignedIn = true
        state.taskLists = [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)]
        state.selectedListId = "list1"
        state.tasks = [makeTask()]
        stubCreateTaskListResponses(otherJSON: #"{"items":[{"id":"t1","title":"Test","status":"needsAction"}]}"#)

        let created = await state.createTaskList(title: "  Errands ")

        XCTAssertEqual(created?.id, "list-new")
        XCTAssertEqual(state.taskLists.map(\.id), ["list1", "list-new"])
        XCTAssertEqual(state.selectedListId, "list-new")
        XCTAssertTrue(state.tasks.isEmpty)
        XCTAssertNil(state.errorMessage)

        XCTAssertEqual(MockURLProtocol.requestLog.filter { $0.httpMethod == "POST" }.count, 1)
        let body = try XCTUnwrap(Self.capturedCreateTaskListBody)
        XCTAssertEqual(try JSONSerialization.jsonObject(with: body) as? [String: String], ["title": "Errands"])
        let paths = MockURLProtocol.requestLog.compactMap { $0.url?.path }
        XCTAssertEqual(paths.count, 2)
        XCTAssertTrue(paths[0].hasSuffix("/users/@me/lists"), paths[0])
        XCTAssertTrue(paths[1].contains("/lists/list-new/tasks"), paths[1])

        // Switching back goes through the normal cache/refresh path.
        await state.selectList("list1")
        XCTAssertEqual(state.selectedListId, "list1")
        XCTAssertEqual(state.tasks.map(\.id), ["t1"])
    }

    func testCreateTaskListIgnoresBlankTitle() async {
        state.isSignedIn = true
        state.taskLists = [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)]
        state.selectedListId = "list1"
        stubCreateTaskListResponses()

        let created = await state.createTaskList(title: "   ")

        XCTAssertNil(created)
        XCTAssertTrue(MockURLProtocol.requestLog.isEmpty)
        XCTAssertEqual(state.taskLists.map(\.id), ["list1"])
        XCTAssertEqual(state.selectedListId, "list1")
    }

    func testCreateTaskListFailureSetsErrorAndKeepsSelection() async {
        state.isSignedIn = true
        state.taskLists = [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)]
        state.selectedListId = "list1"
        state.tasks = [makeTask()]
        stubCreateTaskListResponses(createStatusCode: 500, createJSON: "boom")

        let created = await state.createTaskList(title: "Errands")

        XCTAssertNil(created)
        XCTAssertEqual(state.errorMessage?.hasPrefix("Server error 500"), true)
        XCTAssertEqual(state.taskLists.map(\.id), ["list1"])
        XCTAssertEqual(state.selectedListId, "list1")
        XCTAssertEqual(state.tasks.map(\.id), ["t1"])
    }

    func testCreateTaskListResultIsDiscardedAfterSignOut() async {
        let api = DelayedTasksAPI(
            taskLists: [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)],
            tasksByListID: ["list1": []]
        )
        await api.setCreateTaskListDelay(.milliseconds(200))
        let state = makeState(api: api)
        state.isSignedIn = true
        state.taskLists = [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)]
        state.selectedListId = "list1"

        let creation = Task { await state.createTaskList(title: "Errands") }
        // Sign out only once the request is in flight, so the guard under test
        // is the one after the await, not the entry guard.
        await waitUntil { await api.createTaskListCallCount == 1 }
        XCTAssertTrue(state.isSignedIn)
        state.signOut()
        let created = await creation.value

        XCTAssertNil(created)
        XCTAssertFalse(state.isSignedIn)
        XCTAssertTrue(state.taskLists.isEmpty)
        XCTAssertNil(state.selectedListId)
        XCTAssertNil(state.errorMessage)
    }

    func testCreateTaskListDoesNothingWhenSignedOut() async {
        state.isSignedIn = false
        stubCreateTaskListResponses()

        let created = await state.createTaskList(title: "Errands")

        XCTAssertNil(created)
        XCTAssertTrue(MockURLProtocol.requestLog.isEmpty)
        XCTAssertTrue(state.taskLists.isEmpty)
    }

    // MARK: - selectList: Per-list Cache

    func testSelectListLoadsFreshListWithoutReusingPreviousListCache() async {
        state.selectedListId = "list1"

        // Initial load for list1
        stubResponse(json: #"{"items":[{"id":"t1","title":"List1 Task","status":"needsAction"}]}"#)
        await state.refreshTasks()

        // Reset log, then select list2
        MockURLProtocol.requestLog = []
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = #"{"items":[{"id":"t3","title":"List2 Active","status":"needsAction"},{"id":"t4","title":"List2 Done","status":"completed"}]}"#
            return (response, json.data(using: .utf8)!)
        }

        await state.selectList("list2")

        // Should fetch the new list directly instead of showing list1's cached tasks.
        XCTAssertEqual(MockURLProtocol.requestLog.count, 1)
        XCTAssertEqual(state.selectedListId, "list2")
        XCTAssertFalse(state.tasks.contains(where: { $0.id == "t1" }))
        XCTAssertTrue(state.tasks.contains(where: { $0.id == "t3" }))
    }

    func testSelectListShowsCachedTasksBeforeRefreshCompletes() async {
        let cachedList1Task = makeTask(id: "list1-cached", title: "Cached List 1")
        let freshList1Task = makeTask(id: "list1-fresh", title: "Fresh List 1")
        let list2Task = makeTask(id: "list2-task", title: "List 2")
        let api = DelayedTasksAPI(
            taskLists: [
                TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil),
                TaskList(id: "list2", title: "Work", selfLink: nil, updated: nil),
            ],
            tasksByListID: [
                "list1": [cachedList1Task],
                "list2": [list2Task],
            ]
        )
        let state = makeState(api: api)
        state.taskLists = [
            TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil),
            TaskList(id: "list2", title: "Work", selfLink: nil, updated: nil),
        ]

        state.selectedListId = "list1"
        await state.refreshTasks()
        state.selectedListId = "list2"
        await state.refreshTasks()

        await api.setTasks([freshList1Task], for: "list1")
        await api.setDelay(.milliseconds(100), for: "list1")

        let switchTask = Task { await state.selectList("list1") }
        await Task.yield()

        XCTAssertEqual(state.selectedListId, "list1")
        XCTAssertEqual(state.tasks.map(\.id), ["list1-cached"])

        await switchTask.value

        XCTAssertEqual(state.tasks.map(\.id), ["list1-fresh"])
    }

    func testStaleTaskRefreshDoesNotOverwriteCurrentSelection() async {
        let api = DelayedTasksAPI(
            taskLists: [
                TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil),
                TaskList(id: "list2", title: "Work", selfLink: nil, updated: nil),
            ],
            tasksByListID: [
                "list1": [makeTask(id: "list1-fresh", title: "Fresh List 1")],
                "list2": [makeTask(id: "list2-current", title: "Current List 2")],
            ],
            delaysByListID: ["list1": .milliseconds(100)]
        )
        let state = makeState(api: api)
        state.taskLists = [
            TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil),
            TaskList(id: "list2", title: "Work", selfLink: nil, updated: nil),
        ]
        state.selectedListId = "list1"
        state.tasks = [makeTask(id: "list1-stale", title: "Stale List 1")]

        let staleRefreshTask = Task { await state.refreshTasks() }
        await Task.yield()

        await state.selectList("list2")
        await staleRefreshTask.value

        XCTAssertEqual(state.selectedListId, "list2")
        XCTAssertEqual(state.tasks.map(\.id), ["list2-current"])
    }

    // MARK: - signIn / signOut State Transitions

    func testSignOutClearsAllStateIncludingCache() {
        state.taskLists = [TaskList(id: "l1", title: "Work", selfLink: nil, updated: nil)]
        state.selectedListId = "l1"
        state.tasks = [makeTask(), makeTask(id: "t2", status: .completed)]

        state.signOut()

        XCTAssertFalse(state.isSignedIn)
        XCTAssertTrue(state.taskLists.isEmpty)
        XCTAssertTrue(state.tasks.isEmpty)
        XCTAssertNil(state.selectedListId)
        XCTAssertNil(state.errorMessage)
    }

    func testSignOutAfterSignInResetsEverything() throws {
        XCTAssertTrue(state.isSignedIn) // Pre-loaded tokens

        state.signOut()

        XCTAssertFalse(state.isSignedIn)
    }

    // MARK: - Error Handling

    func testHandleErrorUnauthorizedSignsOut() async {
        state.selectedListId = "list1"
        state.tasks = [makeTask()]

        stubResponse(statusCode: 401, json: "")

        await state.toggleTask(state.tasks[0])

        // 401 should trigger signOut
        XCTAssertFalse(state.isSignedIn)
        XCTAssertTrue(state.tasks.isEmpty)
        XCTAssertNotNil(state.errorMessage)
        XCTAssertTrue(state.errorMessage!.contains("Session expired"))
    }

    func testMissingTasksScopeAtBootstrapSignsOutAndExplainsRecovery() async throws {
        stubResponse(statusCode: 403, json: #"{"error":{"code":403,"details":[{"@type":"type.googleapis.com/google.rpc.ErrorInfo","reason":"ACCESS_TOKEN_SCOPE_INSUFFICIENT","domain":"googleapis.com"}]}}"#)

        await state.bootstrapSignedInState()

        XCTAssertFalse(state.isSignedIn)
        XCTAssertTrue(state.tasks.isEmpty)
        XCTAssertTrue(state.taskLists.isEmpty)
        XCTAssertEqual(state.errorMessage, GoogleAuthError.missingTasksPermission.localizedDescription)
        XCTAssertNil(try keychain.readString(key: Constants.Keychain.refreshTokenKey))
        XCTAssertNil(try keychain.readString(key: Constants.Keychain.accessTokenKey))
    }

    func testUnrelatedForbiddenErrorPreservesSession() async throws {
        stubResponse(statusCode: 403, json: #"{"error":{"code":403,"errors":[{"domain":"usageLimits","reason":"dailyLimitExceeded"}]}}"#)

        await state.bootstrapSignedInState()

        XCTAssertTrue(state.isSignedIn)
        XCTAssertEqual(try keychain.readString(key: Constants.Keychain.refreshTokenKey), "test-refresh-token")
        XCTAssertTrue(state.errorMessage?.contains("403") == true)
    }

    func testHandleErrorServerErrorSetsMessage() async {
        state.selectedListId = "list1"

        stubResponse(statusCode: 503, json: #"Service Unavailable"#)

        await state.refreshTasks()

        XCTAssertNotNil(state.errorMessage)
        XCTAssertTrue(state.errorMessage!.contains("503"))
    }

    func testHandleErrorDecodingErrorSetsMessage() async {
        state.selectedListId = "list1"

        stubResponse(json: "not valid json {{{")

        await state.refreshTasks()

        XCTAssertNotNil(state.errorMessage)
        XCTAssertTrue(state.errorMessage!.contains("parse"))
    }

    func testHandleErrorNetworkErrorSetsMessage() async {
        state.selectedListId = "list1"

        MockURLProtocol.requestHandler = { _ in
            throw URLError(.notConnectedToInternet)
        }

        await state.refreshTasks()

        XCTAssertNotNil(state.errorMessage)
        XCTAssertTrue(state.errorMessage!.contains("Network error"))
    }

    // MARK: - addTask

    func testAddTaskInsertsAtBeginning() async {
        state.selectedListId = "list1"
        state.tasks = [makeTask(id: "existing")]

        stubResponse(json: #"{"id":"new1","title":"New Task","status":"needsAction"}"#)

        await state.addTask(title: "New Task")

        XCTAssertEqual(state.tasks.count, 2)
        XCTAssertEqual(state.tasks[0].id, "new1")
        XCTAssertEqual(state.tasks[0].title, "New Task")
    }

    func testAddTaskReturnsCreatedTask() async {
        state.selectedListId = "list1"

        stubResponse(json: #"{"id":"new1","title":"New Task","status":"needsAction"}"#)

        let created = await state.addTask(title: "New Task")

        XCTAssertEqual(created?.id, "new1")
    }

    func testAddTaskReturnsNilOnFailure() async {
        state.selectedListId = "list1"

        stubResponse(statusCode: 500, json: "")

        let created = await state.addTask(title: "New Task")

        XCTAssertNil(created)
        XCTAssertTrue(state.tasks.isEmpty)
        XCTAssertNotNil(state.errorMessage)
    }

    // MARK: - addSubtask

    /// A right-click "Add Subtask" hits `tasks.insert` with a parent and no
    /// `previous`, which Google stores as the first child while renumbering
    /// the siblings. The response only carries the new task's position, so it
    /// ties with the former first child's stale position; the subtask still
    /// has to show up first, where the server (and a refresh) put it.
    func testAddSubtaskShowsNewSubtaskFirstDespiteStaleSiblingPositions() async {
        state.selectedListId = "list1"
        state.tasks = [
            makeTask(id: "parent", position: "00000000000000000000"),
            makeTask(id: "child-a", parent: "parent", position: "00000000000000000000"),
            makeTask(id: "child-b", parent: "parent", position: "00000000000000000001"),
            makeTask(id: "other", position: "00000000000000000001"),
        ]

        stubResponse(json: #"{"id":"new","title":"New Sub","status":"needsAction","parent":"parent","position":"00000000000000000000"}"#)

        let created = await state.addSubtask(title: "New Sub", parentId: "parent")

        XCTAssertEqual(created?.id, "new")
        XCTAssertEqual(state.subtasks(of: "parent").map(\.id), ["new", "child-a", "child-b"])
        XCTAssertEqual(state.rootTasks.map(\.id), ["parent", "other"])
        XCTAssertNil(state.errorMessage)

        let request = MockURLProtocol.requestLog.last
        XCTAssertEqual(request?.httpMethod, "POST")
        XCTAssertEqual(request?.url?.query, "parent=parent")
    }

    func testAddSubtaskFilesTaskUnderRequestedParent() async {
        state.selectedListId = "list1"
        state.tasks = [makeTask(id: "parent", position: "00000000000000000000")]

        stubResponse(json: #"{"id":"new","title":"New Sub","status":"needsAction","position":"00000000000000000000"}"#)

        await state.addSubtask(title: "New Sub", parentId: "parent")

        XCTAssertEqual(state.subtasks(of: "parent").map(\.id), ["new"])
        XCTAssertEqual(state.rootTasks.map(\.id), ["parent"])
        XCTAssertEqual(state.tasks.map(\.id), ["parent", "new"])
    }

    func testAddSubtaskReturnsNilOnFailureAndLeavesTasksAlone() async {
        state.selectedListId = "list1"
        state.tasks = [
            makeTask(id: "parent", position: "00000000000000000000"),
            makeTask(id: "child-a", parent: "parent", position: "00000000000000000000"),
        ]

        stubResponse(statusCode: 500, json: "")

        let created = await state.addSubtask(title: "New Sub", parentId: "parent")

        XCTAssertNil(created)
        XCTAssertEqual(state.subtasks(of: "parent").map(\.id), ["child-a"])
        XCTAssertNotNil(state.errorMessage)
    }

    // MARK: - deleteTask

    func testDeleteTaskRemovesFromTasksAndCache() async {
        state.selectedListId = "list1"
        state.taskLists = [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)]
        state.tasks = [makeTask(id: "t1"), makeTask(id: "t2", status: .completed)]

        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }

        await state.deleteTask(state.tasks[1]) // delete t2

        XCTAssertEqual(state.tasks.count, 1)
        XCTAssertEqual(state.tasks[0].id, "t1")
        await state.waitForNotificationWork()
        let removedTaskIDs = await dueDateNotificationService.removedTaskIDs
        let removedListIDs = await dueDateNotificationService.removedListIDs
        XCTAssertEqual(removedTaskIDs, [["t2"]])
        XCTAssertEqual(removedListIDs, ["list1"])
    }

    // MARK: - updateTask

    func testUpdateTaskReplacesInTasksArray() async {
        state.selectedListId = "list1"
        var task = makeTask()
        task.title = "Updated Title"
        state.tasks = [makeTask()]

        stubResponse(json: #"{"id":"t1","title":"Updated Title","status":"needsAction"}"#)

        await state.updateTask(task)

        XCTAssertEqual(state.tasks[0].title, "Updated Title")
    }

    func testUpdateTaskStoresServerDueDateResponse() async {
        state.selectedListId = "list1"
        var task = makeTask()
        task.due = "2026-04-01T00:00:00.000Z"
        state.tasks = [makeTask()]

        stubResponse(json: #"{"id":"t1","title":"Test","status":"needsAction","due":"2026-04-02T00:00:00.000Z"}"#)

        await state.updateTask(task)

        XCTAssertEqual(state.tasks[0].due, "2026-04-02T00:00:00.000Z")
    }

    func testUpdateTaskStoresClearedServerDueDateResponse() async {
        state.selectedListId = "list1"
        var existingTask = makeTask()
        existingTask.due = "2026-04-01T00:00:00.000Z"
        var updatedTask = existingTask
        updatedTask.clearDueDate()
        state.tasks = [existingTask]

        stubResponse(json: #"{"id":"t1","title":"Test","status":"needsAction"}"#)

        await state.updateTask(updatedTask)

        XCTAssertNil(state.tasks[0].due)
        XCTAssertNil(state.tasks[0].dueDate)
    }

    // MARK: - loadTaskLists

    func testLoadTaskListsAutoSelectsFirstList() async {
        MockURLProtocol.requestHandler = { request in
            let url = request.url!.absoluteString
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!

            if url.contains("/users/@me/lists") {
                let json = #"{"items":[{"id":"l1","title":"My Tasks"},{"id":"l2","title":"Work"}]}"#
                return (response, json.data(using: .utf8)!)
            } else {
                return (response, #"{"items":[]}"#.data(using: .utf8)!)
            }
        }

        await state.loadTaskLists()

        XCTAssertEqual(state.taskLists.count, 2)
        XCTAssertEqual(state.selectedListId, "l1")
        XCTAssertFalse(state.isLoading)
    }

    func testLoadTaskListsPreservesExistingSelection() async {
        state.selectedListId = "l2"

        MockURLProtocol.requestHandler = { request in
            let url = request.url!.absoluteString
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!

            if url.contains("/users/@me/lists") {
                let json = #"{"items":[{"id":"l1","title":"My Tasks"},{"id":"l2","title":"Work"}]}"#
                return (response, json.data(using: .utf8)!)
            } else {
                return (response, #"{"items":[]}"#.data(using: .utf8)!)
            }
        }

        await state.loadTaskLists()

        // Should keep l2 selected since selectedListId was already set
        XCTAssertEqual(state.selectedListId, "l2")
    }

    // MARK: - launch bootstrap

    func testBootstrapSignedInStateLoadsListsAndTasksOnLaunch() async {
        state.isSignedIn = true

        MockURLProtocol.requestHandler = { request in
            let url = request.url!.absoluteString
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!

            if url.contains("/users/@me/lists") {
                let json = #"{"items":[{"id":"l1","title":"My Tasks"}]}"#
                return (response, json.data(using: .utf8)!)
            } else {
                let json = #"{"items":[{"id":"t1","title":"Launch Task","status":"needsAction"}]}"#
                return (response, json.data(using: .utf8)!)
            }
        }

        await state.bootstrapSignedInState()

        XCTAssertEqual(state.selectedListId, "l1")
        XCTAssertEqual(state.tasks.map(\.id), ["t1"])
        XCTAssertTrue(state.hasCompletedInitialTaskLoad)
        XCTAssertFalse(state.isShowingInitialTaskLoad)
    }

    func testBootstrapSignedInStateDoesNothingWhenSignedOut() async {
        state.isSignedIn = false

        await state.bootstrapSignedInState()

        XCTAssertTrue(MockURLProtocol.requestLog.isEmpty)
        XCTAssertFalse(state.hasCompletedInitialTaskLoad)
    }

    // MARK: - refreshForMenuPresentation

    func testRefreshForMenuPresentationLoadsListsWhenEmpty() async {
        state.isSignedIn = true

        MockURLProtocol.requestHandler = { request in
            let url = request.url!.absoluteString
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!

            if url.contains("/users/@me/lists") {
                let json = #"{"items":[{"id":"l1","title":"My Tasks"}]}"#
                return (response, json.data(using: .utf8)!)
            } else {
                let json = #"{"items":[{"id":"t1","title":"Fresh Task","status":"needsAction"}]}"#
                return (response, json.data(using: .utf8)!)
            }
        }

        await state.refreshForMenuPresentation()

        XCTAssertEqual(state.selectedListId, "l1")
        XCTAssertEqual(state.taskLists.map(\.id), ["l1"])
        XCTAssertEqual(state.tasks.map(\.title), ["Fresh Task"])
        XCTAssertEqual(MockURLProtocol.requestLog.count, 2)
    }

    func testRefreshForMenuPresentationRefreshesSelectedListWhenListsAlreadyLoaded() async {
        state.isSignedIn = true
        state.taskLists = [TaskList(id: "l1", title: "My Tasks", selfLink: nil, updated: nil)]
        state.selectedListId = "l1"
        state.tasks = [makeTask(id: "stale", title: "Stale Task")]

        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = #"{"items":[{"id":"fresh","title":"Fresh Task","status":"needsAction"}]}"#
            return (response, json.data(using: .utf8)!)
        }

        await state.refreshForMenuPresentation()

        XCTAssertEqual(state.tasks.map(\.id), ["fresh"])
        XCTAssertFalse(MockURLProtocol.requestLog.contains { $0.url?.absoluteString.contains("/users/@me/lists") == true })
        XCTAssertEqual(MockURLProtocol.requestLog.count, 1)
    }

    func testRefreshForMenuPresentationDoesNothingWhenSignedOut() async {
        state.isSignedIn = false
        state.taskLists = [TaskList(id: "l1", title: "My Tasks", selfLink: nil, updated: nil)]
        state.selectedListId = "l1"
        state.tasks = [makeTask(id: "existing")]

        await state.refreshForMenuPresentation()

        XCTAssertEqual(state.tasks.map(\.id), ["existing"])
        XCTAssertTrue(MockURLProtocol.requestLog.isEmpty)
    }

    func testRefreshTasksSyncsDueDateNotificationsForSelectedList() async {
        state.selectedListId = "list1"
        state.taskLists = [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)]

        let dueTaskJSON = #"{"items":[{"id":"t1","title":"Due Task","status":"needsAction","due":"2026-03-15T00:00:00.000Z"}]}"#
        stubResponse(json: dueTaskJSON)

        await state.refreshTasks()

        await state.waitForNotificationWork()
        let syncCall = await dueDateNotificationService.latestSyncCall()
        XCTAssertEqual(syncCall?.list.id, "list1")
        XCTAssertEqual(syncCall?.tasks.map(\.id), ["t1"])
    }

    // MARK: - moveTask

    func testMoveTaskAppliesOptimisticReorderAndCallsMoveEndpoint() async {
        state.selectedListId = "list1"
        state.tasks = [
            makeTask(id: "first", position: "00000001"),
            makeTask(id: "second", position: "00000002"),
            makeTask(id: "third", position: "00000003")
        ]

        stubResponse(json: #"{"id":"third","title":"Test","status":"needsAction","position":"00000000000000000001"}"#)

        await state.moveTask(state.tasks[2], toParent: nil, after: "first")

        XCTAssertEqual(state.rootTasks.map(\.id), ["first", "third", "second"])
        XCTAssertNil(state.errorMessage)

        let request = MockURLProtocol.requestLog.last
        XCTAssertEqual(request?.httpMethod, "POST")
        let url = request?.url?.absoluteString ?? ""
        XCTAssertTrue(url.contains("/lists/list1/tasks/third/move"))
        XCTAssertTrue(url.contains("previous=first"))
        XCTAssertFalse(url.contains("parent="))
    }

    func testMoveTaskReparentsSubtaskAndSendsParentParam() async {
        state.selectedListId = "list1"
        state.tasks = [
            makeTask(id: "parent-a", position: "00000001"),
            makeTask(id: "child", parent: "parent-a", position: "00000001"),
            makeTask(id: "parent-b", position: "00000002")
        ]

        stubResponse(json: #"{"id":"child","title":"Test","status":"needsAction","parent":"parent-b","position":"00000000000000000000"}"#)

        await state.moveTask(state.tasks[1], toParent: "parent-b", after: nil)

        XCTAssertEqual(state.subtasks(of: "parent-a").map(\.id), [])
        XCTAssertEqual(state.subtasks(of: "parent-b").map(\.id), ["child"])
        XCTAssertNil(state.errorMessage)

        let url = MockURLProtocol.requestLog.last?.url?.absoluteString ?? ""
        XCTAssertTrue(url.contains("/lists/list1/tasks/child/move"))
        XCTAssertTrue(url.contains("parent=parent-b"))
        XCTAssertFalse(url.contains("previous="))
    }

    func testMoveTaskRollsBackOnServerError() async {
        state.selectedListId = "list1"
        state.tasks = [
            makeTask(id: "first", position: "00000001"),
            makeTask(id: "second", position: "00000002")
        ]

        stubResponse(statusCode: 500, json: #"{"error":"boom"}"#)

        await state.moveTask(state.tasks[1], toParent: nil, after: nil)

        XCTAssertEqual(state.rootTasks.map(\.id), ["first", "second"])
        XCTAssertNotNil(state.errorMessage)
    }

    func testMoveTaskSkipsDropThatDoesNotChangeOrder() async {
        state.selectedListId = "list1"
        state.tasks = [
            makeTask(id: "first", position: "00000001"),
            makeTask(id: "second", position: "00000002")
        ]

        await state.moveTask(state.tasks[1], toParent: nil, after: "first")

        XCTAssertEqual(state.rootTasks.map(\.id), ["first", "second"])
        XCTAssertTrue(MockURLProtocol.requestLog.isEmpty)
        XCTAssertNil(state.errorMessage)
    }

    func testMoveTaskIsIgnoredWhileSortedByDueDate() async {
        state.selectedListId = "list1"
        state.taskSortOrder = .dueDate
        state.tasks = [
            makeTask(id: "first", position: "00000001"),
            makeTask(id: "second", position: "00000002"),
            makeTask(id: "third", position: "00000003")
        ]

        await state.moveTask(state.tasks[2], toParent: nil, after: "first")

        XCTAssertEqual(state.tasks.map(\.id), ["first", "second", "third"])
        XCTAssertTrue(MockURLProtocol.requestLog.isEmpty)
        XCTAssertNil(state.errorMessage)
    }

    func testMoveTaskIgnoresInvalidMove() async {
        state.selectedListId = "list1"
        state.tasks = [
            makeTask(id: "parent", position: "00000001"),
            makeTask(id: "child", parent: "parent", position: "00000001")
        ]

        await state.moveTask(state.tasks[0], toParent: "child", after: nil)

        XCTAssertEqual(state.rootTasks.map(\.id), ["parent"])
        XCTAssertTrue(MockURLProtocol.requestLog.isEmpty)
        XCTAssertNil(state.errorMessage)
    }

    /// Reversed My order still shows positions (bottom to top), so a drop
    /// reorders there too.
    func testMoveTaskReordersInReversedMyOrder() async {
        state.selectedListId = "list1"
        state.isTaskSortReversed = true
        state.tasks = [
            makeTask(id: "first", position: "00000001"),
            makeTask(id: "second", position: "00000002"),
            makeTask(id: "third", position: "00000003")
        ]
        stubResponse(json: #"{"id":"first","title":"Test","status":"needsAction"}"#)

        await state.moveTask(state.tasks[0], toParent: nil, after: "third")

        XCTAssertEqual(state.rootTasks.map(\.id), ["first", "third", "second"], "shown bottom to top")
        XCTAssertTrue(MockURLProtocol.requestLog.last?.url?.absoluteString.contains("previous=third") == true)
    }

    // MARK: - moveTask(_:by:) (Move commands)

    private var fourRoots: [TaskItem] {
        [
            makeTask(id: "a", position: "00000001"),
            makeTask(id: "b", position: "00000002"),
            makeTask(id: "c", position: "00000003"),
            makeTask(id: "d", position: "00000004")
        ]
    }

    private func task(_ id: String) -> TaskItem {
        state.tasks.first { $0.id == id }!
    }

    /// Each press moves the row at once; Google hears about the burst once,
    /// with where the task ended up.
    func testMoveCommandsMoveAtOnceAndSyncOnceForABurst() async {
        state.selectedListId = "list1"
        state.moveCommandSyncDelay = .seconds(600)
        state.tasks = fourRoots
        stubResponse(json: #"{"id":"a","title":"Test","status":"needsAction"}"#)

        await state.moveTask(task("a"), by: .down)
        XCTAssertEqual(state.rootTasks.map(\.id), ["b", "a", "c", "d"])
        await state.moveTask(task("a"), by: .down)
        await state.moveTask(task("a"), by: .down)
        XCTAssertEqual(state.rootTasks.map(\.id), ["b", "c", "d", "a"])
        XCTAssertTrue(MockURLProtocol.requestLog.isEmpty, "nothing sent mid-burst")

        await state.flushPendingMoves()

        XCTAssertEqual(MockURLProtocol.requestLog.count, 1)
        let url = MockURLProtocol.requestLog.last?.url?.absoluteString ?? ""
        XCTAssertTrue(url.contains("/lists/list1/tasks/a/move"))
        XCTAssertTrue(url.contains("previous=d"))
        XCTAssertEqual(state.rootTasks.map(\.id), ["b", "c", "d", "a"])
        XCTAssertNil(state.errorMessage)
    }

    func testMoveCommandBurstSyncsByItselfAfterThePause() async throws {
        state.selectedListId = "list1"
        state.moveCommandSyncDelay = .milliseconds(20)
        state.tasks = fourRoots
        stubResponse(json: #"{"id":"a","title":"Test","status":"needsAction"}"#)

        await state.moveTask(task("a"), by: .bottom)

        for _ in 0..<200 where MockURLProtocol.requestLog.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(MockURLProtocol.requestLog.count, 1)
        XCTAssertTrue(MockURLProtocol.requestLog.last?.url?.absoluteString.contains("previous=d") == true)
    }

    /// The pause's timer sends the burst itself, so sending must not cancel
    /// it: the request would fail and the task jump back.
    func testMoveCommandBurstSentByItsTimerIsNotCancelled() async throws {
        state.selectedListId = "list1"
        state.moveCommandSyncDelay = .milliseconds(20)
        state.tasks = fourRoots
        stubResponse(json: #"{"id":"a","title":"Test","status":"needsAction"}"#)

        await state.moveTask(task("a"), by: .bottom)

        for _ in 0..<200 where MockURLProtocol.requestLog.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        // Long enough for a failure to come back and undo the move.
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(MockURLProtocol.requestLog.count, 1)
        XCTAssertEqual(state.rootTasks.map(\.id), ["b", "c", "d", "a"])
        XCTAssertNil(state.errorMessage)
    }

    func testMoveCommandBurstThatEndsWhereItStartedSendsNothing() async {
        state.selectedListId = "list1"
        state.moveCommandSyncDelay = .seconds(600)
        state.tasks = fourRoots

        await state.moveTask(task("b"), by: .down)
        await state.moveTask(task("b"), by: .up)
        await state.flushPendingMoves()

        XCTAssertEqual(state.rootTasks.map(\.id), ["a", "b", "c", "d"])
        XCTAssertTrue(MockURLProtocol.requestLog.isEmpty)
    }

    func testMoveCommandBurstRollsBackToTheOrderBeforeTheBurstOnFailure() async {
        state.selectedListId = "list1"
        state.moveCommandSyncDelay = .seconds(600)
        state.tasks = fourRoots
        stubResponse(statusCode: 500, json: #"{"error":"boom"}"#)

        await state.moveTask(task("c"), by: .up)
        await state.moveTask(task("c"), by: .up)
        XCTAssertEqual(state.rootTasks.map(\.id), ["c", "a", "b", "d"])
        await state.flushPendingMoves()

        XCTAssertEqual(state.rootTasks.map(\.id), ["a", "b", "c", "d"])
        XCTAssertNotNil(state.errorMessage)
    }

    /// A press on another task sends the first task's burst before starting
    /// a new one, so the two moves reach Google in the order they were made.
    func testMoveCommandOnAnotherTaskSendsThePendingBurstFirst() async {
        state.selectedListId = "list1"
        state.moveCommandSyncDelay = .seconds(600)
        state.tasks = fourRoots
        stubResponse(json: #"{"id":"x","title":"Test","status":"needsAction"}"#)

        await state.moveTask(task("a"), by: .down)
        await state.moveTask(task("d"), by: .top)
        await waitUntil { !MockURLProtocol.requestLog.isEmpty }
        XCTAssertEqual(MockURLProtocol.requestLog.count, 1)
        XCTAssertTrue(MockURLProtocol.requestLog[0].url?.absoluteString.contains("/tasks/a/move") == true)

        await state.flushPendingMoves()
        XCTAssertEqual(MockURLProtocol.requestLog.count, 2)
        XCTAssertTrue(MockURLProtocol.requestLog[1].url?.absoluteString.contains("/tasks/d/move") == true)
        XCTAssertEqual(state.rootTasks.map(\.id), ["d", "b", "a", "c"])
    }

    /// A drag sends any pending Move burst first, for the same reason.
    func testDragSendsAPendingMoveBurstFirst() async {
        state.selectedListId = "list1"
        state.moveCommandSyncDelay = .seconds(600)
        state.tasks = fourRoots
        stubResponse(json: #"{"id":"x","title":"Test","status":"needsAction"}"#)

        await state.moveTask(task("a"), by: .down)
        await state.moveTask(task("d"), toParent: nil, after: nil)

        XCTAssertEqual(MockURLProtocol.requestLog.count, 2)
        XCTAssertTrue(MockURLProtocol.requestLog[0].url?.absoluteString.contains("/tasks/a/move") == true)
        XCTAssertTrue(MockURLProtocol.requestLog[1].url?.absoluteString.contains("/tasks/d/move") == true)
    }

    func testMoveCommandsFollowTheScreenInReversedMyOrder() async {
        state.selectedListId = "list1"
        state.isTaskSortReversed = true
        state.moveCommandSyncDelay = .seconds(600)
        state.tasks = fourRoots
        stubResponse(json: #"{"id":"b","title":"Test","status":"needsAction"}"#)
        XCTAssertEqual(state.rootTasks.map(\.id), ["d", "c", "b", "a"])

        await state.moveTask(task("b"), by: .up)
        XCTAssertEqual(state.rootTasks.map(\.id), ["d", "b", "c", "a"])
        await state.flushPendingMoves()

        let url = MockURLProtocol.requestLog.last?.url?.absoluteString ?? ""
        XCTAssertTrue(url.contains("previous=c"))
    }

    func testMoveCommandNestsAndUnnests() async {
        state.selectedListId = "list1"
        state.moveCommandSyncDelay = .seconds(600)
        state.tasks = fourRoots
        stubResponse(json: #"{"id":"c","title":"Test","status":"needsAction"}"#)

        await state.moveTask(task("c"), by: .makeSubtask)
        XCTAssertEqual(state.rootTasks.map(\.id), ["a", "b", "d"])
        XCTAssertEqual(state.subtasks(of: "b").map(\.id), ["c"])
        await state.flushPendingMoves()
        XCTAssertTrue(MockURLProtocol.requestLog.last?.url?.absoluteString.contains("parent=b") == true)

        await state.moveTask(task("c"), by: .moveOutOfParent)
        XCTAssertEqual(state.rootTasks.map(\.id), ["a", "b", "c", "d"])
        await state.flushPendingMoves()
        let url = MockURLProtocol.requestLog.last?.url?.absoluteString ?? ""
        XCTAssertTrue(url.contains("previous=b"))
        XCTAssertFalse(url.contains("parent="))
        XCTAssertEqual(MockURLProtocol.requestLog.count, 2)
    }

    func testMoveCommandsAreIgnoredUnderOtherSorts() async {
        state.selectedListId = "list1"
        state.moveCommandSyncDelay = .seconds(600)
        state.tasks = fourRoots
        state.taskSortOrder = .lastModified

        await state.moveTask(task("a"), by: .down)
        await state.flushPendingMoves()

        XCTAssertEqual(tasksSortedByGooglePosition(state.tasks).map(\.id), ["a", "b", "c", "d"])
        XCTAssertTrue(MockURLProtocol.requestLog.isEmpty)
    }

    func testSignOutDropsAPendingMoveBurst() async {
        state.selectedListId = "list1"
        state.moveCommandSyncDelay = .seconds(600)
        state.tasks = fourRoots

        await state.moveTask(task("a"), by: .down)
        state.signOut()
        await state.flushPendingMoves()

        XCTAssertTrue(MockURLProtocol.requestLog.filter { $0.url?.absoluteString.contains("/move") == true }.isEmpty)
    }

    // MARK: - Move ordering (one request at a time)

    /// A state on the four roots whose moves and fetches go to `api`. Bursts
    /// are only sent when a test flushes them.
    private func makeMoveOrderingState(api: HeldMovesTasksAPI) -> AppState {
        let state = makeState(api: api)
        state.taskLists = [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)]
        state.selectedListId = "list1"
        state.tasks = fourRoots
        state.moveCommandSyncDelay = .seconds(600)
        return state
    }

    /// Lets everything already able to run on the main actor run, so a
    /// request that wrongly does not wait has started by the time it returns.
    private func letQueuedWorkRun() async {
        for _ in 0..<50 { await Task.yield() }
    }

    private func press(_ command: TaskMoveCommand, _ id: String, in state: AppState) async {
        await state.moveTask(state.tasks.first { $0.id == id }!, by: command)
    }

    func testSecondMoveBurstWaitsForTheFirstRequest() async {
        let api = HeldMovesTasksAPI(tasks: fourRoots)
        let state = makeMoveOrderingState(api: api)

        await press(.down, "a", in: state)
        let first = Task { await state.flushPendingMoves() }
        await waitUntil { api.moves.count == 1 }

        await press(.down, "a", in: state)
        XCTAssertEqual(state.rootTasks.map(\.id), ["b", "c", "a", "d"], "moves on screen at once")
        let second = Task { await state.flushPendingMoves() }
        await letQueuedWorkRun()
        XCTAssertEqual(api.moves, ["a after b"], "the second waits")

        api.finishNextMove()
        await waitUntil { api.moves.count == 2 }
        api.finishAllMoves()
        await first.value
        await second.value

        XCTAssertEqual(api.moves, ["a after b", "a after c"])
        XCTAssertEqual(api.mostMovesInFlight, 1)
        XCTAssertEqual(api.order, ["b", "c", "a", "d"])
        XCTAssertEqual(state.rootTasks.map(\.id), api.order)
        XCTAssertNil(state.errorMessage)
    }

    /// Bursts on one task that pile up behind a slow request become one.
    func testMoveBurstsWaitingForTheSameTaskAreSentAsOne() async {
        let api = HeldMovesTasksAPI(tasks: fourRoots)
        let state = makeMoveOrderingState(api: api)

        var flushes: [Task<Void, Never>] = []
        for _ in 0..<3 {
            await press(.down, "a", in: state)
            flushes.append(Task { await state.flushPendingMoves() })
            await letQueuedWorkRun()
        }
        api.finishAllMoves()
        for flush in flushes { await flush.value }

        XCTAssertEqual(api.moves, ["a after b", "a after d"])
        XCTAssertEqual(api.order, ["b", "c", "d", "a"])
        XCTAssertEqual(state.rootTasks.map(\.id), api.order)
    }

    func testMoveOnAnotherTaskShowsAtOnceWhileARequestIsInFlight() async {
        let api = HeldMovesTasksAPI(tasks: fourRoots)
        let state = makeMoveOrderingState(api: api)

        await press(.down, "a", in: state)
        // The press on d sends a's burst; neither may hold up d on screen.
        let pressOnD = Task { await self.press(.top, "d", in: state) }
        await letQueuedWorkRun()
        XCTAssertEqual(api.moves, ["a after b"])
        XCTAssertEqual(state.rootTasks.map(\.id), ["d", "b", "a", "c"])

        api.finishAllMoves()
        await pressOnD.value
        await state.flushPendingMoves()
        XCTAssertEqual(api.moves, ["a after b", "d first"])
        XCTAssertEqual(state.rootTasks.map(\.id), api.order)
    }

    func testDragWaitsForTheMoveInFlight() async {
        let api = HeldMovesTasksAPI(tasks: fourRoots)
        let state = makeMoveOrderingState(api: api)

        await press(.down, "a", in: state)
        let flush = Task { await state.flushPendingMoves() }
        await waitUntil { api.moves.count == 1 }

        let d = state.tasks.first { $0.id == "d" }!
        let drag = Task { await state.moveTask(d, toParent: nil, after: nil) }
        await letQueuedWorkRun()
        XCTAssertEqual(api.moves, ["a after b"], "the drag's request waits")
        XCTAssertEqual(state.rootTasks.map(\.id), ["d", "b", "a", "c"], "the dropped row does not")

        api.finishNextMove()
        await waitUntil { api.moves.count == 2 }
        api.finishAllMoves()
        await flush.value
        await drag.value

        XCTAssertEqual(api.moves, ["a after b", "d first"])
        XCTAssertEqual(api.mostMovesInFlight, 1)
        XCTAssertEqual(state.rootTasks.map(\.id), api.order)
    }

    func testRefreshWaitsForTheMoveInFlight() async {
        let api = HeldMovesTasksAPI(tasks: fourRoots)
        let state = makeMoveOrderingState(api: api)

        await press(.bottom, "a", in: state)
        let flush = Task { await state.flushPendingMoves() }
        await waitUntil { api.moves.count == 1 }

        let refreshAll = Task { await state.refreshTasks() }
        let refreshPane = Task { await state.refreshTasks(in: state.primaryPane) }
        await letQueuedWorkRun()
        XCTAssertEqual(api.fetchCount, 0, "no fetch while Google still has the old order")
        XCTAssertEqual(state.rootTasks.map(\.id), ["b", "c", "d", "a"])

        // A press made during the wait is sent before the fetch too.
        await press(.up, "a", in: state)
        api.finishAllMoves()
        await flush.value
        await refreshAll.value
        await refreshPane.value

        XCTAssertEqual(api.moves, ["a after d", "a after c"])
        XCTAssertGreaterThan(api.fetchCount, 0)
        XCTAssertEqual(state.rootTasks.map(\.id), ["b", "c", "a", "d"])
    }

    /// The periodic count sweep also writes the list on screen.
    func testMenuBarCountSweepSkipsAListWithAnUnsentMove() async {
        let api = HeldMovesTasksAPI(tasks: fourRoots)
        let state = makeState(api: api, menuBarCountRefreshInterval: .milliseconds(20))
        state.taskLists = crossListLists
        state.selectedListId = "list1"
        state.tasks = fourRoots
        state.moveCommandSyncDelay = .seconds(600)

        await press(.down, "a", in: state)
        state.menuBarCounterMode = .openTasks
        await waitUntil { api.fetchesByListID["list2", default: 0] >= 3 }

        XCTAssertGreaterThanOrEqual(api.fetchesByListID["list2", default: 0], 3)
        XCTAssertNil(api.fetchesByListID["list1"])
        XCTAssertEqual(state.rootTasks.map(\.id), ["b", "a", "c", "d"])
        state.menuBarCounterMode = .off
    }

    /// The first request fails while a second burst on the same task is still
    /// taking presses: nothing jumps back, and the second carries the place.
    func testFailedMoveIsTakenOverByThePendingBurst() async {
        let api = HeldMovesTasksAPI(tasks: fourRoots)
        let state = makeMoveOrderingState(api: api)

        await press(.down, "a", in: state)
        let first = Task { await state.flushPendingMoves() }
        await waitUntil { api.moves.count == 1 }
        // Ends where the first burst did, so it would look like nothing to send.
        await press(.down, "a", in: state)
        await press(.up, "a", in: state)

        api.finishNextMove(error: .serverError(500, "boom"))
        await letQueuedWorkRun()
        XCTAssertEqual(state.rootTasks.map(\.id), ["b", "a", "c", "d"])
        api.finishAllMoves()
        await first.value
        await state.flushPendingMoves()

        XCTAssertEqual(api.moves, ["a after b", "a after b"])
        XCTAssertEqual(api.order, ["b", "a", "c", "d"])
        XCTAssertEqual(state.rootTasks.map(\.id), api.order)
        XCTAssertNil(state.errorMessage, "nothing was lost")
    }

    func testFailedMoveIsTakenOverByTheWaitingBurst() async {
        let api = HeldMovesTasksAPI(tasks: fourRoots)
        let state = makeMoveOrderingState(api: api)

        await press(.down, "a", in: state)
        let first = Task { await state.flushPendingMoves() }
        await waitUntil { api.moves.count == 1 }
        await press(.down, "a", in: state)
        let second = Task { await state.flushPendingMoves() }
        await letQueuedWorkRun()

        api.finishNextMove(error: .serverError(500, "boom"))
        await waitUntil { api.moves.count == 2 }
        XCTAssertEqual(state.rootTasks.map(\.id), ["b", "c", "a", "d"])
        api.finishAllMoves()
        await first.value
        await second.value

        XCTAssertEqual(api.order, ["b", "c", "a", "d"])
        XCTAssertEqual(state.rootTasks.map(\.id), api.order)
        XCTAssertNil(state.errorMessage)
    }

    // MARK: - Saves around an unconfirmed move

    /// The ways a save reaches Google from a row or the editor.
    private var savesOfATask: [(name: String, save: (AppState, TaskItem, TaskListPane) async -> Void)] {
        [
            ("edit", { state, task, pane in
                var edited = task
                edited.title = "Edited"
                await state.updateTask(edited, in: pane)
            }),
            ("due date", { state, task, pane in
                var edited = task
                edited.due = "2030-01-02T00:00:00.000Z"
                await state.updateTask(edited, in: pane)
            }),
            ("toggle", { state, task, pane in await state.toggleTask(task, in: pane) })
        ]
    }

    /// Google answers a save with the task's old place while a move is still
    /// to be sent. Neither the moved task's save nor a neighbour's may undo
    /// the move on screen or change where it goes, in either pane.
    func testASaveBeforeAMoveIsSentKeepsTheMove() async {
        for (name, save) in savesOfATask {
            for savedID in ["a", "b", "c", "d"] {
                for usesSecondaryPane in [false, true] {
                    let what = "\(name) of \(savedID), \(usesSecondaryPane ? "secondary" : "primary") pane"
                    let api = HeldMovesTasksAPI(tasks: fourRoots)
                    let state = makeMoveOrderingState(api: api)
                    state.sideBySideListsEnabled = true
                    state.secondaryPane.selectedListId = "list1"
                    state.secondaryPane.tasks = state.tasks
                    let pane = usesSecondaryPane ? state.secondaryPane : state.primaryPane
                    api.finishAllMoves()

                    await press(.down, "a", in: state)
                    await press(.down, "a", in: state)
                    await save(state, state.tasks.first { $0.id == savedID }!, pane)

                    XCTAssertEqual(api.savedTaskIDs, [savedID], what)
                    for shown in [state.primaryPane, state.secondaryPane] {
                        XCTAssertEqual(tasksSortedByGooglePosition(shown.tasks).map(\.id), ["b", "c", "a", "d"], what)
                    }
                    await state.flushPendingMoves()
                    XCTAssertEqual(api.order, ["b", "c", "a", "d"], what)
                    XCTAssertNil(state.errorMessage, what)
                }
            }
        }
    }

    /// The save's answer, worked out before the move, may also land after the
    /// move was confirmed.
    func testASaveAnsweredAfterTheMoveIsConfirmedKeepsTheMove() async {
        for (name, save) in savesOfATask {
            for savedID in ["a", "b"] {
                let api = HeldMovesTasksAPI(tasks: fourRoots)
                let state = makeMoveOrderingState(api: api)
                api.finishAllMoves()
                api.holdsSaves = true

                await press(.down, "a", in: state)
                let saving = Task { await save(state, state.tasks.first { $0.id == savedID }!, state.primaryPane) }
                await waitUntil { api.savedTaskIDs == [savedID] }
                await state.flushPendingMoves()
                api.finishSaves()
                await saving.value

                XCTAssertEqual(tasksSortedByGooglePosition(state.tasks).map(\.id), ["b", "a", "c", "d"], "\(name) of \(savedID)")
                XCTAssertEqual(api.order, ["b", "a", "c", "d"], "\(name) of \(savedID)")
            }
        }
    }

    func testASaveBeforeMakeSubtaskIsSentKeepsTheNewParent() async {
        for (name, save) in savesOfATask {
            let api = HeldMovesTasksAPI(tasks: fourRoots)
            let state = makeMoveOrderingState(api: api)
            api.finishAllMoves()

            await press(.makeSubtask, "c", in: state)
            await save(state, state.tasks.first { $0.id == "c" }!, state.primaryPane)
            XCTAssertEqual(state.subtasks(of: "b").map(\.id), ["c"], name)

            await state.flushPendingMoves()
            XCTAssertEqual(api.moves, ["c first"], name)
        }
    }

    /// Completing a parent saves its open subtasks too; one just moved keeps
    /// its place.
    func testCompletingAParentKeepsAMoveAmongItsSubtasks() async {
        let tasks = [
            makeTask(id: "p", position: "00000001"),
            makeTask(id: "p1", parent: "p", position: "00000001"),
            makeTask(id: "p2", parent: "p", position: "00000002"),
            makeTask(id: "p3", parent: "p", position: "00000003")
        ]
        let api = HeldMovesTasksAPI(tasks: tasks)
        let state = makeMoveOrderingState(api: api)
        state.tasks = tasks
        api.finishAllMoves()

        await press(.up, "p3", in: state)
        await press(.up, "p3", in: state)
        await state.toggleTask(state.tasks.first { $0.id == "p" }!)

        XCTAssertEqual(api.savedTaskIDs.sorted(), ["p", "p1", "p2", "p3"])
        XCTAssertEqual(state.subtasks(of: "p").map(\.id), ["p3", "p1", "p2"])
    }

    /// When the second fails too, the task goes back to where Google has it,
    /// not to where the first burst left it.
    func testTwoFailedMoveBurstsRestoreTheOrderBeforeTheFirst() async {
        let api = HeldMovesTasksAPI(tasks: fourRoots)
        let state = makeMoveOrderingState(api: api)

        await press(.down, "a", in: state)
        let first = Task { await state.flushPendingMoves() }
        await waitUntil { api.moves.count == 1 }
        await press(.down, "a", in: state)
        let second = Task { await state.flushPendingMoves() }
        await letQueuedWorkRun()

        api.finishNextMove(error: .serverError(500, "boom"))
        await waitUntil { api.moves.count == 2 }
        api.finishNextMove(error: .serverError(500, "boom"))
        await first.value
        await second.value

        XCTAssertEqual(state.rootTasks.map(\.id), ["a", "b", "c", "d"])
        XCTAssertEqual(state.rootTasks.map(\.id), api.order)
        XCTAssertNotNil(state.errorMessage)
    }

    /// A failed move is undone as if the later move of another task had been
    /// made without it, which is what Google does.
    func testFailedMoveKeepsALaterMoveOfAnotherTask() async {
        let api = HeldMovesTasksAPI(tasks: fourRoots)
        let state = makeMoveOrderingState(api: api)

        await press(.down, "a", in: state)
        let pressOnD = Task { await self.press(.top, "d", in: state) }
        await waitUntil { api.moves.count == 1 }
        await letQueuedWorkRun()

        api.finishNextMove(error: .serverError(500, "boom"))
        await pressOnD.value
        let flush = Task { await state.flushPendingMoves() }
        await waitUntil { api.moves.count == 2 }
        api.finishAllMoves()
        await flush.value

        XCTAssertEqual(api.order, ["d", "a", "b", "c"])
        XCTAssertEqual(state.rootTasks.map(\.id), api.order)
        XCTAssertNotNil(state.errorMessage)
    }

    func testSignOutDropsWaitingMovesAndIgnoresTheOneInFlight() async {
        let api = HeldMovesTasksAPI(tasks: fourRoots)
        let state = makeMoveOrderingState(api: api)

        await press(.down, "a", in: state)
        let first = Task { await state.flushPendingMoves() }
        await waitUntil { api.moves.count == 1 }
        await press(.down, "a", in: state)
        let second = Task { await state.flushPendingMoves() }
        let b = state.tasks.first { $0.id == "b" }!
        let drag = Task { await state.moveTask(b, toParent: nil, after: "d") }
        await letQueuedWorkRun()

        state.signOut()
        api.finishAllMoves(error: .serverError(500, "boom"))
        await first.value
        await second.value
        await drag.value
        await letQueuedWorkRun()

        XCTAssertEqual(api.moves, ["a after b"], "nothing more is sent")
        XCTAssertNil(state.errorMessage)
        XCTAssertTrue(state.tasks.isEmpty)
        XCTAssertNil(state.cachedTasks(forListID: "list1"))
    }

    // MARK: - moveTask(_:toList:)

    private var crossListLists: [TaskList] {
        [
            TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil),
            TaskList(id: "list2", title: "Later", selfLink: nil, updated: nil)
        ]
    }

    private var crossListSourceTasks: [TaskItem] {
        [
            makeTask(id: "first", position: "00000000000000000001"),
            makeTask(id: "parent", position: "00000000000000000002"),
            makeTask(id: "child", parent: "parent", position: "00000000000000000001"),
            makeTask(id: "other", position: "00000000000000000003")
        ]
    }

    func testMoveTaskToListRemovesTreeFromSourceInsertsFirstInDestinationAndCallsMoveEndpoint() async {
        state.taskLists = crossListLists
        state.selectedListId = "list1"
        state.tasks = crossListSourceTasks
        stubResponse(json: #"{"id":"parent","title":"Test","status":"needsAction","position":"00000000000000000000"}"#)

        await state.moveTask(state.tasks[1], toList: "list2")

        XCTAssertEqual(state.tasks.map(\.id), ["first", "other"])
        let destination = state.cachedTasks(forListID: "list2")
        XCTAssertEqual(destination?.map(\.id), ["parent", "child"])
        XCTAssertEqual(destination?.first?.position, "00000000000000000000")
        XCTAssertNil(destination?.first?.parent)
        XCTAssertEqual(destination?.last?.parent, "parent")
        XCTAssertNil(state.errorMessage)

        let request = MockURLProtocol.requestLog.last
        XCTAssertEqual(request?.httpMethod, "POST")
        let url = request?.url?.absoluteString ?? ""
        XCTAssertTrue(url.contains("/lists/list1/tasks/parent/move"))
        XCTAssertTrue(url.contains("destinationTasklist=list2"))
        XCTAssertFalse(url.contains("parent="))
        XCTAssertFalse(url.contains("previous="))
    }

    // MARK: - toggleTask under Last modified

    private func stamped(_ task: TaskItem, hoursAgo: Double) -> TaskItem {
        task.stampedAsModified(at: Date().addingTimeInterval(-hoursAgo * 3600))
    }

    private var lastModifiedLists: [TaskList] {
        [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)]
    }

    /// Un-completing stamps `updated` optimistically, so under Last modified
    /// the task jumps to the top at once and stays there when the server's
    /// response (with its own, newer stamp) lands, instead of moving twice.
    func testUncompletingUnderLastModifiedMovesTheTaskToTheTopOnce() async {
        let reopened = stamped(makeTask(id: "done", status: .completed, position: "00000000000000000002"), hoursAgo: 48)
        let api = DelayedTasksAPI(
            taskLists: lastModifiedLists,
            tasksByListID: ["list1": [
                stamped(makeTask(id: "recent", position: "00000000000000000000"), hoursAgo: 1),
                stamped(makeTask(id: "older", position: "00000000000000000001"), hoursAgo: 5),
                reopened
            ]]
        )
        var serverResult = reopened.stampedAsModified()
        serverResult.isCompleted = false
        await api.addUpdateStub(forTaskID: "done", delay: .milliseconds(300), result: .success(serverResult))
        let state = makeState(api: api)
        state.isSignedIn = true
        state.taskLists = lastModifiedLists
        state.taskSortOrder = .lastModified
        await state.selectList("list1")
        let openRootIDs = { state.rootTasks.filter { !$0.isCompleted }.map(\.id) }
        XCTAssertEqual(openRootIDs(), ["recent", "older"])

        let toggle = Task { await state.toggleTask(reopened) }
        await waitUntil { await api.updateTaskCallCount == 1 }

        // The response is still held back: the optimistic copy alone has to
        // put the task first.
        XCTAssertEqual(openRootIDs(), ["done", "recent", "older"])
        await toggle.value
        XCTAssertEqual(openRootIDs(), ["done", "recent", "older"])
        XCTAssertEqual(state.tasks.first { $0.id == "done" }?.updated, serverResult.updated)
    }

    /// A failed toggle rewinds the optimistic stamp with the status, so the
    /// task drops back to where it was.
    func testFailedToggleUnderLastModifiedRestoresTheOriginalStamp() async {
        let original = stamped(makeTask(id: "older", position: "00000000000000000001"), hoursAgo: 5)
        let api = DelayedTasksAPI(
            taskLists: lastModifiedLists,
            tasksByListID: ["list1": [
                stamped(makeTask(id: "recent", position: "00000000000000000000"), hoursAgo: 1),
                original
            ]]
        )
        await api.addUpdateStub(
            forTaskID: "older",
            delay: .milliseconds(100),
            result: .failure(.serverError(500, "Server error"))
        )
        let state = makeState(api: api)
        state.isSignedIn = true
        state.taskLists = lastModifiedLists
        state.taskSortOrder = .lastModified
        await state.selectList("list1")

        await state.toggleTask(original)

        let restored = state.tasks.first { $0.id == "older" }
        XCTAssertEqual(restored?.isCompleted, false)
        XCTAssertEqual(restored?.updated, original.updated)
        XCTAssertEqual(state.rootTasks.map(\.id), ["recent", "older"])
    }

    func testMoveTaskToListLandsFirstAmongExistingDestinationRoots() async {
        let api = DelayedTasksAPI(
            taskLists: crossListLists,
            tasksByListID: [
                "list1": [makeTask(id: "a", position: "00000000000000000000"), makeTask(id: "b", position: "00000000000000000001")],
                "list2": [makeTask(id: "x", position: "00000000000000000000"), makeTask(id: "y", position: "00000000000000000001")]
            ]
        )
        await api.setMoveTaskSuccess()
        let state = makeState(api: api)
        state.isSignedIn = true
        state.taskLists = crossListLists
        await state.selectList("list2")
        await state.selectList("list1")

        await state.moveTask(state.tasks[0], toList: "list2")

        let destinationRoots = tasksSortedByGooglePosition(
            (state.cachedTasks(forListID: "list2") ?? []).filter { $0.parent == nil }
        )
        XCTAssertEqual(destinationRoots.map(\.id), ["a", "x", "y"])
        XCTAssertEqual(
            destinationRoots.map(\.position),
            ["00000000000000000000", "00000000000000000001", "00000000000000000002"]
        )
        XCTAssertEqual(state.tasks.map(\.id), ["b"])
        let moveCalls = await api.moveCalls
        XCTAssertEqual(moveCalls.last?.destinationListId, "list2")
        XCTAssertEqual(moveCalls.last?.listId, "list1")
        XCTAssertNil(moveCalls.last?.parentId)
        XCTAssertNil(moveCalls.last?.previousTaskId)
        // The fake applied the move server-side too, so a refresh agrees.
        let serverDestination = await api.tasks(for: "list2")
        XCTAssertEqual(tasksSortedByGooglePosition(serverDestination).map(\.id), ["a", "x", "y"])
        XCTAssertNil(state.errorMessage)
    }

    func testMoveTaskToListRollsBackBothListsOnServerError() async {
        state.taskLists = crossListLists
        state.selectedListId = "list1"
        state.tasks = crossListSourceTasks
        stubResponse(statusCode: 500, json: #"{"error":"boom"}"#)

        await state.moveTask(state.tasks[1], toList: "list2")

        XCTAssertEqual(state.rootTasks.map(\.id), ["first", "parent", "other"])
        XCTAssertEqual(state.subtasks(of: "parent").map(\.id), ["child"])
        XCTAssertFalse((state.cachedTasks(forListID: "list2") ?? []).contains { $0.id == "parent" })
        XCTAssertNotNil(state.errorMessage)
    }

    func testMoveTaskToListIgnoresSubtasksAndSameList() async {
        state.taskLists = crossListLists
        state.selectedListId = "list1"
        state.tasks = crossListSourceTasks
        let originalIDs = state.tasks.map(\.id)

        await state.moveTask(state.tasks[2], toList: "list2")
        await state.moveTask(state.tasks[1], toList: "list1")

        XCTAssertTrue(MockURLProtocol.requestLog.isEmpty)
        XCTAssertEqual(state.tasks.map(\.id), originalIDs)
        XCTAssertNil(state.cachedTasks(forListID: "list2"))
        XCTAssertNil(state.errorMessage)
    }

    func testMoveTaskToListRemovesSourceRemindersAndSyncsBothLists() async {
        let api = DelayedTasksAPI(
            taskLists: crossListLists,
            tasksByListID: ["list1": crossListSourceTasks, "list2": [makeTask(id: "x", position: "00000000000000000000")]]
        )
        await api.setMoveTaskSuccess()
        let state = makeState(api: api)
        state.isSignedIn = true
        state.taskLists = crossListLists
        await state.selectList("list2")
        await state.selectList("list1")
        let notificationService: TestDueDateNotificationService = dueDateNotificationService
        await state.waitForNotificationWork()
        let eventsBefore = await notificationService.eventLog.count

        await state.moveTask(state.tasks[1], toList: "list2")

        await waitUntil { await notificationService.eventLog.count >= eventsBefore + 3 }
        let events = await notificationService.eventLog
        XCTAssertEqual(Array(events.suffix(3)), ["removeTasks", "sync", "sync"])
        let removedListIDs = await notificationService.removedListIDs
        let removedTaskIDs = await notificationService.removedTaskIDs
        XCTAssertEqual(removedListIDs.last, "list1")
        XCTAssertEqual(removedTaskIDs.last, ["parent", "child"])
        let syncCalls = await notificationService.syncCalls
        XCTAssertEqual(syncCalls.suffix(2).map(\.list.id), ["list1", "list2"])
        XCTAssertFalse(syncCalls.suffix(2).first?.tasks.contains { $0.id == "parent" } ?? true)
        XCTAssertTrue(syncCalls.last?.tasks.contains { $0.id == "parent" } ?? false)
    }

    func testMoveTaskToListSkipsDestinationSyncWithoutDestinationCache() async {
        let api = DelayedTasksAPI(
            taskLists: crossListLists,
            tasksByListID: ["list1": crossListSourceTasks, "list2": []]
        )
        await api.setMoveTaskSuccess()
        let state = makeState(api: api)
        state.isSignedIn = true
        state.taskLists = crossListLists
        await state.selectList("list1")
        let notificationService: TestDueDateNotificationService = dueDateNotificationService
        await state.waitForNotificationWork()
        let eventsBefore = await notificationService.eventLog.count

        await state.moveTask(state.tasks[1], toList: "list2")

        await waitUntil { await notificationService.eventLog.count >= eventsBefore + 2 }
        // Give a stray destination sync a chance to land before asserting it did not.
        try? await Task.sleep(nanoseconds: 50_000_000)
        let events = await notificationService.eventLog
        XCTAssertEqual(Array(events.suffix(2)), ["removeTasks", "sync"])
        XCTAssertEqual(events.count, eventsBefore + 2)
        let syncCalls = await notificationService.syncCalls
        XCTAssertEqual(syncCalls.last?.list.id, "list1")
        XCTAssertEqual(state.cachedTasks(forListID: "list2")?.map(\.id), ["parent", "child"])
    }

    /// A second move into a list whose cache was only seeded by the first
    /// move must not sync that partial cache either (it would wipe the
    /// list's other reminders); once the list is actually loaded, syncs resume.
    func testMoveTaskToListKeepsSkippingDestinationSyncWhileCacheIsOnlyMovedTrees() async {
        let api = DelayedTasksAPI(
            taskLists: crossListLists,
            tasksByListID: ["list1": crossListSourceTasks, "list2": [makeTask(id: "x", position: "00000000000000000000")]]
        )
        await api.setMoveTaskSuccess()
        let state = makeState(api: api)
        state.isSignedIn = true
        state.taskLists = crossListLists
        await state.selectList("list1")
        let notificationService: TestDueDateNotificationService = dueDateNotificationService

        await state.moveTask(state.tasks[1], toList: "list2")
        await state.waitForNotificationWork()
        let eventsBetween = await notificationService.eventLog.count
        await state.moveTask(state.tasks[0], toList: "list2")

        await waitUntil { await notificationService.eventLog.count >= eventsBetween + 2 }
        try? await Task.sleep(nanoseconds: 50_000_000)
        let events = await notificationService.eventLog
        XCTAssertEqual(Array(events.suffix(2)), ["removeTasks", "sync"], "still only the source list is synced")
        XCTAssertEqual(events.count, eventsBetween + 2)
        let syncCalls = await notificationService.syncCalls
        XCTAssertFalse(syncCalls.contains { $0.list.id == "list2" })
        XCTAssertEqual(state.cachedTasks(forListID: "list2")?.map(\.id), ["first", "parent", "child"])

        // Loading the list replaces the partial cache with the server's, and
        // that load's own sync covers every task in it.
        await state.selectList("list2")
        await state.waitForNotificationWork()
        let list2Sync = await notificationService.syncCalls.last { $0.list.id == "list2" }
        XCTAssertEqual(
            Set(list2Sync?.tasks.map(\.id) ?? []),
            ["first", "parent", "child", "x"],
            "the full list is synced once fetched"
        )
    }

    func testMoveTaskToListWithDemoAPIShowsTaskFirstInDestinationAfterRefresh() async {
        let state = makeState(api: DemoTasksAPI())
        state.isSignedIn = true
        state.selectedListId = "demo-today"
        await state.refreshTasks()
        guard let review = state.tasks.first(where: { $0.id == "today-review" }) else {
            return XCTFail("Expected the seeded demo task")
        }
        XCTAssertEqual(state.subtasks(of: "today-review").count, 2)

        await state.moveTask(review, toList: "demo-work")

        XCTAssertFalse(state.tasks.contains { $0.id == "today-review" || $0.parent == "today-review" })
        XCTAssertNil(state.errorMessage)

        await state.selectList("demo-work")
        XCTAssertEqual(state.rootTasks.first?.id, "today-review")
        XCTAssertEqual(state.subtasks(of: "today-review").map(\.id), ["today-review-api", "today-review-tests"])
        XCTAssertEqual(
            state.rootTasks.map(\.id),
            ["today-review", "work-launch", "work-roadmap", "work-onemore", "work-retro"]
        )
    }

    func testMoveTaskToListDiscardsResultAfterSignOut() async {
        let api = DelayedTasksAPI(taskLists: crossListLists, tasksByListID: ["list1": crossListSourceTasks, "list2": []])
        await api.setMoveTaskSuccess(delay: .milliseconds(200))
        let state = makeState(api: api)
        state.taskLists = crossListLists
        state.selectedListId = "list1"
        state.tasks = crossListSourceTasks

        let moveHandle = Task { await state.moveTask(state.tasks[1], toList: "list2") }
        await Task.yield()
        XCTAssertEqual(state.tasks.map(\.id), ["first", "other"])

        state.signOut()
        await moveHandle.value

        XCTAssertTrue(state.tasks.isEmpty)
        XCTAssertNil(state.cachedTasks(forListID: "list2"))
        XCTAssertNil(state.errorMessage)
    }

    // MARK: - deleteTask: Transitive Descendants

    func testDeleteTaskRemovesTransitiveDescendants() async {
        state.selectedListId = "list1"
        state.taskLists = [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)]
        state.tasks = [
            makeTask(id: "parent"),
            makeTask(id: "child", parent: "parent"),
            makeTask(id: "grandchild", parent: "child"),
            makeTask(id: "unrelated")
        ]

        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }

        await state.deleteTask(state.tasks[0])

        // The nested grandchild must not linger as an invisible orphan, and
        // its due-date notification must be removed with the rest.
        XCTAssertEqual(state.tasks.map(\.id), ["unrelated"])
        await state.waitForNotificationWork()
        let removedTaskIDs = await dueDateNotificationService.removedTaskIDs
        XCTAssertEqual(removedTaskIDs, [["parent", "child", "grandchild"]])
    }

    // MARK: - Interleaving: mutations vs. loads

    func testRefreshTasksDoesNotClobberTaskAddedDuringFetch() async {
        let api = DelayedTasksAPI(
            taskLists: [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)],
            tasksByListID: ["list1": [makeTask(id: "existing", title: "Existing")]],
            delaysByListID: ["list1": .milliseconds(200)]
        )
        let state = makeState(api: api)
        state.taskLists = [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)]
        state.selectedListId = "list1"
        state.tasks = [makeTask(id: "existing", title: "Existing")]

        let refreshTask = Task { await state.refreshTasks() }
        await waitUntil { state.isLoading }

        await state.addTask(title: "Quick Add")
        XCTAssertEqual(state.tasks.first?.id, "created-Quick Add")

        await refreshTask.value

        // The fetch snapshot predates the add and must be discarded.
        XCTAssertEqual(state.tasks.map(\.id), ["created-Quick Add", "existing"])
        XCTAssertFalse(state.isLoading)
    }

    func testAddTaskDuringListSwitchCommitsToOriginalList() async {
        await checkAddTaskDuringListSwitch(addIsAnsweredFirst: false)
    }

    func testAddTaskAnsweredBeforeTheNewListKeepsThatList() async {
        await checkAddTaskDuringListSwitch(addIsAnsweredFirst: true)
    }

    private func checkAddTaskDuringListSwitch(addIsAnsweredFirst: Bool) async {
        let lists = [
            TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil),
            TaskList(id: "list2", title: "Work", selfLink: nil, updated: nil)
        ]
        let api = DelayedTasksAPI(
            taskLists: lists,
            tasksByListID: [
                "list1": [makeTask(id: "list1-task")],
                "list2": [makeTask(id: "list2-task")]
            ]
        )
        await api.hold(.createTask)
        await api.hold(.listTasks("list2"))
        let state = makeState(api: api)
        state.taskLists = lists
        state.selectedListId = "list1"
        state.tasks = [makeTask(id: "list1-task")]

        let addTaskHandle = Task { await state.addTask(title: "For List 1") }
        await api.arrival(of: .createTask)
        let listSwitch = Task { await state.selectList("list2") }
        await api.arrival(of: .listTasks("list2"))

        if addIsAnsweredFirst {
            await api.answer(.createTask)
            _ = await addTaskHandle.value
            await api.answer(.listTasks("list2"))
            await listSwitch.value
        } else {
            await api.answer(.listTasks("list2"))
            await listSwitch.value
            XCTAssertEqual(state.tasks.map(\.id), ["list2-task"])
            await api.answer(.createTask)
            _ = await addTaskHandle.value
        }

        // The created task belongs to list1 and must not leak into list2.
        XCTAssertEqual(state.selectedListId, "list2")
        XCTAssertEqual(state.tasks.map(\.id), ["list2-task"])
        XCTAssertFalse(state.isLoading)

        // Switching back surfaces it from list1's cache before the refresh lands.
        await api.hold(.listTasks("list1"))
        let switchBack = Task { await state.selectList("list1") }
        await api.arrival(of: .listTasks("list1"))
        XCTAssertEqual(state.selectedListId, "list1")
        XCTAssertTrue(state.tasks.contains { $0.id == "created-For List 1" })
        await api.answer(.listTasks("list1"))
        await switchBack.value
    }

    /// Google answered the refresh before it made the move, but the answer
    /// comes after the move's.
    func testAnOldAnswerDoesNotBringAMovedTaskBackToItsList() async {
        let lists = [
            TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil),
            TaskList(id: "list2", title: "Work", selfLink: nil, updated: nil)
        ]
        let tasks = [makeTask(id: "moved"), makeTask(id: "stays")]
        let api = DelayedTasksAPI(taskLists: lists, tasksByListID: ["list1": tasks, "list2": []])
        await api.setMoveTaskSuccess()
        await api.hold(.moveTask)
        await api.hold(.listTasks("list1"))
        let state = makeState(api: api)
        state.taskLists = lists
        state.selectedListId = "list1"
        state.tasks = tasks

        let move = Task { await state.moveTask(tasks[0], toList: "list2") }
        await api.arrival(of: .moveTask)
        let refresh = Task { await state.refreshTasks() }
        await api.arrival(of: .listTasks("list1"))
        await api.answer(.moveTask)
        await move.value
        await api.answer(.listTasks("list1"))
        await refresh.value

        XCTAssertEqual(state.tasks.map(\.id), ["stays"])
    }

    /// The same for the list the task goes to.
    func testAnOldAnswerDoesNotTakeAMovedTaskOutOfItsNewList() async {
        let lists = [
            TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil),
            TaskList(id: "list2", title: "Work", selfLink: nil, updated: nil)
        ]
        let moved = makeTask(id: "moved")
        let api = DelayedTasksAPI(taskLists: lists, tasksByListID: ["list1": [moved], "list2": []])
        await api.setMoveTaskSuccess()
        await api.hold(.moveTask)
        await api.hold(.listTasks("list2"))
        let state = makeState(api: api)
        state.taskLists = lists
        state.selectedListId = "list1"
        state.tasks = [moved]

        let move = Task { await state.moveTask(moved, toList: "list2") }
        await api.arrival(of: .moveTask)
        let listSwitch = Task { await state.selectList("list2") }
        await api.arrival(of: .listTasks("list2"))
        await api.answer(.moveTask)
        await move.value
        await api.answer(.listTasks("list2"))
        await listSwitch.value

        XCTAssertEqual(state.tasks.map(\.id), ["moved"])
    }

    func testToggleTaskFailureRevertPreservesEditCommittedDuringRequest() async {
        let task = makeTask(id: "t1", title: "Old Title")
        let api = DelayedTasksAPI(
            taskLists: [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)],
            tasksByListID: ["list1": [task]]
        )
        // First update (the toggle) fails slowly; second (the edit) succeeds.
        await api.addUpdateStub(
            forTaskID: "t1",
            delay: .milliseconds(200),
            result: .failure(.serverError(500, "boom"))
        )
        await api.addUpdateStub(
            forTaskID: "t1",
            result: .success(makeTask(id: "t1", title: "New Title", status: .completed))
        )
        let state = makeState(api: api)
        state.taskLists = [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)]
        state.selectedListId = "list1"
        state.tasks = [task]

        let toggleHandle = Task { await state.toggleTask(task) }
        await waitUntil { await api.updateTaskCallCount == 1 }
        XCTAssertTrue(state.tasks[0].isCompleted)

        var edited = state.tasks[0]
        edited.title = "New Title"
        await state.updateTask(edited)
        XCTAssertEqual(state.tasks[0].title, "New Title")

        await toggleHandle.value

        // The failed toggle rewinds only the completion status; the title
        // edit committed while the toggle was in flight survives.
        XCTAssertEqual(state.tasks[0].title, "New Title")
        XCTAssertFalse(state.tasks[0].isCompleted)
        XCTAssertNotNil(state.errorMessage)
    }

    func testMoveTaskFailureRollbackPreservesToggleCommittedDuringMove() async {
        let api = DelayedTasksAPI(
            taskLists: [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)],
            tasksByListID: [:]
        )
        await api.setMoveTaskFailure(delay: .milliseconds(200), error: .serverError(500, "boom"))
        await api.addUpdateStub(
            forTaskID: "second",
            result: .success(makeTask(id: "second", status: .completed, position: "00000000000000000002"))
        )
        let state = makeState(api: api)
        state.taskLists = [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)]
        state.selectedListId = "list1"
        state.tasks = [
            makeTask(id: "first", position: "00000001"),
            makeTask(id: "second", position: "00000002"),
            makeTask(id: "third", position: "00000003")
        ]

        let moveHandle = Task { await state.moveTask(state.tasks[2], toParent: nil, after: "first") }
        await Task.yield()
        XCTAssertEqual(state.rootTasks.map(\.id), ["first", "third", "second"])

        await state.toggleTask(state.tasks.first { $0.id == "second" }!)
        XCTAssertTrue(state.tasks.first { $0.id == "second" }!.isCompleted)

        await moveHandle.value

        // The rollback undoes only the move; the toggle that committed while
        // the move was in flight survives.
        XCTAssertEqual(state.rootTasks.map(\.id), ["first", "second", "third"])
        XCTAssertTrue(state.tasks.first { $0.id == "second" }!.isCompleted)
        XCTAssertNotNil(state.errorMessage)
    }

    // MARK: - Interleaving: sign-out vs. in-flight work

    func testSignOutDuringLoadTaskListsDiscardsResponse() async {
        let api = DelayedTasksAPI(
            taskLists: [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)],
            tasksByListID: [:]
        )
        await api.setListTaskListsDelay(.milliseconds(200))
        let state = makeState(api: api)
        XCTAssertTrue(state.isSignedIn)

        let loadHandle = Task { await state.loadTaskLists() }
        await waitUntil { state.isLoading }

        state.signOut()
        await loadHandle.value

        // The stale response must not repopulate signed-out state or surface
        // a "session expired" error to a user who deliberately signed out.
        XCTAssertFalse(state.isSignedIn)
        XCTAssertTrue(state.taskLists.isEmpty)
        XCTAssertNil(state.selectedListId)
        XCTAssertNil(state.errorMessage)
        XCTAssertFalse(state.hasCompletedInitialTaskLoad)
        XCTAssertFalse(state.isLoading)
    }

    func testSignOutDuringAddTaskDoesNotRestoreClearedState() async {
        let api = DelayedTasksAPI(
            taskLists: [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)],
            tasksByListID: ["list1": []]
        )
        await api.setCreateTaskDelay(.milliseconds(200))
        let state = makeState(api: api)
        state.taskLists = [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)]
        state.selectedListId = "list1"

        let addHandle = Task { await state.addTask(title: "Ghost") }
        await Task.yield()

        state.signOut()
        let created = await addHandle.value

        XCTAssertNil(created)
        XCTAssertTrue(state.tasks.isEmpty)
        XCTAssertNil(state.selectedListId)

        // The sign-out's removeAll must be the final notification operation;
        // no sync may be enqueued after it.
        let notificationService: TestDueDateNotificationService = dueDateNotificationService
        await waitUntil { await notificationService.removeAllCallCount == 1 }
        let events = await dueDateNotificationService.eventLog
        XCTAssertEqual(events, ["removeAll"])
    }

    // MARK: - Menu-bar counter: background sweep and periodic refresh

    private var counterLists: [TaskList] {
        [
            TaskList(id: "l1", title: "Inbox", selfLink: nil, updated: nil),
            TaskList(id: "l2", title: "Work", selfLink: nil, updated: nil),
            TaskList(id: "l3", title: "Home", selfLink: nil, updated: nil)
        ]
    }

    private func makeDueTask(id: String, dueInDays: Int) -> TaskItem {
        var task = makeTask(id: id)
        task.due = DateFormatting.formatGoogleTaskDueDate(
            Calendar.current.date(byAdding: .day, value: dueInDays, to: Date()) ?? Date()
        )
        return task
    }

    /// l1: 2 open + 1 completed; l2: 3 open (one overdue); l3: 1 open.
    private func makeCounterAPI(delaysByListID: [String: Duration] = [:]) -> DelayedTasksAPI {
        DelayedTasksAPI(
            taskLists: counterLists,
            tasksByListID: [
                "l1": [makeTask(id: "a1"), makeTask(id: "a2"), makeTask(id: "a-done", status: .completed)],
                "l2": [makeTask(id: "b1"), makeTask(id: "b2"), makeDueTask(id: "b-overdue", dueInDays: -1)],
                "l3": [makeTask(id: "c1")]
            ],
            delaysByListID: delaysByListID
        )
    }

    func testLoadTaskListsFetchesOtherListsForMenuBarCounterWithoutDelayingTheSelectedList() async {
        let api = makeCounterAPI(delaysByListID: ["l2": .milliseconds(200)])
        let state = makeState(api: api)
        state.menuBarCounterMode = .openTasks
        defer { state.menuBarCounterMode = .off }

        await state.loadTaskLists()

        // The visible load returns as soon as the selected list is in.
        XCTAssertEqual(state.tasks.map(\.id), ["a1", "a2", "a-done"])
        XCTAssertFalse(state.isLoading)
        XCTAssertEqual(state.menuBarPendingCount, 2)
        XCTAssertTrue(state.isMenuBarCountRefreshLoopRunning)

        await waitUntil { state.menuBarPendingCount == 6 }
        XCTAssertEqual(state.menuBarPendingCount, 6)
        XCTAssertFalse(state.isLoading)
        XCTAssertNil(state.errorMessage)
        let calls = await api.listTasksCallsByListID
        XCTAssertEqual(calls["l1"], 1)
        XCTAssertEqual(calls["l2"], 1)
        XCTAssertEqual(calls["l3"], 1)
    }

    func testLoadTaskListsDoesNotFetchOtherListsWhenMenuBarCounterIsOff() async {
        let api = makeCounterAPI()
        let state = makeState(api: api)
        XCTAssertEqual(state.menuBarCounterMode, .off)

        await state.loadTaskLists()
        try? await Task.sleep(for: .milliseconds(50))

        let calls = await api.listTasksCallsByListID
        XCTAssertEqual(calls["l1"], 1)
        XCTAssertNil(calls["l2"])
        XCTAssertNil(calls["l3"])
        XCTAssertEqual(state.menuBarPendingCount, 0)
        XCTAssertFalse(state.isMenuBarCountRefreshLoopRunning)
    }

    func testEnablingMenuBarCounterFetchesOtherListsAndStartsTheLoop() async {
        let api = makeCounterAPI()
        let state = makeState(api: api)
        await state.loadTaskLists()
        XCTAssertFalse(state.isMenuBarCountRefreshLoopRunning)

        state.menuBarCounterMode = .openTasks
        defer { state.menuBarCounterMode = .off }
        XCTAssertTrue(state.isMenuBarCountRefreshLoopRunning)

        await waitUntil { state.menuBarPendingCount == 6 }
        XCTAssertEqual(state.menuBarPendingCount, 6)
        let calls = await api.listTasksCallsByListID
        XCTAssertEqual(calls["l2"], 1)
        XCTAssertEqual(calls["l3"], 1)
    }

    func testSwitchingBetweenOpenAndDueTodayDoesNotRefetch() async {
        let api = makeCounterAPI()
        let state = makeState(api: api)
        state.menuBarCounterMode = .openTasks
        defer { state.menuBarCounterMode = .off }
        await state.loadTaskLists()
        await waitUntil { state.menuBarPendingCount == 6 }
        let callsBefore = await api.listTasksCallsByListID

        state.menuBarCounterMode = .dueToday
        XCTAssertEqual(state.menuBarPendingCount, 1)
        try? await Task.sleep(for: .milliseconds(50))

        let callsAfter = await api.listTasksCallsByListID
        XCTAssertEqual(callsAfter, callsBefore)
        XCTAssertTrue(state.isMenuBarCountRefreshLoopRunning)

        state.menuBarCounterMode = .openTasks
        XCTAssertEqual(state.menuBarPendingCount, 6)
    }

    func testMenuBarCounterRefreshesPeriodicallyAndStopsWhenDisabled() async {
        let api = makeCounterAPI()
        let state = makeState(api: api, menuBarCountRefreshInterval: .milliseconds(20))
        state.menuBarCounterMode = .openTasks
        await state.loadTaskLists()
        await waitUntil { state.menuBarPendingCount == 6 }

        // Ticks re-fetch every list, the selected one included.
        await waitUntil {
            let calls = await api.listTasksCallsByListID
            return (calls["l2"] ?? 0) >= 3 && (calls["l1"] ?? 0) >= 2
        }
        let callsDuring = await api.listTasksCallsByListID
        XCTAssertGreaterThanOrEqual(callsDuring["l2"] ?? 0, 3)
        XCTAssertGreaterThanOrEqual(callsDuring["l1"] ?? 0, 2)

        // A remote change on a non-selected list shows up after the next tick.
        await api.setTasks([makeTask(id: "b1")], for: "l2")
        await waitUntil { state.menuBarPendingCount == 4 }
        XCTAssertEqual(state.menuBarPendingCount, 4)

        state.menuBarCounterMode = .off
        XCTAssertFalse(state.isMenuBarCountRefreshLoopRunning)
        XCTAssertEqual(state.menuBarPendingCount, 0)
        // Let any tick that was mid-flight drain, then the counts must freeze.
        try? await Task.sleep(for: .milliseconds(60))
        let callsAtOff = await api.listTasksCallsByListID
        try? await Task.sleep(for: .milliseconds(100))
        let callsLater = await api.listTasksCallsByListID
        XCTAssertEqual(callsLater, callsAtOff)
    }

    func testPeriodicTickUpdatesSelectedListTasks() async {
        let api = makeCounterAPI()
        let state = makeState(api: api, menuBarCountRefreshInterval: .milliseconds(20))
        state.menuBarCounterMode = .openTasks
        defer { state.menuBarCounterMode = .off }
        await state.loadTaskLists()
        XCTAssertEqual(state.tasks.map(\.id), ["a1", "a2", "a-done"])

        await api.setTasks([makeTask(id: "a-new")], for: "l1")
        await waitUntil { state.tasks.map(\.id) == ["a-new"] }

        XCTAssertEqual(state.tasks.map(\.id), ["a-new"])
        XCTAssertFalse(state.isLoading)
        XCTAssertNil(state.errorMessage)
    }

    func testSignOutStopsMenuBarCounterRefresh() async {
        let api = makeCounterAPI()
        let state = makeState(api: api, menuBarCountRefreshInterval: .milliseconds(20))
        state.menuBarCounterMode = .openTasks
        defer { state.menuBarCounterMode = .off }
        await state.loadTaskLists()
        await waitUntil { state.menuBarPendingCount == 6 }

        state.signOut()

        XCTAssertEqual(state.menuBarPendingCount, 0)
        XCTAssertFalse(state.isMenuBarCountRefreshLoopRunning)
        try? await Task.sleep(for: .milliseconds(60))
        let callsAfterSignOut = await api.listTasksCallsByListID
        try? await Task.sleep(for: .milliseconds(100))
        let callsLater = await api.listTasksCallsByListID
        XCTAssertEqual(callsLater, callsAfterSignOut)
    }

    func testMenuBarCounterBackgroundFetchSwallowsErrors() async {
        let api = makeCounterAPI()
        await api.setListTasksError(.serverError(500, "boom"), for: "l2")
        let state = makeState(api: api)
        state.menuBarCounterMode = .openTasks
        defer { state.menuBarCounterMode = .off }

        await state.loadTaskLists()
        await waitUntil { state.menuBarPendingCount == 3 }

        XCTAssertEqual(state.menuBarPendingCount, 3)
        XCTAssertNil(state.errorMessage)
        XCTAssertFalse(state.isLoading)
        XCTAssertTrue(state.isSignedIn)
    }

    func testMenuBarCounterBackgroundUnauthorizedDoesNotSignOut() async {
        let api = makeCounterAPI()
        await api.setListTasksError(.unauthorized, for: "l2")
        let state = makeState(api: api)
        state.menuBarCounterMode = .openTasks
        defer { state.menuBarCounterMode = .off }

        await state.loadTaskLists()
        await waitUntil { state.menuBarPendingCount == 3 }

        XCTAssertEqual(state.menuBarPendingCount, 3)
        XCTAssertTrue(state.isSignedIn)
        XCTAssertNil(state.errorMessage)
    }

    func testBackgroundSnapshotTakenBeforeALocalChangeIsDiscarded() async {
        let api = makeCounterAPI()
        await api.setMoveTaskSuccess()
        await api.hold(.listTasks("l2"))
        let state = makeState(api: api)
        state.menuBarCounterMode = .openTasks
        defer { state.menuBarCounterMode = .off }

        await state.loadTaskLists()
        // The sweep fetches l2 first, then l3.
        await api.arrival(of: .listTasks("l2"))

        // A local change to l2 while it is in flight makes that snapshot stale.
        await state.moveTask(state.tasks[0], toList: "l2")
        XCTAssertEqual(state.menuBarPendingCount, 2)
        await api.answer(.listTasks("l2"))

        // l3 (fetched after the change) counts; the stale l2 snapshot does not.
        await waitUntil { state.menuBarPendingCount == 3 }
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(state.menuBarPendingCount, 3)

        // The next sweep repairs it (a tick would do the same; re-enabling
        // triggers one deterministically).
        state.menuBarCounterMode = .off
        state.menuBarCounterMode = .openTasks
        await waitUntil { state.menuBarPendingCount == 6 }
        XCTAssertEqual(state.menuBarPendingCount, 6)
    }

    func testBackgroundSnapshotSurvivesAChangeToAnotherList() async {
        let api = makeCounterAPI()
        await api.hold(.listTasks("l2"))
        let state = makeState(api: api)
        state.menuBarCounterMode = .openTasks
        defer { state.menuBarCounterMode = .off }

        await state.loadTaskLists()
        await api.arrival(of: .listTasks("l2"))
        await state.addTask(title: "New")
        XCTAssertEqual(state.menuBarPendingCount, 3)
        await api.answer(.listTasks("l2"))

        await waitUntil { state.menuBarPendingCount == 7 }
        XCTAssertEqual(state.menuBarPendingCount, 7)
        let calls = await api.listTasksCallsByListID
        XCTAssertEqual(calls["l2"], 1)
    }

    /// Off → On while a sweep is mid-flight cancels it and starts a fresh one;
    /// the cancelled sweep unwinding afterwards must not mark the new sweep as
    /// finished (a later tick would then run a duplicate sweep alongside it).
    func testReenablingDuringASweepKeepsTheReplacementSweepTracked() async {
        let api = makeCounterAPI(delaysByListID: ["l2": .milliseconds(150)])
        let state = makeState(api: api)
        state.menuBarCounterMode = .openTasks
        defer { state.menuBarCounterMode = .off }

        await state.loadTaskLists()
        await waitUntil {
            let calls = await api.listTasksCallsByListID
            return calls["l2"] == 1
        }
        XCTAssertTrue(state.isMenuBarCountSweepInFlight)

        // Cancel the in-flight sweep and start its replacement immediately.
        state.menuBarCounterMode = .off
        XCTAssertFalse(state.isMenuBarCountSweepInFlight)
        state.menuBarCounterMode = .openTasks
        XCTAssertTrue(state.isMenuBarCountSweepInFlight)

        // Let the cancelled sweep unwind; the replacement is still on l2's delay.
        try? await Task.sleep(for: .milliseconds(40))
        XCTAssertTrue(state.isMenuBarCountSweepInFlight)

        await waitUntil { state.menuBarPendingCount == 6 }
        await waitUntil { !state.isMenuBarCountSweepInFlight }
        XCTAssertFalse(state.isMenuBarCountSweepInFlight)
        let calls = await api.listTasksCallsByListID
        XCTAssertEqual(calls["l2"], 2)
        XCTAssertEqual(calls["l3"], 1)
    }

    // MARK: - List picker counts

    func testPickerCountsFetchTheListsNotOnScreen() async {
        let api = makeCounterAPI()
        let state = makeState(api: api)
        await state.loadTaskLists()
        XCTAssertEqual(state.openTaskCount(ofListID: "l1"), 2, "the completed task is not counted")
        XCTAssertNil(state.openTaskCount(ofListID: "l2"))

        await state.refreshPickerCounts()

        XCTAssertEqual(state.openTaskCount(ofListID: "l1"), 2)
        XCTAssertEqual(state.openTaskCount(ofListID: "l2"), 3)
        XCTAssertEqual(state.openTaskCount(ofListID: "l3"), 1)
        XCTAssertEqual(state.selectedListId, "l1")
        XCTAssertFalse(state.isLoading)
        let calls = await api.listTasksCallsByListID
        XCTAssertEqual(calls, ["l1": 1, "l2": 1, "l3": 1], "the list on screen is not fetched again")
    }

    func testPickerCountsLeaveListsFetchedInTheLastFiveMinutesAlone() async {
        let clock = PickerCountClock()
        let api = makeCounterAPI()
        let state = makeState(api: api, currentDate: { clock.now })
        await state.loadTaskLists()
        await state.refreshPickerCounts()
        await api.setTasks([makeTask(id: "b1")], for: "l2")

        clock.now += 4 * 60
        await state.refreshPickerCounts()
        XCTAssertEqual(state.openTaskCount(ofListID: "l2"), 3)

        clock.now += 2 * 60
        await state.refreshPickerCounts()
        XCTAssertEqual(state.openTaskCount(ofListID: "l2"), 1)
        let calls = await api.listTasksCallsByListID
        XCTAssertEqual(calls, ["l1": 1, "l2": 2, "l3": 2])
    }

    func testPickerCountsIncludeSubtasksAndFollowLocalChanges() async {
        let api = DelayedTasksAPI(
            taskLists: counterLists,
            tasksByListID: ["l1": [makeTask(id: "p"), makeTask(id: "c", parent: "p")]]
        )
        let state = makeState(api: api)
        await state.loadTaskLists()
        XCTAssertEqual(state.openTaskCount(ofListID: "l1"), 2)

        await state.addTask(title: "New")

        XCTAssertEqual(state.openTaskCount(ofListID: "l1"), 3)
    }

    /// Moving a task into a list never opened leaves only that task known.
    func testPickerDoesNotCountAListOfWhichOnlyAMovedTaskIsKnown() async throws {
        let api = makeCounterAPI()
        await api.setMoveTaskSuccess()
        let state = makeState(api: api)
        await state.loadTaskLists()

        await state.moveTask(try XCTUnwrap(state.tasks.first), toList: "l2")

        XCTAssertEqual(state.openTaskCount(ofListID: "l1"), 1)
        XCTAssertNil(state.openTaskCount(ofListID: "l2"))
        await state.refreshPickerCounts()
        XCTAssertEqual(state.openTaskCount(ofListID: "l2"), 4)
    }

    func testPickerCountsWaitForARunningSweepInsteadOfFetchingTwice() async {
        let api = makeCounterAPI(delaysByListID: ["l2": .milliseconds(100)])
        let state = makeState(api: api)
        state.menuBarCounterMode = .openTasks
        defer { state.menuBarCounterMode = .off }
        await state.loadTaskLists()
        XCTAssertTrue(state.isMenuBarCountSweepInFlight)

        await state.refreshPickerCounts()

        XCTAssertEqual(state.openTaskCount(ofListID: "l2"), 3)
        XCTAssertEqual(state.openTaskCount(ofListID: "l3"), 1)
        let calls = await api.listTasksCallsByListID
        XCTAssertEqual(calls, ["l1": 1, "l2": 1, "l3": 1])
    }

    /// The answer the picker waits for is older than the sweep's.
    func testASweepWaitsForThePickersFetchSoItsNewerCountStays() async {
        let api = makeCounterAPI(delaysByListID: ["l2": .milliseconds(150)])
        let state = makeState(api: api)
        await state.loadTaskLists()
        let picker = Task { await state.refreshPickerCounts() }
        await waitUntil { await api.listTasksCallsByListID["l2"] == 1 }
        await api.setTasks([makeTask(id: "b1")], for: "l2")
        await api.setDelay(nil, for: "l2")

        state.menuBarCounterMode = .openTasks
        defer { state.menuBarCounterMode = .off }
        await picker.value
        await waitUntil { !state.isMenuBarCountSweepInFlight }

        XCTAssertEqual(state.openTaskCount(ofListID: "l2"), 1)
    }

    func testOpeningThePickerAgainWaitsForTheCountsOnTheirWay() async {
        let api = makeCounterAPI(delaysByListID: ["l2": .milliseconds(100)])
        let state = makeState(api: api)
        await state.loadTaskLists()
        let first = Task { await state.refreshPickerCounts() }
        await waitUntil { await api.listTasksCallsByListID["l2"] == 1 }

        await state.refreshPickerCounts()

        XCTAssertEqual(state.openTaskCount(ofListID: "l2"), 3)
        await first.value
        let calls = await api.listTasksCallsByListID
        XCTAssertEqual(calls, ["l1": 1, "l2": 1, "l3": 1])
    }

    func testAFailedPickerCountIsSilentAndLeavesTheOthers() async {
        let api = makeCounterAPI()
        await api.setListTasksError(.unauthorized, for: "l2")
        let state = makeState(api: api)
        await state.loadTaskLists()

        await state.refreshPickerCounts()

        XCTAssertNil(state.openTaskCount(ofListID: "l2"))
        XCTAssertEqual(state.openTaskCount(ofListID: "l3"), 1)
        XCTAssertTrue(state.isSignedIn)
        XCTAssertNil(state.errorMessage)
    }

    // MARK: - Reminders for every list

    private func makeReminderState(interval: Duration = .seconds(300)) -> (AppState, DelayedTasksAPI) {
        let api = makeCounterAPI()
        let state = makeState(api: api, menuBarCountRefreshInterval: interval)
        state.remindsAboutEveryList = true
        return (state, api)
    }

    private func remindedListIDs() async -> Set<String> {
        Set(await dueDateNotificationService.syncCalls.map(\.list.id))
    }

    func testRemindersCoverUnopenedListsWithTheCounterOff() async {
        let (state, _) = makeReminderState()
        defer { state.dueDateNotificationsEnabled = false }
        await state.loadTaskLists()
        await waitUntil { await self.remindedListIDs() == ["l1", "l2", "l3"] }

        let reminded = await remindedListIDs()
        XCTAssertEqual(reminded, ["l1", "l2", "l3"])
        XCTAssertEqual(state.menuBarCounterMode, .off)
        XCTAssertEqual(state.menuBarPendingCount, 0, "no number appears in the menu bar")
        XCTAssertTrue(state.isMenuBarCountRefreshLoopRunning)
        XCTAssertNil(state.errorMessage)
    }

    func testRemindersPickUpATaskAddedElsewhereInAnUnopenedList() async {
        let (state, api) = makeReminderState(interval: .milliseconds(10))
        defer { state.dueDateNotificationsEnabled = false }
        await state.loadTaskLists()
        await waitUntil { await self.remindedListIDs().count == 3 }

        await api.setTasks([makeDueTask(id: "c-new", dueInDays: 1)], for: "l3")
        let service: TestDueDateNotificationService = dueDateNotificationService
        let isReminded: () async -> Bool = {
            await service.syncCalls.contains { $0.list.id == "l3" && $0.tasks.map(\.id) == ["c-new"] }
        }
        await waitUntil(isReminded)
        let reminded = await isReminded()
        XCTAssertTrue(reminded)
    }

    func testTurningRemindersOffStopsFetchingAndOnStartsAgain() async {
        let (state, api) = makeReminderState(interval: .milliseconds(10))
        await state.loadTaskLists()
        await waitUntil { await self.remindedListIDs().count == 3 }

        state.dueDateNotificationsEnabled = false
        XCTAssertFalse(state.isMenuBarCountRefreshLoopRunning)
        XCTAssertFalse(state.isMenuBarCountSweepInFlight)
        try? await Task.sleep(for: .milliseconds(60))
        let callsWhenOff = await api.listTasksCallsByListID
        try? await Task.sleep(for: .milliseconds(100))
        let callsLater = await api.listTasksCallsByListID
        XCTAssertEqual(callsLater, callsWhenOff)

        state.dueDateNotificationsEnabled = true
        XCTAssertTrue(state.isMenuBarCountRefreshLoopRunning)
        await waitUntil { (await api.listTasksCallsByListID["l3"] ?? 0) > (callsWhenOff["l3"] ?? 0) }
        let callsOn = await api.listTasksCallsByListID
        XCTAssertGreaterThan(callsOn["l3"] ?? 0, callsWhenOff["l3"] ?? 0)
        state.dueDateNotificationsEnabled = false
    }

    func testTheCounterAndTheRemindersKeepTheListsLoadedForEachOther() async {
        let (state, _) = makeReminderState()
        await state.loadTaskLists()
        state.menuBarCounterMode = .openTasks
        await waitUntil { state.menuBarPendingCount == 6 }

        state.menuBarCounterMode = .off
        XCTAssertTrue(state.isMenuBarCountRefreshLoopRunning, "the reminders still need the lists")
        state.menuBarCounterMode = .openTasks
        state.dueDateNotificationsEnabled = false
        XCTAssertTrue(state.isMenuBarCountRefreshLoopRunning, "the counter still needs the lists")
        state.menuBarCounterMode = .off
        XCTAssertFalse(state.isMenuBarCountRefreshLoopRunning)
    }

    func testTheCounterSweepUpdatesRemindersToo() async {
        let (state, _) = makeReminderState()
        state.menuBarCounterMode = .openTasks
        await state.loadTaskLists()
        await waitUntil { await self.remindedListIDs().count == 3 }

        let reminded = await remindedListIDs()
        XCTAssertEqual(reminded, ["l1", "l2", "l3"])
        state.menuBarCounterMode = .off
        state.dueDateNotificationsEnabled = false
    }

    func testListsDeletedElsewhereLoseTheirReminders() async {
        let (state, _) = makeReminderState()
        defer { state.dueDateNotificationsEnabled = false }
        state.taskLists = counterLists + [TaskList(id: "gone", title: "Old", selfLink: nil, updated: nil)]
        await state.loadTaskLists()
        let service: TestDueDateNotificationService = dueDateNotificationService
        await waitUntil { await service.removedAllForListIDs == ["gone"] }

        let removed = await service.removedAllForListIDs
        XCTAssertEqual(removed, ["gone"])
    }

    // MARK: - Notification preference toggling

    func testRapidNotificationPreferenceTogglingEndingDisabledRemovesNotifications() async {
        state.selectedListId = "list1"
        state.taskLists = [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)]
        state.tasks = [makeTask()]

        state.dueDateNotificationsEnabled = false
        state.dueDateNotificationsEnabled = true
        state.dueDateNotificationsEnabled = false

        let notificationService: TestDueDateNotificationService = dueDateNotificationService
        await waitUntil { await notificationService.eventLog.count == 3 }

        // Every operation re-reads the final (disabled) preference, so no
        // sync may run and notifications end up removed.
        let events = await dueDateNotificationService.eventLog
        XCTAssertEqual(events, ["removeAll", "removeAll", "removeAll"])
        let syncCallCount = await dueDateNotificationService.syncCalls.count
        XCTAssertEqual(syncCallCount, 0)
    }

    func testRapidNotificationPreferenceTogglingEndingEnabledSyncs() async {
        state.selectedListId = "list1"
        state.taskLists = [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)]
        state.tasks = [makeTask()]

        state.dueDateNotificationsEnabled = false
        state.dueDateNotificationsEnabled = true

        let notificationService: TestDueDateNotificationService = dueDateNotificationService
        await waitUntil { await notificationService.eventLog.count == 2 }

        // Every operation re-reads the final (enabled) preference, so the
        // notifications end up scheduled rather than removed.
        let events = await dueDateNotificationService.eventLog
        XCTAssertEqual(events, ["sync", "sync"])
        let removeAllCallCount = await dueDateNotificationService.removeAllCallCount
        XCTAssertEqual(removeAllCallCount, 0)
    }
}

/// A one-list Google whose move requests stay unanswered until the test
/// finishes them. Every move and fetch is recorded as it starts.
@MainActor
private final class HeldMovesTasksAPI: TasksAPIProtocol {
    /// Moves in the order they arrived: "a after b", "a first".
    private(set) var moves: [String] = []
    private(set) var mostMovesInFlight = 0
    private(set) var fetchesByListID: [String: Int] = [:]
    var fetchCount: Int { fetchesByListID.values.reduce(0, +) }
    var order: [String] { tasksSortedByGooglePosition(tasks).map(\.id) }

    private var tasks: [TaskItem]
    private var held: [CheckedContinuation<APIError?, Never>] = []
    private var answersAtOnce = false

    init(tasks: [TaskItem]) {
        self.tasks = tasks
    }

    /// Answers the oldest unanswered move.
    func finishNextMove(error: APIError? = nil) {
        guard !held.isEmpty else { return XCTFail("no move in flight") }
        held.removeFirst().resume(returning: error)
    }

    /// Answers every unanswered move, and later ones as they arrive (those
    /// always succeed).
    func finishAllMoves(error: APIError? = nil) {
        answersAtOnce = true
        let waiting = held
        held = []
        waiting.forEach { $0.resume(returning: error) }
    }

    func moveTask(
        listId: String,
        taskId: String,
        parentId: String?,
        previousTaskId: String?,
        destinationListId: String?
    ) async throws -> TaskItem {
        moves.append(previousTaskId.map { "\(taskId) after \($0)" } ?? "\(taskId) first")
        if !answersAtOnce {
            let error = await withCheckedContinuation { continuation in
                held.append(continuation)
                mostMovesInFlight = max(mostMovesInFlight, held.count)
            }
            if let error { throw error }
        }
        guard let reordered = tasksReorderedAfterMove(
            tasks,
            movedTaskID: taskId,
            newParentID: parentId,
            previousTaskID: previousTaskId
        ), let moved = reordered.first(where: { $0.id == taskId }) else {
            throw APIError.serverError(400, "Invalid move")
        }
        tasks = reordered
        return moved
    }

    func listTasks(listId: String, showCompleted: Bool, showHidden: Bool) async throws -> [TaskItem] {
        fetchesByListID[listId, default: 0] += 1
        return listId == "list1" ? tasks : []
    }

    func listTaskLists() async throws -> [TaskList] { [] }

    func createTaskList(title: String) async throws -> TaskList {
        throw APIError.serverError(501, "Not implemented")
    }

    func renameTaskList(listId: String, title: String) async throws -> TaskList {
        throw APIError.serverError(501, "Not implemented")
    }

    func deleteTaskList(listId: String) async throws {}

    func createTask(listId: String, title: String, notes: String?, due: String?, parentId: String?) async throws -> TaskItem {
        throw APIError.serverError(501, "Not implemented")
    }

    /// Like Google's PATCH: takes everything but the task's place, and answers
    /// with the place Google has at that moment.
    func updateTask(listId: String, taskId: String, task: TaskItem) async throws -> TaskItem {
        guard let index = tasks.firstIndex(where: { $0.id == taskId }) else { throw APIError.serverError(404, "Not found") }
        var saved = task.stampedAsModified()
        saved.parent = tasks[index].parent
        saved.position = tasks[index].position
        tasks[index] = saved
        savedTaskIDs.append(taskId)
        if holdsSaves {
            await withCheckedContinuation { heldSaves.append($0) }
        }
        return saved
    }

    /// While true, a save's answer waits for `finishSaves()`.
    var holdsSaves = false
    /// Tasks saved, in the order the saves arrived.
    private(set) var savedTaskIDs: [String] = []
    private var heldSaves: [CheckedContinuation<Void, Never>] = []

    func finishSaves() {
        holdsSaves = false
        let waiting = heldSaves
        heldSaves = []
        waiting.forEach { $0.resume() }
    }

    func deleteTask(listId: String, taskId: String) async throws {}
}

private final class PickerCountClock: @unchecked Sendable {
    var now = Date()
}

private actor DelayedTasksAPI: TasksAPIProtocol {
    struct UpdateStub {
        let delay: Duration?
        let result: Result<TaskItem, APIError>
    }

    struct MoveCall: Sendable, Equatable {
        let listId: String
        let taskId: String
        let parentId: String?
        let previousTaskId: String?
        let destinationListId: String?
    }

    /// A request the test answers itself, so that no timing decides which
    /// answer comes first.
    enum Request: Hashable {
        case createTask, moveTask, listTasks(String)
    }

    private var heldRequests: Set<Request> = []
    private var waitingRequests: [Request: [CheckedContinuation<Void, Never>]] = [:]

    private var taskLists: [TaskList]
    private var tasksByListID: [String: [TaskItem]]
    private var delaysByListID: [String: Duration]
    private var listTaskListsDelay: Duration?
    private var createTaskListDelay: Duration?
    private var createTaskListError: APIError?
    private var createTaskDelay: Duration?
    private var updateStubsByTaskID: [String: [UpdateStub]] = [:]
    private var moveTaskDelay: Duration?
    private var moveTaskError: APIError?
    private var moveTaskSucceeds = false
    private(set) var moveCalls: [MoveCall] = []
    private(set) var updateTaskCallCount = 0
    private(set) var createTaskListCallCount = 0
    private(set) var listTasksCallsByListID: [String: Int] = [:]
    private var listTasksErrorsByListID: [String: APIError] = [:]

    init(
        taskLists: [TaskList],
        tasksByListID: [String: [TaskItem]],
        delaysByListID: [String: Duration] = [:]
    ) {
        self.taskLists = taskLists
        self.tasksByListID = tasksByListID
        self.delaysByListID = delaysByListID
    }

    /// Keeps the answer to `request` back until `answer(_:)`.
    func hold(_ request: Request) {
        heldRequests.insert(request)
    }

    /// Returns once `request` has been sent and is waiting for its answer.
    func arrival(of request: Request) async {
        while waitingRequests[request] == nil { try? await Task.sleep(for: .milliseconds(1)) }
    }

    func answer(_ request: Request) {
        heldRequests.remove(request)
        waitingRequests.removeValue(forKey: request)?.forEach { $0.resume() }
    }

    private func waitIfHeld(_ request: Request) async {
        guard heldRequests.contains(request) else { return }
        await withCheckedContinuation { waitingRequests[request, default: []].append($0) }
    }

    func setTasks(_ tasks: [TaskItem], for listID: String) {
        tasksByListID[listID] = tasks
    }

    func setDelay(_ delay: Duration, for listID: String) {
        delaysByListID[listID] = delay
    }

    func setListTaskListsDelay(_ delay: Duration) {
        listTaskListsDelay = delay
    }

    func setCreateTaskDelay(_ delay: Duration) {
        createTaskDelay = delay
    }

    func setCreateTaskListDelay(_ delay: Duration) {
        createTaskListDelay = delay
    }

    func setCreateTaskListFailure(_ error: APIError) {
        createTaskListError = error
    }

    /// Makes `listTasks` throw `error` for `listID` until cleared with `nil`.
    func setListTasksError(_ error: APIError?, for listID: String) {
        listTasksErrorsByListID[listID] = error
    }

    /// Queues one updateTask response for the task; stubs are consumed in call order.
    func addUpdateStub(forTaskID taskID: String, delay: Duration? = nil, result: Result<TaskItem, APIError>) {
        updateStubsByTaskID[taskID, default: []].append(UpdateStub(delay: delay, result: result))
    }

    func setMoveTaskFailure(delay: Duration? = nil, error: APIError) {
        moveTaskDelay = delay
        moveTaskError = error
    }

    /// Makes `moveTask` apply the move to the in-memory lists (after the
    /// optional delay) and return the moved task instead of throwing 501.
    func setMoveTaskSuccess(delay: Duration? = nil) {
        moveTaskDelay = delay
        moveTaskError = nil
        moveTaskSucceeds = true
    }

    func tasks(for listID: String) -> [TaskItem] {
        tasksByListID[listID] ?? []
    }

    func listTaskLists() async throws -> [TaskList] {
        if let listTaskListsDelay {
            try? await Task.sleep(for: listTaskListsDelay)
        }
        return taskLists
    }

    func createTaskList(title: String) async throws -> TaskList {
        createTaskListCallCount += 1
        if let createTaskListDelay {
            try? await Task.sleep(for: createTaskListDelay)
        }
        if let createTaskListError {
            throw createTaskListError
        }
        let list = TaskList(id: "created-list-\(title)", title: title, selfLink: nil, updated: nil)
        taskLists.append(list)
        tasksByListID[list.id] = []
        return list
    }

    func renameTaskList(listId: String, title: String) async throws -> TaskList {
        TaskList(id: listId, title: title, selfLink: nil, updated: nil)
    }

    func deleteTaskList(listId: String) async throws {}

    func setDelay(_ delay: Duration?, for listID: String) {
        delaysByListID[listID] = delay
    }

    func listTasks(listId: String, showCompleted: Bool, showHidden: Bool) async throws -> [TaskItem] {
        listTasksCallsByListID[listId, default: 0] += 1
        // Snapshot before the delay to model a server response computed when
        // the request arrived, not when the response lands.
        let tasks = tasksByListID[listId] ?? []
        await waitIfHeld(.listTasks(listId))
        if let delay = delaysByListID[listId] {
            try? await Task.sleep(for: delay)
        }
        if let error = listTasksErrorsByListID[listId] {
            throw error
        }

        if showCompleted {
            return tasks
        }
        return tasks.filter { !$0.isCompleted }
    }

    func createTask(listId: String, title: String, notes: String?, due: String?, parentId: String?) async throws -> TaskItem {
        await waitIfHeld(.createTask)
        if let createTaskDelay {
            try? await Task.sleep(for: createTaskDelay)
        }
        return TaskItem(
            id: "created-\(title)",
            title: title,
            notes: notes,
            status: .needsAction,
            due: due,
            selfLink: nil,
            parent: parentId,
            position: nil,
            updated: nil
        )
    }

    func updateTask(listId: String, taskId: String, task: TaskItem) async throws -> TaskItem {
        updateTaskCallCount += 1
        guard var stubs = updateStubsByTaskID[taskId], !stubs.isEmpty else {
            throw APIError.serverError(501, "Not implemented")
        }
        let stub = stubs.removeFirst()
        updateStubsByTaskID[taskId] = stubs
        if let delay = stub.delay {
            try? await Task.sleep(for: delay)
        }
        switch stub.result {
        case .success(let updatedTask):
            return updatedTask
        case .failure(let error):
            throw error
        }
    }

    func deleteTask(listId: String, taskId: String) async throws {
        throw APIError.serverError(501, "Not implemented")
    }

    func moveTask(
        listId: String,
        taskId: String,
        parentId: String?,
        previousTaskId: String?,
        destinationListId: String?
    ) async throws -> TaskItem {
        moveCalls.append(MoveCall(
            listId: listId,
            taskId: taskId,
            parentId: parentId,
            previousTaskId: previousTaskId,
            destinationListId: destinationListId
        ))
        await waitIfHeld(.moveTask)
        if let moveTaskDelay {
            try? await Task.sleep(for: moveTaskDelay)
        }
        if let moveTaskError {
            throw moveTaskError
        }
        guard moveTaskSucceeds else {
            throw APIError.serverError(501, "Not implemented")
        }
        if let destinationListId, destinationListId != listId {
            guard let moved = tasksMovingTaskTree(
                taskId,
                from: tasksByListID[listId] ?? [],
                to: tasksByListID[destinationListId] ?? [],
                parentId: parentId,
                previousTaskId: previousTaskId
            ) else {
                throw APIError.serverError(400, "Invalid move")
            }
            tasksByListID[listId] = moved.source
            tasksByListID[destinationListId] = moved.destination
            return moved.movedTask
        }
        guard let reordered = tasksReorderedAfterMove(
            tasksByListID[listId] ?? [],
            movedTaskID: taskId,
            newParentID: parentId,
            previousTaskID: previousTaskId
        ), let movedTask = reordered.first(where: { $0.id == taskId }) else {
            throw APIError.serverError(400, "Invalid move")
        }
        tasksByListID[listId] = reordered
        return movedTask
    }
}

private func requestBodyData(from request: URLRequest) -> Data? {
    if let body = request.httpBody {
        return body
    }
    guard let stream = request.httpBodyStream else { return nil }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 1024)
    while stream.hasBytesAvailable {
        let read = stream.read(&buffer, maxLength: buffer.count)
        guard read > 0 else { break }
        data.append(buffer, count: read)
    }
    return data
}
