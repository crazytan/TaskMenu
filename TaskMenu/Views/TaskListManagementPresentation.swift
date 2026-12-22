import Foundation

/// Wording for renaming and deleting a list, kept free of AppKit so it can be
/// tested.
enum TaskListManagementPresentation {
    /// The same for every list, so the picker's menu keeps one width.
    static let renameMenuTitle = "Rename List…"
    static let deleteMenuTitle = "Delete List…"

    /// Shown under the greyed-out Delete item: Google refuses to delete the
    /// account's default list.
    static let defaultListDeleteNote = "The default list can't be deleted"

    /// The question asked before deleting a list. It counts every task,
    /// subtasks and completed ones included, and says how many are completed,
    /// which the list hides by default.
    static func deleteAlert(for summary: TaskListDeletionSummary) -> InAppAlert {
        InAppAlert(
            icon: .warning,
            title: "Delete “\(summary.listTitle)”?",
            message: deleteMessage(for: summary),
            buttons: [.cancel, InAppAlert.Button(title: "Delete", role: .destructive)]
        )
    }

    private static func deleteMessage(for summary: TaskListDeletionSummary) -> String {
        let noUndo = "This can't be undone."
        guard summary.taskCount > 0 else { return "It has no tasks. \(noUndo)" }
        let tasks = summary.taskCount == 1 ? "1 task" : "\(summary.taskCount) tasks"
        let completed = summary.completedTaskCount == 0 ? "" : " (\(summary.completedTaskCount) completed)"
        return "Its \(tasks)\(completed) will be deleted from Google Tasks. \(noUndo)"
    }
}
