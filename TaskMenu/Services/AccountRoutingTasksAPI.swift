import Foundation

/// Google refused one of several accounts' sign-ins. With a single account
/// the plain `APIError` is thrown instead, which ends the whole session.
struct AccountSignInError: Error {
    let accountID: String?
    let error: APIError
}

/// Sends each request to the account that owns the list it is about, so
/// `AppState` and its offline queue work the same with any number of accounts.
/// Google's list ids belong to one account.
@MainActor
final class AccountRoutingTasksAPI: TasksAPIProtocol {
    var sessions: [GoogleAccountSession] = []
    /// The account of a list; nil for a list that is not tagged, which is the
    /// first slot's.
    var accountIDOfList: @MainActor (String) -> String? = { _ in nil }
    private let mainAPI: any TasksAPIProtocol

    /// `mainAPI` is the client of the first slot's account.
    init(mainAPI: any TasksAPIProtocol) {
        self.mainAPI = mainAPI
    }

    private func send<Answer: Sendable>(
        toAccount accountID: String?,
        _ request: @MainActor (any TasksAPIProtocol) async throws -> Answer
    ) async throws -> Answer {
        guard sessions.count > 1 else {
            // The account asked for may have been removed meanwhile.
            if let accountID, let known = sessions.first?.account?.id, known != accountID {
                throw APIError.serverError(404, nil)
            }
            return try await request(sessions.first?.api ?? mainAPI)
        }
        // An account not known here may be the one not identified yet. One
        // that was removed meanwhile has no lists any more.
        guard let session = sessions.first(where: { $0.account?.id == accountID })
            ?? sessions.first(where: { $0.account == nil })
        else { throw APIError.serverError(404, nil) }
        do {
            return try await request(session.api)
        } catch let error as APIError {
            switch error {
            case .unauthorized, .insufficientScope:
                throw AccountSignInError(accountID: session.account?.id, error: error)
            default:
                throw error
            }
        }
    }

    private func send<Answer: Sendable>(
        toList listID: String,
        _ request: @MainActor (any TasksAPIProtocol) async throws -> Answer
    ) async throws -> Answer {
        try await send(toAccount: accountIDOfList(listID), request)
    }

    func listTaskLists() async throws -> [TaskList] {
        try await listTaskLists(accountID: nil)
    }

    func listTaskLists(accountID: String?) async throws -> [TaskList] {
        try await send(toAccount: accountID) { try await $0.listTaskLists() }
    }

    func createTaskList(title: String) async throws -> TaskList {
        try await createTaskList(title: title, accountID: nil)
    }

    func createTaskList(title: String, accountID: String?) async throws -> TaskList {
        try await send(toAccount: accountID) { try await $0.createTaskList(title: title) }
    }

    func renameTaskList(listId: String, title: String) async throws -> TaskList {
        try await send(toList: listId) { try await $0.renameTaskList(listId: listId, title: title) }
    }

    func deleteTaskList(listId: String) async throws {
        try await send(toList: listId) { try await $0.deleteTaskList(listId: listId) }
    }

    func listTasks(listId: String, showCompleted: Bool, showHidden: Bool) async throws -> [TaskItem] {
        try await send(toList: listId) {
            try await $0.listTasks(listId: listId, showCompleted: showCompleted, showHidden: showHidden)
        }
    }

    func createTask(
        listId: String,
        title: String,
        notes: String?,
        due: String?,
        parentId: String?
    ) async throws -> TaskItem {
        try await send(toList: listId) {
            try await $0.createTask(listId: listId, title: title, notes: notes, due: due, parentId: parentId)
        }
    }

    func updateTask(listId: String, taskId: String, task: TaskItem) async throws -> TaskItem {
        try await send(toList: listId) { try await $0.updateTask(listId: listId, taskId: taskId, task: task) }
    }

    func updateTask(
        listId: String,
        taskId: String,
        task: TaskItem,
        changesDeadline: Bool
    ) async throws -> TaskItem {
        try await send(toList: listId) {
            try await $0.updateTask(listId: listId, taskId: taskId, task: task, changesDeadline: changesDeadline)
        }
    }

    func deleteTask(listId: String, taskId: String) async throws {
        try await send(toList: listId) { try await $0.deleteTask(listId: listId, taskId: taskId) }
    }

    func moveTask(
        listId: String,
        taskId: String,
        parentId: String?,
        previousTaskId: String?,
        destinationListId: String?
    ) async throws -> TaskItem {
        try await send(toList: listId) {
            try await $0.moveTask(
                listId: listId,
                taskId: taskId,
                parentId: parentId,
                previousTaskId: previousTaskId,
                destinationListId: destinationListId
            )
        }
    }

    func setTaskCompleted(listId: String, taskId: String) async throws -> TaskItem {
        try await send(toList: listId) { try await $0.setTaskCompleted(listId: listId, taskId: taskId) }
    }
}
