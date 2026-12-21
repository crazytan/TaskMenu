import Foundation

/// Wording for renaming and deleting a list, kept free of AppKit so it can be
/// tested.
enum TaskListManagementPresentation {
    static func renameMenuTitle(listTitle: String) -> String {
        "Rename List “\(listTitle)”…"
    }

    static func deleteMenuTitle(listTitle: String) -> String {
        "Delete List “\(listTitle)”…"
    }

    /// Shown under the greyed-out Delete item: Google refuses to delete the
    /// account's default list.
    static let defaultListDeleteNote = "The default list can't be deleted"

    /// The question asked before deleting a list.
    static func deleteAlert(for summary: TaskListDeletionSummary) -> InAppAlert {
        InAppAlert(icon: .warning, title: "", message: "", buttons: [])
    }

    /// The confirmation's question, with every task counted, subtasks and
    /// completed tasks included.
    static func deleteConfirmationTitle(for summary: TaskListDeletionSummary) -> String {
        switch summary.taskCount {
        case 0:
            "Delete “\(summary.listTitle)”?"
        case 1:
            "Delete “\(summary.listTitle)” and its 1 task?"
        default:
            "Delete “\(summary.listTitle)” and its \(summary.taskCount) tasks?"
        }
    }

    /// The line under the question: how many of those tasks are completed,
    /// which the list hides by default, and that there is no undo.
    static func deleteConfirmationDetail(for summary: TaskListDeletionSummary) -> String {
        let noUndo = "This can't be undone."
        if summary.taskCount == 0 {
            return "It has no tasks. \(noUndo)"
        }
        switch summary.completedTaskCount {
        case 0:
            return noUndo
        case 1:
            return "Includes 1 completed task. \(noUndo)"
        default:
            return "Includes \(summary.completedTaskCount) completed tasks. \(noUndo)"
        }
    }
}
