import Foundation

/// The rows of a task list: open tasks with their subtasks, then the
/// completed ones. In a view each names its list. Follows the search text while
/// searching.
@MainActor
struct TaskRows {
    var active: [TaskListTaskEntry] = []
    var completed: [TaskListTaskEntry] = []

    var isEmpty: Bool { active.isEmpty && completed.isEmpty }

    init(state: AppState, pane: TaskListPane, showsCompleted: Bool = true) {
        if state.savedView(in: pane)?.show == .completed {
            active = TaskListPresentation.displayRootTasks(from: state, pane: pane).map {
                TaskListTaskEntry(task: $0, indentLevel: 0, section: .completed, listTag: state.listTag(for: $0, in: pane))
            }
            return
        }
        for task in TaskListPresentation.incompleteRootTasks(from: state, pane: pane) {
            active.append(TaskListTaskEntry(
                task: task, indentLevel: 0, section: .active, listTag: state.listTag(for: task, in: pane)
            ))
            // A completed subtask stays under its open parent, after the open ones.
            let subtasks = TaskListPresentation.displaySubtasks(of: task.id, from: state, pane: pane)
            active += subtasksWithCompletedLast(subtasks).filter { showsCompleted || !$0.isCompleted }.map {
                TaskListTaskEntry(task: $0, indentLevel: 1, section: .active)
            }
        }
        guard showsCompleted else { return }
        let source = TaskListPresentation.completedSectionSourceTasks(from: state, pane: pane)
        let sourceIDs = Set(source.map(\.id))
        completed = completedTasksForFinalSection(source).map { task in
            let isSubtask = task.parent.map(sourceIDs.contains) ?? false
            return TaskListTaskEntry(task: task, indentLevel: isSubtask ? 1 : 0, section: .completed)
        }
    }

    /// Open tasks with rows of their own below them, which can be folded.
    var parentIDs: Set<String> { Set(active.filter { $0.indentLevel > 0 }.compactMap(\.task.parent)) }

    /// The open tasks without the subtasks of folded ones.
    func active(folding ids: Set<String>) -> [TaskListTaskEntry] {
        active.filter { entry in entry.indentLevel == 0 || !(entry.task.parent.map(ids.contains) ?? false) }
    }
}

/// What a task list without rows says.
enum EmptyTaskList: Equatable {
    case loading, noSearchResults, noTasks
    /// Never fetched, so whether it has tasks is not known.
    case notLoaded

    @MainActor
    static func reason(in state: AppState, pane: TaskListPane) -> EmptyTaskList {
        if pane.isLoading { return .loading }
        let listIDs = state.savedView(in: pane)?.lists(in: state.taskLists).map(\.id)
            ?? [pane.selectedListId].compactMap(\.self)
        guard !listIDs.isEmpty, listIDs.allSatisfy({ state.cachedTasks(forListID: $0) != nil }) else { return .notLoaded }
        return pane.isSearching ? .noSearchResults : .noTasks
    }
}
