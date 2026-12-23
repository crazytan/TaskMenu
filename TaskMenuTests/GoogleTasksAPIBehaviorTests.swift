import XCTest
@testable import TaskMenu

/// Tests for GoogleTasksAPI behavior: pagination, parameter passing, error handling.
/// Uses MockURLProtocol to simulate HTTP responses.
/// Uses MockURLProtocol.requestLog to inspect requests (avoids captured var issues with Swift 6 concurrency).
@MainActor
final class GoogleTasksAPIBehaviorTests: XCTestCase {
    nonisolated(unsafe) private static var capturedRequestBody: Data?
    private var keychain: InMemoryKeychainService!
    private var api: GoogleTasksAPI!

    override func setUp() async throws {
        MockURLProtocol.reset()

        keychain = InMemoryKeychainService()
        // Pre-load valid tokens so validAccessToken() returns without refreshing
        try? keychain.save(key: Constants.Keychain.accessTokenKey, string: "test-token")
        try? keychain.save(key: Constants.Keychain.refreshTokenKey, string: "test-refresh")
        let futureExpiration = String(Date().addingTimeInterval(3600).timeIntervalSince1970)
        try? keychain.save(key: Constants.Keychain.expirationKey, string: futureExpiration)

        let session = MockURLProtocol.mockSession()
        let authService = GoogleAuthService(keychain: keychain, session: session)
        api = GoogleTasksAPI(authService: authService, session: session)
    }

    override func tearDown() async throws {
        MockURLProtocol.reset()
        try? keychain.deleteAll()
    }

    // MARK: - Pagination

    func testListTasksSinglePage() async throws {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = #"{"items":[{"id":"t1","title":"Task 1","status":"needsAction"},{"id":"t2","title":"Task 2","status":"completed"}]}"#
            return (response, json.data(using: .utf8)!)
        }

        let tasks = try await api.listTasks(listId: "list1")

