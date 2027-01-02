import Foundation

/// What the open task's screen shows and has not saved yet. Kept outside the
/// screen, which is built anew when the device turns.
@MainActor
@Observable
final class TaskDraft {
    let editor: TaskEditor
    var newSubtask = ""
    /// The notes as typed instead of formatted.
    var editsNotes: Bool
    /// Long notes are cut until Show More or a tap in them.
    var showsAllNotes = false
    fileprivate(set) var isClosed = false
    /// The open subtasks that were ticked with the task.
    @ObservationIgnored private var tickedWithTask: [String] = []

    init(task: TaskItem, listID: String) {
        editor = TaskEditor(task: task, listID: listID)
        // Notes open formatted, a task without any ready to type.
        editsNotes = !editor.hasNotes
    }

    /// `addsSubtask`: false while the user may come right back to a subtask
    /// that is only half typed.
    func save(in state: AppState, addsSubtask: Bool = true) {
        editor.save(in: state)
        guard addsSubtask else { return }
        editor.addSubtask(newSubtask, in: state)
        newSubtask = ""
    }

    /// The circle of the open task: saves what is typed, then ticks or unticks
    /// `task`. Unticking undoes a tick made here, with the subtasks it ticked.
    /// A subtask title still being typed stays where it is.
    func toggleDone(_ task: TaskItem, listID: String, in state: AppState, pane: TaskListPane) {
        let saved = editor.save(in: state)
        let task = state.currentTask(task.id, inList: listID) ?? task
        let subtasks = state.subtasks(of: task.id, inList: state.adoptedListIDs[listID] ?? listID)
        var changed = [task]
        if task.isCompleted {
            let ticked = Set(tickedWithTask.map { state.adoptedTaskIDs[$0] ?? $0 })
            changed += subtasks.filter { $0.isCompleted && ticked.contains($0.id) }
            tickedWithTask = []
        } else {
            tickedWithTask = subtasks.filter { !$0.isCompleted }.map(\.id)
        }
        for task in changed {
            Task {
                await state.finishSaving(saved)
                await state.toggleTask(task, in: pane, listID: listID)
            }
        }
    }
}

/// The draft of the open task. Other screens save it before they move or
/// delete tasks, or sign out.
@MainActor
final class OpenTask {
    private var drafts: [String: TaskDraft] = [:]

    /// The same one until `close`. `id` is the first ID the task had.
    func draft(_ id: String, task: TaskItem, listID: String) -> TaskDraft {
        if let draft = drafts[id] { return draft }
        let draft = TaskDraft(task: task, listID: listID)
        drafts[id] = draft
        return draft
    }

    func save(in state: AppState, addsSubtask: Bool = true) {
        for draft in drafts.values { draft.save(in: state, addsSubtask: addsSubtask) }
    }

    /// Saves and forgets a task whose screen was left.
    func close(_ id: String, in state: AppState) {
        guard let draft = drafts.removeValue(forKey: id) else { return }
        draft.isClosed = true
        draft.save(in: state)
    }

    /// Saves and forgets every task but those open now.
    func close(allBut ids: Set<String>, in state: AppState) {
        let closed = drafts.filter { !ids.contains($0.key) }
        drafts = drafts.filter { ids.contains($0.key) }
        for draft in closed.values {
            draft.isClosed = true
            draft.save(in: state)
        }
    }
}

extension TaskEditor {
    /// Ticks or unticks the checklist box at `location` in the notes, and saves.
    func toggleCheckbox(at location: Int, in state: AppState) {
        guard let toggled = MarkdownEditing.toggleCheckbox(in: notes, boxLocation: location) else { return }
        notes = toggled
        save(in: state)
    }

    /// Saves a new subtask of the task, unless it is blank.
    func addSubtask(_ title: String, in state: AppState) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        let (live, listID) = state.locateTask(original.id, lastListID: listID)
        state.saveNewTask(title: title, parentID: live?.id ?? original.id, listID: listID, isLast: true)
    }
}

extension AppState {
    /// The open task and its list, by the ID it was opened with. In a view also
    /// when the view doesn't show it, as after a tick.
    func openTask(_ id: String, in pane: TaskListPane) -> (task: TaskItem, listID: String)? {
        let id = adoptedTaskIDs[id] ?? id
        guard let listID = listID(ofTaskID: id, in: pane), let task = currentTask(id, inList: listID) else { return nil }
        return (task, listID)
    }
}
