import Foundation

/// Wording for renaming and deleting a list, kept free of AppKit so it can be
/// tested.
enum TaskListManagementPresentation {
    static func renameMenuTitle(listTitle: String) -> String { "" }
    static func deleteMenuTitle(listTitle: String) -> String { "" }
    static let defaultListDeleteNote = ""
    static func deleteConfirmationTitle(for summary: TaskListDeletionSummary) -> String { "" }
    static func deleteConfirmationDetail(for summary: TaskListDeletionSummary) -> String { "" }
}
