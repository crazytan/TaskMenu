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

    /// Where the row of a new task goes.
    struct NewRow {
        var parentID: String?
    }

    /// `entries` with the new row last, or under its parent and that one's
    /// open subtasks.
    static func rows(
        _ entries: [TaskListTaskEntry],
        rowID: (String) -> String = { $0 },
        newRow: NewRow? = nil
    ) -> [TaskListRow] {
        var rows = entries.map { TaskListRow.task($0, id: rowID($0.task.id)) }
        guard let newRow else { return rows }
        let sibling = newRow.parentID.flatMap { parentID in
            entries.lastIndex { $0.task.id == parentID || ($0.task.parent == parentID && !$0.task.isCompleted) }
        }
        rows.insert(.newTask, at: sibling.map { $0 + 1 } ?? rows.endIndex)
        return rows
    }
}
