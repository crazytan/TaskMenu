import Foundation

/// What deleting a list would remove, fetched from Google just before the
/// app asks for confirmation.
struct TaskListDeletionSummary: Equatable, Sendable {
    let listID: String
    let listTitle: String
    /// Every task in the list, subtasks and completed tasks included.
    let taskCount: Int
    let completedTaskCount: Int
}