        XCTAssertEqual(tasks.count, 2)
        XCTAssertEqual(tasks[0].id, "t1")
        XCTAssertEqual(tasks[1].id, "t2")
    }

    func testListTasksMultiplePagesFollowsNextPageToken() async throws {
        MockURLProtocol.requestHandler = { request in
            let url = request.url!.absoluteString
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!

            if url.contains("pageToken=page2") {
                let json = #"{"items":[{"id":"t3","title":"Task 3","status":"needsAction"}]}"#
                return (response, json.data(using: .utf8)!)
            } else {
                let json = #"{"items":[{"id":"t1","title":"Task 1","status":"needsAction"},{"id":"t2","title":"Task 2","status":"needsAction"}],"nextPageToken":"page2"}"#
                return (response, json.data(using: .utf8)!)
            }
        }

        let tasks = try await api.listTasks(listId: "list1")

        XCTAssertEqual(tasks.count, 3)
        XCTAssertEqual(tasks[0].id, "t1")
        XCTAssertEqual(tasks[1].id, "t2")
        XCTAssertEqual(tasks[2].id, "t3")
        // Verify two requests were made (page 1 + page 2)
        XCTAssertEqual(MockURLProtocol.requestLog.count, 2)
    }

    func testListTasksEmptyResponse() async throws {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, #"{"kind":"tasks#tasks"}"#.data(using: .utf8)!)
        }

        let tasks = try await api.listTasks(listId: "list1")

        XCTAssertTrue(tasks.isEmpty)
    }

    // MARK: - Parameter Passing

    func testListTasksShowCompletedFalsePassesQueryParam() async throws {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, #"{"items":[]}"#.data(using: .utf8)!)
        }

        _ = try await api.listTasks(listId: "list1", showCompleted: false, showHidden: false)

        let url = MockURLProtocol.requestLog.last!.url!.absoluteString
        XCTAssertTrue(url.contains("showCompleted=false"))
        XCTAssertTrue(url.contains("showHidden=false"))
    }

    func testListTasksShowCompletedTruePassesQueryParam() async throws {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, #"{"items":[]}"#.data(using: .utf8)!)
        }

        _ = try await api.listTasks(listId: "list1", showCompleted: true, showHidden: true)

        let url = MockURLProtocol.requestLog.last!.url!.absoluteString
        XCTAssertTrue(url.contains("showCompleted=true"))
        XCTAssertTrue(url.contains("showHidden=true"))
    }

    func testListTasksMaxResultsParam() async throws {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, #"{"items":[]}"#.data(using: .utf8)!)
        }

        _ = try await api.listTasks(listId: "list1")

        let url = MockURLProtocol.requestLog.last!.url!.absoluteString
        XCTAssertTrue(url.contains("maxResults=100"))
    }

    func testListTasksIncludesAuthorizationHeader() async throws {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, #"{"items":[]}"#.data(using: .utf8)!)
        }

        _ = try await api.listTasks(listId: "list1")

        let authHeader = MockURLProtocol.requestLog.last!.value(forHTTPHeaderField: "Authorization")
        XCTAssertEqual(authHeader, "Bearer test-token")
    }

    // MARK: - Error Handling

    func testListTasksThrowsUnauthorizedOn401() async {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }

        do {
            _ = try await api.listTasks(listId: "list1")
            XCTFail("Expected unauthorized error")
        } catch let error as APIError {
            if case .unauthorized = error {
                // Expected
            } else {
                XCTFail("Expected .unauthorized, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    func testListTaskListsRecognizesModernAndLegacyScopeErrors() async {
        let bodies = [
            #"{"error":{"details":[{"@type":"type.googleapis.com/google.rpc.ErrorInfo","reason":"ACCESS_TOKEN_SCOPE_INSUFFICIENT","domain":"googleapis.com"}]}}"#,
            #"{"error":{"errors":[{"domain":"global","reason":"insufficientPermissions"}]}}"#,
        ]
        for body in bodies {
            MockURLProtocol.requestHandler = { request in
                let response = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
                return (response, Data(body.utf8))
            }
            do {
                _ = try await api.listTaskLists()
                XCTFail("Expected insufficientScope")
            } catch APIError.insufficientScope {
                // A fresh consent flow is required.
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testOtherForbiddenResponsesRemainServerErrors() async {
        let bodies = [
            #"{"error":{"errors":[{"domain":"usageLimits","reason":"dailyLimitExceeded"}]}}"#,
            #"{"error":{"status":"PERMISSION_DENIED","message":"Workspace policy denied access"}}"#,
            "ACCESS_TOKEN_SCOPE_INSUFFICIENT", // Do not search raw text.
            "",
        ]
        for body in bodies {
            MockURLProtocol.requestHandler = { request in
                let response = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
                return (response, Data(body.utf8))
            }
            do {
                _ = try await api.listTaskLists()
                XCTFail("Expected serverError")
            } catch APIError.serverError(let code, let message) {
                XCTAssertEqual(code, 403)
                XCTAssertEqual(message, body)
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testListTasksThrowsServerErrorOn500() async {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
            let body = "Internal Server Error"
            return (response, body.data(using: .utf8)!)
        }

        do {
            _ = try await api.listTasks(listId: "list1")
            XCTFail("Expected server error")
        } catch let error as APIError {
            if case .serverError(let code, let message) = error {
                XCTAssertEqual(code, 500)
                XCTAssertEqual(message, "Internal Server Error")
            } else {
                XCTFail("Expected .serverError, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    func testListTasksThrowsDecodingErrorOnBadJSON() async {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, "not json".data(using: .utf8)!)
        }

        do {
            _ = try await api.listTasks(listId: "list1")
            XCTFail("Expected decoding error")
        } catch let error as APIError {
            if case .decodingError = error {
                // Expected
            } else {
                XCTFail("Expected .decodingError, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    func testListTasksThrowsNetworkErrorOnURLError() async {
        MockURLProtocol.requestHandler = { _ in
            throw URLError(.notConnectedToInternet)
        }

        do {
            _ = try await api.listTasks(listId: "list1")
            XCTFail("Expected network error")
        } catch let error as APIError {
            if case .networkError(let urlError) = error {
                XCTAssertEqual(urlError.code, .notConnectedToInternet)
            } else {
                XCTFail("Expected .networkError, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    // MARK: - createTask

    func testCreateTaskSendsPostWithJSON() async throws {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = #"{"id":"new1","title":"Buy milk","status":"needsAction"}"#
            return (response, json.data(using: .utf8)!)
        }

        let task = try await api.createTask(listId: "list1", title: "Buy milk")

        XCTAssertEqual(task.id, "new1")
        XCTAssertEqual(task.title, "Buy milk")
        let lastRequest = MockURLProtocol.requestLog.last!
        XCTAssertEqual(lastRequest.httpMethod, "POST")
        XCTAssertEqual(lastRequest.value(forHTTPHeaderField: "Content-Type"), "application/json")
    }

    func testCreateTaskWithNotesAndDue() async throws {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = #"{"id":"new1","title":"Meeting","status":"needsAction","notes":"Room 3","due":"2026-04-01T00:00:00.000Z"}"#
            return (response, json.data(using: .utf8)!)
        }

        let task = try await api.createTask(listId: "list1", title: "Meeting", notes: "Room 3", due: "2026-04-01T00:00:00.000Z")

        XCTAssertEqual(task.id, "new1")
        XCTAssertEqual(task.title, "Meeting")
        XCTAssertEqual(task.notes, "Room 3")
        XCTAssertEqual(task.due, "2026-04-01T00:00:00.000Z")
        let lastRequest = MockURLProtocol.requestLog.last!
        XCTAssertEqual(lastRequest.httpMethod, "POST")
        XCTAssertEqual(lastRequest.value(forHTTPHeaderField: "Content-Type"), "application/json")
    }

    // MARK: - deleteTask

    func testDeleteTaskSendsDeleteMethod() async throws {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }

        try await api.deleteTask(listId: "list1", taskId: "t1")

        XCTAssertEqual(MockURLProtocol.requestLog.last!.httpMethod, "DELETE")
    }

    // MARK: - moveTask

    func testMoveTaskSendsPostToMoveEndpointWithParentAndPrevious() async throws {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = #"{"id":"t1","title":"Task","status":"needsAction","parent":"p1","position":"00000000000000000001"}"#
            return (response, json.data(using: .utf8)!)
        }

        let result = try await api.moveTask(listId: "list1", taskId: "t1", parentId: "p1", previousTaskId: "t0")

        let request = MockURLProtocol.requestLog.last!
        XCTAssertEqual(request.httpMethod, "POST")
        let url = request.url!.absoluteString
        XCTAssertTrue(url.contains("/lists/list1/tasks/t1/move"))
        XCTAssertTrue(url.contains("parent=p1"))
        XCTAssertTrue(url.contains("previous=t0"))
        XCTAssertEqual(result.parent, "p1")
    }

    func testMoveTaskOmitsNilParentAndPrevious() async throws {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = #"{"id":"t1","title":"Task","status":"needsAction","position":"00000000000000000000"}"#
            return (response, json.data(using: .utf8)!)
        }

        _ = try await api.moveTask(listId: "list1", taskId: "t1", parentId: nil, previousTaskId: nil)

        let url = MockURLProtocol.requestLog.last!.url!.absoluteString
        XCTAssertTrue(url.contains("/lists/list1/tasks/t1/move"))
        XCTAssertFalse(url.contains("parent="))
        XCTAssertFalse(url.contains("previous="))
    }

    func testMoveTaskSendsDestinationTasklistQuery() async throws {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = #"{"id":"t1","title":"Task","status":"needsAction","position":"00000000000000000000"}"#
            return (response, json.data(using: .utf8)!)
        }

        let result = try await api.moveTask(
            listId: "list1",
            taskId: "t1",
            parentId: nil,
            previousTaskId: nil,
            destinationListId: "list2"
        )

        let request = MockURLProtocol.requestLog.last!
        XCTAssertEqual(request.httpMethod, "POST")
        let url = request.url!.absoluteString
        XCTAssertTrue(url.contains("/lists/list1/tasks/t1/move"))
        XCTAssertTrue(url.contains("destinationTasklist=list2"))
        XCTAssertFalse(url.contains("parent="))
        XCTAssertFalse(url.contains("previous="))
        XCTAssertNil(request.httpBody)
        XCTAssertEqual(result.id, "t1")
    }

    func testMoveTaskOmitsDestinationTasklistWhenNil() async throws {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = #"{"id":"t1","title":"Task","status":"needsAction","position":"00000000000000000000"}"#
            return (response, json.data(using: .utf8)!)
        }

        _ = try await api.moveTask(listId: "list1", taskId: "t1", parentId: "p1", previousTaskId: nil)

        let url = MockURLProtocol.requestLog.last!.url!.absoluteString
        XCTAssertTrue(url.contains("parent=p1"))
        XCTAssertFalse(url.contains("destinationTasklist"))
    }

    // MARK: - updateTask

    func testUpdateTaskSendsPatchMethod() async throws {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = #"{"id":"t1","title":"Updated","status":"completed"}"#
            return (response, json.data(using: .utf8)!)
        }

        let task = TaskItem(id: "t1", title: "Updated", notes: nil, status: .completed, due: nil, selfLink: nil, parent: nil, position: nil, updated: nil)
        let result = try await api.updateTask(listId: "list1", taskId: "t1", task: task)

        XCTAssertEqual(MockURLProtocol.requestLog.last!.httpMethod, "PATCH")
        XCTAssertEqual(result.title, "Updated")
        XCTAssertTrue(result.isCompleted)
    }

    func testUpdateTaskSendsNullForClearedDueAndNotes() async throws {
        Self.capturedRequestBody = nil
        MockURLProtocol.requestHandler = { request in
            Self.capturedRequestBody = requestBodyData(from: request)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = #"{"id":"t1","title":"Updated","status":"needsAction"}"#
            return (response, json.data(using: .utf8)!)
        }

        let task = TaskItem(
            id: "t1",
            title: "Updated",
            notes: nil,
            status: .needsAction,
            due: nil,
            selfLink: nil,
            parent: nil,
            position: nil,
            updated: nil
        )

        _ = try await api.updateTask(listId: "list1", taskId: "t1", task: task)

        let bodyData = try XCTUnwrap(Self.capturedRequestBody)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])

        XCTAssertEqual(body["title"] as? String, "Updated")
        XCTAssertEqual(body["status"] as? String, "needsAction")
        XCTAssertTrue(body["notes"] is NSNull)
        XCTAssertTrue(body["due"] is NSNull)
    }

    func testUpdateTaskSendsDueDateInPatchBody() async throws {
        Self.capturedRequestBody = nil
        MockURLProtocol.requestHandler = { request in
            Self.capturedRequestBody = requestBodyData(from: request)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = #"{"id":"t1","title":"Updated","status":"needsAction","due":"2026-04-02T00:00:00.000Z"}"#
            return (response, json.data(using: .utf8)!)
        }

        let task = TaskItem(
            id: "t1",
            title: "Updated",
            notes: nil,
            status: .needsAction,
            due: "2026-04-02T00:00:00.000Z",
            selfLink: nil,
            parent: nil,
            position: nil,
            updated: nil
        )

        _ = try await api.updateTask(listId: "list1", taskId: "t1", task: task)

        let bodyData = try XCTUnwrap(Self.capturedRequestBody)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])

        XCTAssertEqual(body["due"] as? String, "2026-04-02T00:00:00.000Z")
    }

    func testUpdateTaskSendsDeadlineOnlyWhenItChanged() async throws {
        MockURLProtocol.requestHandler = { request in
            Self.capturedRequestBody = requestBodyData(from: request)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"id":"t1","title":"Updated","status":"needsAction"}"#.utf8))
        }
        func sentDeadline(_ task: TaskItem, changesDeadline: Bool) async throws -> Any? {
            Self.capturedRequestBody = nil
            _ = try await api.updateTask(listId: "list1", taskId: "t1", task: task, changesDeadline: changesDeadline)
            let bodyData = try XCTUnwrap(Self.capturedRequestBody)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
            return body["deadline"]
        }
        var task = TaskItem(id: "t1", title: "Updated", notes: nil, status: .needsAction, due: nil, selfLink: nil, parent: nil, position: nil, updated: nil)
        task.deadline = TaskDeadline(year: 2027, month: 1, day: 9)

        let untouched = try await sentDeadline(task, changesDeadline: false)
        XCTAssertNil(untouched)

        let changed = try await sentDeadline(task, changesDeadline: true)
        XCTAssertEqual(changed as? [String: [String: Int]], ["date": ["year": 2027, "month": 1, "day": 9]])

        task.deadline = nil
        let cleared = try await sentDeadline(task, changesDeadline: true)
        XCTAssertTrue(cleared is NSNull, "null clears it")
    }

    /// Google answers 200 to an empty deadline object but keeps the deadline;
    /// only null clears it. The handler below merges a PATCH the same way.
    func testClearingADeadlineRemovesItFromTheStoredTask() async throws {
        nonisolated(unsafe) var stored: [String: Any] = [
            "id": "t1", "title": "Renew passport", "status": "needsAction",
            "deadline": ["date": ["year": 2027, "month": 1, "day": 9]],
        ]
        MockURLProtocol.requestHandler = { request in
            let body = try JSONSerialization.jsonObject(with: requestBodyData(from: request) ?? Data()) as? [String: Any]
            for (field, value) in body ?? [:] {
                if value is NSNull {
                    stored[field] = nil
                } else if (value as? [String: Any])?.isEmpty != true {
                    stored[field] = value
                }
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, try JSONSerialization.data(withJSONObject: stored))
        }
        var task = TaskItem(id: "t1", title: "Renew passport abroad", notes: nil, status: .needsAction, due: nil, selfLink: nil, parent: nil, position: nil, updated: nil)

        let renamed = try await api.updateTask(listId: "list1", taskId: "t1", task: task, changesDeadline: false)
        XCTAssertEqual(renamed.title, "Renew passport abroad")
        XCTAssertEqual(renamed.deadline, TaskDeadline(year: 2027, month: 1, day: 9))

        task.deadline = nil
        let cleared = try await api.updateTask(listId: "list1", taskId: "t1", task: task, changesDeadline: true)
        XCTAssertNil(cleared.deadline)
    }

    // MARK: - listTaskLists

    func testListTaskListsReturnsLists() async throws {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = #"{"items":[{"id":"l1","title":"My Tasks"},{"id":"l2","title":"Work"}]}"#
            return (response, json.data(using: .utf8)!)
        }

        let lists = try await api.listTaskLists()

        XCTAssertEqual(lists.count, 2)
        XCTAssertEqual(lists[0].id, "l1")
        XCTAssertEqual(lists[1].title, "Work")
        XCTAssertTrue(MockURLProtocol.requestLog.last!.url!.absoluteString.contains("/users/@me/lists"))
    }

    func testListTaskListsMultiplePagesFollowsNextPageToken() async throws {
        MockURLProtocol.requestHandler = { request in
            let url = request.url!.absoluteString
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!

            if url.contains("pageToken=page2") {
                let json = #"{"items":[{"id":"l3","title":"Errands"}]}"#
                return (response, json.data(using: .utf8)!)
            } else {
                let json = #"{"items":[{"id":"l1","title":"My Tasks"},{"id":"l2","title":"Work"}],"nextPageToken":"page2"}"#
                return (response, json.data(using: .utf8)!)
            }
        }

        let lists = try await api.listTaskLists()

        XCTAssertEqual(lists.map(\.id), ["l1", "l2", "l3"])
        // Verify two requests were made (page 1 + page 2)
        XCTAssertEqual(MockURLProtocol.requestLog.count, 2)
        XCTAssertTrue(MockURLProtocol.requestLog.first!.url!.absoluteString.contains("maxResults=100"))
    }

    // MARK: - createTaskList

    func testCreateTaskListPostsTitleToUsersMeLists() async throws {
        Self.capturedRequestBody = nil
        MockURLProtocol.requestHandler = { request in
            Self.capturedRequestBody = requestBodyData(from: request)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, #"{"id":"list-new","title":"Errands"}"#.data(using: .utf8)!)
        }

        let list = try await api.createTaskList(title: "Errands")

        XCTAssertEqual(list.id, "list-new")
        XCTAssertEqual(list.title, "Errands")
        let lastRequest = try XCTUnwrap(MockURLProtocol.requestLog.last)
        XCTAssertEqual(lastRequest.httpMethod, "POST")
        let path = try XCTUnwrap(lastRequest.url?.path)
        XCTAssertTrue(path.hasSuffix("/users/@me/lists"), path)
        XCTAssertFalse(path.contains("/lists/list"), path)
        XCTAssertEqual(lastRequest.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(lastRequest.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
        let bodyData = try XCTUnwrap(Self.capturedRequestBody)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: String])
        XCTAssertEqual(body, ["title": "Errands"])
    }

    func testCreateTaskListThrowsServerErrorOn500() async {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
            return (response, Data("boom".utf8))
        }

        do {
            _ = try await api.createTaskList(title: "Errands")
            XCTFail("Expected serverError")
        } catch let APIError.serverError(code, _) {
            XCTAssertEqual(code, 500)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    // MARK: - renameTaskList / deleteTaskList

    func testRenameTaskListPatchesTitleOnTheListURL() async throws {
        Self.capturedRequestBody = nil
        MockURLProtocol.requestHandler = { request in
            Self.capturedRequestBody = requestBodyData(from: request)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, #"{"id":"list-1","title":"Errands"}"#.data(using: .utf8)!)
        }

        let list = try await api.renameTaskList(listId: "list-1", title: "Errands")

        XCTAssertEqual(list.id, "list-1")
        XCTAssertEqual(list.title, "Errands")
        XCTAssertEqual(MockURLProtocol.requestLog.count, 1)
        let lastRequest = try XCTUnwrap(MockURLProtocol.requestLog.last)
        XCTAssertEqual(lastRequest.httpMethod, "PATCH")
        let path = try XCTUnwrap(lastRequest.url?.path)
        XCTAssertTrue(path.hasSuffix("/users/@me/lists/list-1"), path)
        XCTAssertEqual(lastRequest.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(lastRequest.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
        let bodyData = try XCTUnwrap(Self.capturedRequestBody)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: String])
        XCTAssertEqual(body, ["title": "Errands"], "only the title is sent")
    }

    func testRenameTaskListThrowsServerErrorOn500() async {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
            return (response, Data("boom".utf8))
        }

        do {
            _ = try await api.renameTaskList(listId: "list-1", title: "Errands")
            XCTFail("Expected serverError")
        } catch let APIError.serverError(code, _) {
            XCTAssertEqual(code, 500)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testDeleteTaskListSendsDeleteToTheListURL() async throws {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }

        try await api.deleteTaskList(listId: "list-1")

        XCTAssertEqual(MockURLProtocol.requestLog.count, 1)
        let lastRequest = try XCTUnwrap(MockURLProtocol.requestLog.last)
        XCTAssertEqual(lastRequest.httpMethod, "DELETE")
        let path = try XCTUnwrap(lastRequest.url?.path)
        XCTAssertTrue(path.hasSuffix("/users/@me/lists/list-1"), path)
        XCTAssertFalse(path.hasSuffix("/tasks"), "the list itself, not its tasks: \(path)")
        XCTAssertEqual(lastRequest.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
    }

    /// Errors from the delete reach the caller unchanged.
    func testDeleteTaskListThrowsServerErrorOn400() async {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
            return (response, Data("Invalid Value".utf8))
        }

        do {
            try await api.deleteTaskList(listId: "list-1")
            XCTFail("Expected serverError")
        } catch let APIError.serverError(code, _) {
            XCTAssertEqual(code, 400)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testListTaskListsEmptyReturnsEmptyArray() async throws {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, #"{"kind":"tasks#taskLists"}"#.data(using: .utf8)!)
        }

        let lists = try await api.listTaskLists()

        XCTAssertTrue(lists.isEmpty)
    }

    // MARK: - setTaskCompleted

    func testSetTaskCompletedSendsStatusOnlyPatchToTaskURL() async throws {
        Self.capturedRequestBody = nil
        MockURLProtocol.requestHandler = { request in
            Self.capturedRequestBody = requestBodyData(from: request)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = #"{"id":"t1","title":"Buy milk","status":"completed"}"#
            return (response, json.data(using: .utf8)!)
        }

        let task = try await api.setTaskCompleted(listId: "list1", taskId: "t1")

        let request = try XCTUnwrap(MockURLProtocol.requestLog.last)
        XCTAssertEqual(request.httpMethod, "PATCH")
        let path = try XCTUnwrap(request.url?.path)
        XCTAssertTrue(path.hasSuffix("/lists/list1/tasks/t1"), path)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")

        let bodyData = try XCTUnwrap(Self.capturedRequestBody)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: String])
        XCTAssertEqual(body, ["status": "completed"])

        XCTAssertEqual(task.id, "t1")
        XCTAssertTrue(task.isCompleted)
    }

    func testSetTaskCompletedWithRealisticGoogleIdsBuildsCorrectURL() async throws {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = #"{"id":"MDEyMzQ1Njc4OTAxMjM0NTY3ODk","title":"Task","status":"completed"}"#
            return (response, json.data(using: .utf8)!)
        }

        // Realistic Google Tasks list/task IDs: base64url-ish, long, mixed case.
        let listId = "MDppMTIzNDU2Nzg5MDEyMzQ1Njc4OTow"
        let taskId = "MDEyMzQ1Njc4OTAxMjM0NTY3ODk"
        _ = try await api.setTaskCompleted(listId: listId, taskId: taskId)

        let url = try XCTUnwrap(MockURLProtocol.requestLog.last?.url?.absoluteString)
        XCTAssertTrue(url.contains("/lists/\(listId)/tasks/\(taskId)"), url)
    }

    func testSetTaskCompletedThrowsUnauthorizedOn401() async {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }

        do {
            _ = try await api.setTaskCompleted(listId: "list1", taskId: "t1")
            XCTFail("Expected unauthorized error")
        } catch APIError.unauthorized {
            // expected
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    func testSetTaskCompletedThrowsServerErrorOn404() async {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
            return (response, Data("Not Found".utf8))
        }

        do {
            _ = try await api.setTaskCompleted(listId: "list1", taskId: "missing")
            XCTFail("Expected server error")
        } catch APIError.serverError(let code, let message) {
            XCTAssertEqual(code, 404)
            XCTAssertEqual(message, "Not Found")
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    func testSetTaskCompletedThrowsServerErrorOn429() async {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil, headerFields: nil)!
            return (response, Data("Too Many Requests".utf8))
        }

        do {
            _ = try await api.setTaskCompleted(listId: "list1", taskId: "t1")
            XCTFail("Expected server error")
        } catch APIError.serverError(let code, _) {
            XCTAssertEqual(code, 429)
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    func testSetTaskCompletedThrowsServerErrorOn500() async {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
            return (response, Data("Internal Server Error".utf8))
        }

        do {
            _ = try await api.setTaskCompleted(listId: "list1", taskId: "t1")
            XCTFail("Expected server error")
        } catch APIError.serverError(let code, _) {
            XCTAssertEqual(code, 500)
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    func testSetTaskCompletedThrowsNetworkErrorOnURLError() async {
        MockURLProtocol.requestHandler = { _ in
            throw URLError(.notConnectedToInternet)
        }

        do {
            _ = try await api.setTaskCompleted(listId: "list1", taskId: "t1")
            XCTFail("Expected network error")
        } catch APIError.networkError(let urlError) {
            XCTAssertEqual(urlError.code, .notConnectedToInternet)
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
    }

    // MARK: - AccessTokenProviding seam

    func testGoogleTasksAPIWorksWithFakeAccessTokenProvider() async throws {
        struct FakeAccessTokenProvider: AccessTokenProviding {
            let token: String
            func validAccessToken() async throws -> String { token }
        }

        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, #"{"items":[{"id":"t1","title":"Task 1","status":"needsAction"}]}"#.data(using: .utf8)!)
        }

        let session = MockURLProtocol.mockSession()
        let fakeAPI = GoogleTasksAPI(tokenProvider: FakeAccessTokenProvider(token: "fake-token"), session: session)

        let tasks = try await fakeAPI.listTasks(listId: "list1")

        XCTAssertEqual(tasks.count, 1)
        XCTAssertEqual(MockURLProtocol.requestLog.last?.value(forHTTPHeaderField: "Authorization"), "Bearer fake-token")
    }
}

private func requestBodyData(from request: URLRequest) -> Data? {
    if let body = request.httpBody {
        return body
    }

    guard let stream = request.httpBodyStream else {
        return nil
    }

    stream.open()
    defer { stream.close() }

    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 1024)

    while stream.hasBytesAvailable {
        let bytesRead = stream.read(&buffer, maxLength: buffer.count)
        guard bytesRead > 0 else { break }
        data.append(buffer, count: bytesRead)
    }

    return data
}
