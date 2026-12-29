import Foundation

enum APIError: Error, Sendable {
    case unauthorized
    case insufficientScope
    case networkError(URLError)
    case serverError(Int, String?)
    case decodingError(Error)
}

actor GoogleTasksAPI: TasksAPIProtocol {
    private let tokenProvider: any AccessTokenProviding
    private let session: URLSession
    private let baseURL: String

    init(
        tokenProvider: any AccessTokenProviding,
        session: URLSession = .googleAPI,
        baseURL: String = SharedConstants.googleTasksBaseURL
    ) {
        self.tokenProvider = tokenProvider
        self.session = session
        self.baseURL = baseURL
    }

    // MARK: - Task Lists

    func listTaskLists() async throws -> [TaskList] {
        var allLists: [TaskList] = []
        var pageToken: String?

        repeat {
            var queryItems = [URLQueryItem(name: "maxResults", value: "100")]
            if let pageToken {
                queryItems.append(URLQueryItem(name: "pageToken", value: pageToken))
            }

            let data = try await request(path: "/users/@me/lists", queryItems: queryItems)
            let response = try decode(TaskListCollection.self, from: data)
            allLists.append(contentsOf: response.items ?? [])
            pageToken = response.nextPageToken
        } while pageToken != nil

        return allLists
    }

    func createTaskList(title: String) async throws -> TaskList {
        let bodyData = try JSONSerialization.data(withJSONObject: ["title": title])
        let data = try await request(path: "/users/@me/lists", method: "POST", body: bodyData)
        return try decode(TaskList.self, from: data)
    }

    func renameTaskList(listId: String, title: String) async throws -> TaskList {
        let bodyData = try JSONSerialization.data(withJSONObject: ["title": title])
        let data = try await request(path: "/users/@me/lists/\(listId)", method: "PATCH", body: bodyData)
        return try decode(TaskList.self, from: data)
    }

    func deleteTaskList(listId: String) async throws {
        _ = try await request(path: "/users/@me/lists/\(listId)", method: "DELETE")
    }

    // MARK: - Tasks

    func listTasks(listId: String, showCompleted: Bool = true, showHidden: Bool = true) async throws -> [TaskItem] {
        var allItems: [TaskItem] = []
        var pageToken: String?

        repeat {
            var queryItems = [URLQueryItem]()
            queryItems.append(URLQueryItem(name: "showCompleted", value: String(showCompleted)))
            queryItems.append(URLQueryItem(name: "showHidden", value: String(showHidden)))
            queryItems.append(URLQueryItem(name: "maxResults", value: "100"))
            if let pageToken {
                queryItems.append(URLQueryItem(name: "pageToken", value: pageToken))
            }

            let data = try await request(path: "/lists/\(listId)/tasks", queryItems: queryItems)
            let response = try decode(TaskItemList.self, from: data)
            allItems.append(contentsOf: response.items ?? [])
            pageToken = response.nextPageToken
        } while pageToken != nil

        return allItems
    }

    func createTask(listId: String, title: String, notes: String? = nil, due: String? = nil, parentId: String? = nil) async throws -> TaskItem {
        var body: [String: Any] = ["title": title]
        if let notes { body["notes"] = notes }
        if let due { body["due"] = due }

        var queryItems = [URLQueryItem]()
        if let parentId { queryItems.append(URLQueryItem(name: "parent", value: parentId)) }

        let bodyData = try JSONSerialization.data(withJSONObject: body)
        let data = try await request(path: "/lists/\(listId)/tasks", method: "POST", queryItems: queryItems, body: bodyData)
        return try decode(TaskItem.self, from: data)
    }

    func updateTask(listId: String, taskId: String, task: TaskItem) async throws -> TaskItem {
        try await updateTask(listId: listId, taskId: taskId, task: task, changesDeadline: false)
    }

    func updateTask(listId: String, taskId: String, task: TaskItem, changesDeadline: Bool) async throws -> TaskItem {
        let body = try makeTaskUpdateBody(for: task, changesDeadline: changesDeadline)
        let data = try await request(path: "/lists/\(listId)/tasks/\(taskId)", method: "PATCH", body: body)
        return try decode(TaskItem.self, from: data)
    }

    func deleteTask(listId: String, taskId: String) async throws {
        _ = try await request(path: "/lists/\(listId)/tasks/\(taskId)", method: "DELETE")
    }

    func moveTask(
        listId: String,
        taskId: String,
        parentId: String?,
        previousTaskId: String?,
        destinationListId: String?
    ) async throws -> TaskItem {
        var queryItems = [URLQueryItem]()
        if let parentId { queryItems.append(URLQueryItem(name: "parent", value: parentId)) }
        if let previousTaskId { queryItems.append(URLQueryItem(name: "previous", value: previousTaskId)) }
        // Moves the task out of `listId`, subtasks included.
        if let destinationListId { queryItems.append(URLQueryItem(name: "destinationTasklist", value: destinationListId)) }

        let data = try await request(path: "/lists/\(listId)/tasks/\(taskId)/move", method: "POST", queryItems: queryItems)
        return try decode(TaskItem.self, from: data)
    }

    /// Status-only completion PATCH: sends only `{"status": "completed"}` so
    /// the widget's completion intent does not need notes or a full
    /// `TaskItem` in its snapshot. Overrides the protocol's default
    /// (`updateTask`-based) implementation, which fakes/demo doubles keep
    /// using unmodified.
    func setTaskCompleted(listId: String, taskId: String) async throws -> TaskItem {
        let bodyData = try JSONSerialization.data(withJSONObject: ["status": TaskItem.TaskStatus.completed.rawValue])
        let data = try await request(path: "/lists/\(listId)/tasks/\(taskId)", method: "PATCH", body: bodyData)
        return try decode(TaskItem.self, from: data)
    }

    // MARK: - Private

    private func request(
        path: String,
        method: String = "GET",
        queryItems: [URLQueryItem] = [],
        body: Data? = nil
    ) async throws -> Data {
        let token = try await tokenProvider.validAccessToken()

        var components = URLComponents(string: baseURL + path)!
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }

        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw APIError.networkError(error)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.networkError(URLError(.badServerResponse))
        }

        switch httpResponse.statusCode {
        case 200...299:
            return data
        case 401:
            throw APIError.unauthorized
        case 403 where (try? JSONDecoder().decode(GoogleTasksErrorResponse.self, from: data))?.isInsufficientScope == true:
            throw APIError.insufficientScope
        default:
            let message = String(data: data, encoding: .utf8)
            throw APIError.serverError(httpResponse.statusCode, message)
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw APIError.decodingError(error)
        }
    }

    private func makeTaskUpdateBody(for task: TaskItem, changesDeadline: Bool) throws -> Data {
        var body: [String: Any] = [
            "title": task.title,
            "status": task.status.rawValue,
            "notes": task.notes ?? NSNull(),
            "due": task.due ?? NSNull(),
        ]
        if changesDeadline {
            if let day = task.deadline?.date, let year = day.year, let month = day.month, let dayOfMonth = day.day {
                body["deadline"] = ["date": ["year": year, "month": month, "day": dayOfMonth]]
            } else {
                // null clears the deadline. Google accepts an empty object too,
                // but then keeps the deadline.
                body["deadline"] = NSNull()
            }
        }

        return try JSONSerialization.data(withJSONObject: body)
    }
}

