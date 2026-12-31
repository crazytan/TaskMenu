import Foundation

protocol TasksAPIProtocol: Sendable {
    func listTaskLists() async throws -> [TaskList]
    /// Creates a task list titled `title` and returns the server's copy.
    func createTaskList(title: String) async throws -> TaskList
    /// As `listTaskLists()` and `createTaskList(title:)`, for one of several
    /// accounts; nil is the first slot's. A client of a single account, the
    /// default, has only that one.
    func listTaskLists(accountID: String?) async throws -> [TaskList]
    func createTaskList(title: String, accountID: String?) async throws -> TaskList
    /// Renames task list `listId` to `title` and returns the server's copy.
    func renameTaskList(listId: String, title: String) async throws -> TaskList
    /// Deletes task list `listId` along with every task in it. Google
    /// refuses to delete the account's default list.
    func deleteTaskList(listId: String) async throws
    func listTasks(listId: String, showCompleted: Bool, showHidden: Bool) async throws -> [TaskItem]
    func createTask(listId: String, title: String, notes: String?, due: String?, parentId: String?) async throws -> TaskItem
    func updateTask(listId: String, taskId: String, task: TaskItem) async throws -> TaskItem
    /// `updateTask` that also sends the deadline when `changesDeadline` is
    /// true. Other updates leave it out, so they can't erase a deadline set
    /// elsewhere, and never fail over one Google doesn't allow.
    func updateTask(listId: String, taskId: String, task: TaskItem, changesDeadline: Bool) async throws -> TaskItem
    func deleteTask(listId: String, taskId: String) async throws
    /// Moves a task under `parentId` (top level when nil), directly after
    /// sibling `previousTaskId` (first among siblings when nil). When
    /// `destinationListId` is set, the task leaves `listId` for that list and
    /// `parentId`/`previousTaskId` refer to tasks in the destination list.
    func moveTask(
        listId: String,
        taskId: String,
        parentId: String?,
        previousTaskId: String?,
        destinationListId: String?
    ) async throws -> TaskItem
    /// Marks a task completed. `GoogleTasksAPI` sends a status-only PATCH so
    /// the widget's completion intent does not need to carry an entire
    /// `TaskItem`; the default implementation (below) routes through
    /// `updateTask` with a completed copy so other conformers do not need to
    /// know about completion specifically.
    func setTaskCompleted(listId: String, taskId: String) async throws -> TaskItem
}

extension TasksAPIProtocol {
    func listTaskLists(accountID: String?) async throws -> [TaskList] {
        try await listTaskLists()
    }

    func createTaskList(title: String, accountID: String?) async throws -> TaskList {
        try await createTaskList(title: title)
    }

    /// Same-list move; see the five-argument requirement.
    func moveTask(listId: String, taskId: String, parentId: String?, previousTaskId: String?) async throws -> TaskItem {
        try await moveTask(
            listId: listId,
            taskId: taskId,
            parentId: parentId,
            previousTaskId: previousTaskId,
            destinationListId: nil
        )
    }

    func listTasks(listId: String, showCompleted: Bool = true, showHidden: Bool = true) async throws -> [TaskItem] {
        try await listTasks(listId: listId, showCompleted: showCompleted, showHidden: showHidden)
    }

    func createTask(listId: String, title: String, notes: String? = nil, due: String? = nil, parentId: String? = nil) async throws -> TaskItem {
        try await createTask(listId: listId, title: title, notes: notes, due: due, parentId: parentId)
    }

    /// Default: fakes and demo doubles store the whole task they are given,
    /// deadline included.
    func updateTask(listId: String, taskId: String, task: TaskItem, changesDeadline: Bool) async throws -> TaskItem {
        try await updateTask(listId: listId, taskId: taskId, task: task)
    }

    /// Default: fetches the task from `listId`, marks it completed, and
    /// routes through `updateTask` so `DemoTasksAPI`, the `--testing-window`
    /// fake, and test doubles keep compiling and behaving correctly without
    /// any changes — they already implement `updateTask` by overwriting the
    /// stored task with whatever is passed in, so this preserves every
    /// other field. `GoogleTasksAPI` overrides this with a real,
    /// status-only PATCH.
    func setTaskCompleted(listId: String, taskId: String) async throws -> TaskItem {
        let tasks = try await listTasks(listId: listId)
        guard var task = tasks.first(where: { $0.id == taskId }) else {
            throw APIError.serverError(404, "Task not found")
        }
        task.isCompleted = true
        return try await updateTask(listId: listId, taskId: taskId, task: task)
    }
}
