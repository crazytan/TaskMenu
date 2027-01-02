import Foundation

/// The fields of one task while they are being edited. Saves only what the
/// user changed, against the task as it is by then, so a refresh or a tick
/// made meanwhile is kept.
@MainActor
@Observable
final class TaskEditor {
    let listID: String
    var title: String
    var notes: String
    var dueDate: Date?
    var deadline: Date?
    /// The task the fields were last in step with.
    private(set) var original: TaskItem
    /// `original`'s due date as put in `dueDate`. A due date is a day, so
    /// after a change of time zone the same one reads as another moment.
    private var originalDueDate: Date?
    private var originalDeadline: Date?

    init(task: TaskItem, listID: String) {
        self.listID = listID
        original = task
        title = task.title
        notes = task.notes ?? ""
        dueDate = task.dueDate
        originalDueDate = task.dueDate
        deadline = task.deadlineDate
        originalDeadline = task.deadlineDate
    }

    var hasNotes: Bool { notes.contains { !$0.isWhitespace } }

    private var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Takes over what a refresh brought, except in fields being edited.
    func follow(_ task: TaskItem) {
        // A space just typed after the title stays while the title does.
        if trimmedTitle == original.title, task.title != original.title { title = task.title }
        if notes == original.notes ?? "" { notes = task.notes ?? "" }
        if dueDate == originalDueDate {
            dueDate = task.dueDate
            originalDueDate = task.dueDate
        }
        if deadline == originalDeadline {
            deadline = task.deadlineDate
            originalDeadline = task.deadlineDate
        }
        original = task
    }

    /// `task` with the user's changes; nil when there are none. An emptied
    /// title is not saved.
    func changed(_ task: TaskItem) -> TaskItem? {
        var result = task
        if !trimmedTitle.isEmpty, trimmedTitle != original.title { result.title = trimmedTitle }
        if notes != original.notes ?? "" { result.notes = notes.isEmpty ? nil : notes }
        if dueDate != originalDueDate { result.dueDate = dueDate }
        if TaskDetailDeadline.isChanged(from: originalDeadline, to: deadline) { result.deadlineDate = deadline }
        return PendingEditQueue.hasSameFields(result, task) ? nil : result
    }

    /// Saves the changes, if any. They are safe when this returns, see
    /// `AppState.saveEdit`. Returns the changed task.
    @discardableResult
    func save(in state: AppState) -> TaskItem? {
        let (live, listID) = state.locateTask(original.id, lastListID: listID)
        guard let updated = changed(live ?? original) else { return nil }
        state.saveEdit(before: live ?? original, after: updated, listID: listID)
        original = updated
        originalDueDate = dueDate
        originalDeadline = deadline
        return updated
    }
}

extension AppState {
    /// To wait for before ticking a task `TaskEditor.save` just saved. In the
    /// demo that edit only shows once it is sent, and a tick made before then
    /// would send the old title again.
    func finishSaving(_ saved: TaskItem?) async {
        if isDemoMode, let saved { _ = await updateTask(saved) }
    }

    /// A task by its ID, also when that is the temporary one it had before
    /// Google created it.
    func currentTask(_ id: String, inList listID: String) -> TaskItem? {
        let id = adoptedTaskIDs[id] ?? id
        return tasks(in: adoptedListIDs[listID] ?? listID).first { $0.id == id }
    }

    /// A task and its list, also after it moved to another one. The task is
    /// nil once it is gone.
    func locateTask(_ id: String, lastListID: String) -> (task: TaskItem?, listID: String) {
        let lastListID = adoptedListIDs[lastListID] ?? lastListID
        for listID in [lastListID] + taskLists.map(\.id) {
            if let task = currentTask(id, inList: listID) { return (task, listID) }
        }
        return (nil, lastListID)
    }

    /// The ID a task had first, so its screen stays the same one when Google
    /// gives the task its real ID.
    func firstID(ofTask id: String) -> String {
        adoptedTaskIDs.first { $0.value == id }?.key ?? id
    }

    /// Subtasks in Google's order.
    func subtasks(of taskID: String, inList listID: String) -> [TaskItem] {
        tasksSortedByGooglePosition(tasks(in: listID).filter { $0.parent == taskID })
    }
}