/// Match Google's machine-readable scope errors, never arbitrary 403 messages
/// (which can also describe quotas, Workspace policy, or resource permissions).
struct GoogleTasksErrorResponse: Decodable {
    let error: ErrorBody

    var isInsufficientScope: Bool {
        error.details?.contains { $0.reason == "ACCESS_TOKEN_SCOPE_INSUFFICIENT" } == true
            || error.errors?.contains { $0.domain == "global" && $0.reason == "insufficientPermissions" } == true
    }

    /// Whether a failed request ran into a usage limit, which Google may
    /// report as a 403 instead of a 429. It passes with time, unlike other
    /// 403s; `body` is the message of an `APIError.serverError`.
    static func isUsageLimit(status: Int, body: String?) -> Bool {
        guard status == 403, let body,
              let response = try? JSONDecoder().decode(Self.self, from: Data(body.utf8))
        else { return false }
        let limits: Set<String> = [
            "rateLimitExceeded", "userRateLimitExceeded", "dailyLimitExceeded", "quotaExceeded",
            "RATE_LIMIT_EXCEEDED",
        ]
        let reasons = (response.error.errors ?? []) + (response.error.details ?? [])
        return reasons.contains { $0.reason.map(limits.contains) == true }
    }

    struct ErrorBody: Decodable {
        let details: [Reason]?
        let errors: [Reason]?
    }

    struct Reason: Decodable {
        let domain: String?
        let reason: String?
    }
}

/// Reads the text of an `APIError.serverError`, which is Google's whole
/// response body: usually JSON, sometimes plain text.
enum GoogleErrorText {
    private struct Response: Decodable {
        struct Body: Decodable { let message: String? }
        let error: Body
    }

    /// Google's own sentence, on one line. Nil when there is no text.
    static func message(in body: String?) -> String? {
        guard let body else { return nil }
        let decoded = try? JSONDecoder().decode(Response.self, from: Data(body.utf8))
        let line = (decoded?.error.message ?? body)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return line.isEmpty ? nil : line
    }

    /// Whether Google refused because the task repeats. Its exact wording
    /// isn't documented, so this matches loosely, but not a bare "repeat":
    /// Google calls list-valued JSON fields "repeated" and "repeating" too.
    static func isAboutRepeatingTask(_ body: String?) -> Bool {
        guard let text = body?.lowercased() else { return false }
        return ["recurring", "recurrence", "repeating task", "repeated task", "task repeats"]
            .contains { text.contains($0) }
    }
}

extension URLSession {
    /// The session for Google requests. URLSession's default waits a minute
    /// for a stalled request, so on a network that drops packets (connected
    /// Wi-Fi with no internet, a dead VPN) the refresh button spun for a
    /// minute or more per request. 15 s is an idle limit between bytes, not
    /// a cap on the whole request, so slow but working connections are fine.
    ///
    /// It keeps no answers on disk: `URLSessionConfiguration.default` saved
    /// them, tasks included, where signing out didn't reach them.
    static let googleAPI: URLSession = makeGoogleAPI()

    /// `oldCache` is where earlier versions left Google's answers.
    static func makeGoogleAPI(emptying oldCache: URLCache = .shared) -> URLSession {
        oldCache.removeAllCachedResponses()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 15
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }
}
