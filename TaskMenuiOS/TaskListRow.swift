import Foundation

/// A row among the open tasks: a task, or the one being typed.
enum TaskListRow: Identifiable {
    /// `id` stays the same when Google gives the task its real ID.
    case task(TaskListTaskEntry, id: String)
    case newTask

    static let newTaskID = "new-task"

    var id: String {
        switch self {
        case .task(_, let id): id
        case .newTask: Self.newTaskID
        }
    }
}
