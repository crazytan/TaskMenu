import Foundation

// Which rows a task list has and in what order, for the Mac and the iOS app.

enum TaskRowSection {
    case active
    case completed
}

func completedTasksForFinalSection(_ tasks: [TaskItem]) -> [TaskItem] {
    let taskByID = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
    let completedRoots = tasksSortedByGooglePosition(tasks.filter { task in
        task.isCompleted && (task.parent == nil || task.parent.flatMap { taskByID[$0] } == nil)
    })
    var orderedTasks: [TaskItem] = []

    // Walk all children of completed roots, including incomplete ones, so an
    // orphaned incomplete subtask of a completed parent still renders somewhere.
    func appendCompletedTaskTree(from task: TaskItem) {
        orderedTasks.append(task)
        let children = tasksSortedByGooglePosition(tasks.filter { child in
            child.parent == task.id
        })
        for child in children {
            appendCompletedTaskTree(from: child)
        }
    }

    for task in completedRoots {
        appendCompletedTaskTree(from: task)
    }
    return orderedTasks
}

func completedSubtasksForOpenParent(_ parentID: String, tasks: [TaskItem]) -> [TaskItem] {
    tasksSortedByGooglePosition(tasks.filter { task in
        task.parent == parentID && task.isCompleted
    })
}

func subtasksWithCompletedLast(_ subtasks: [TaskItem]) -> [TaskItem] {
    subtasks.filter { !$0.isCompleted } + subtasks.filter(\.isCompleted)
}

func searchResultCountText(_ count: Int) -> String {
    count == 1 ? "1 result" : "\(count) results"
}

/// Most characters a notes preview keeps: far more than one row line shows
/// (the label truncates the rest), but small enough that long notes cost the
/// same to preview as short ones.
let taskNotesPreviewCharacterLimit = 300

/// The same for lists wide enough for several lines: fills three of them
/// across a very wide popover.
let taskNotesWrappedPreviewCharacterLimit = 2000

/// The task's notes as one run of text for the list row's preview: line
/// breaks and runs of whitespace collapse into single spaces, so a short
/// first line does not leave the rest of the preview empty. The walk stops
/// once `limit` characters are kept, since rows render it several times per
/// pass and notes can run to many kilobytes.
func taskNotesPreview(for task: TaskItem, limit: Int = taskNotesPreviewCharacterLimit) -> String? {
    guard let notes = task.notes else { return nil }
    var preview = ""
    var kept = 0
    var pendingSpace = false
    for character in notes {
        if character.isWhitespace {
            pendingSpace = kept > 0
            continue
        }
        if pendingSpace {
            // Room for the space and the character after it, so a cut
            // preview never ends on a space.
            guard kept + 2 <= limit else { break }
            preview.append(" ")
            kept += 1
            pendingSpace = false
        }
        guard kept < limit else { break }
        preview.append(character)
        kept += 1
    }
    return preview.isEmpty ? nil : preview
}

/// Whether the task has notes a preview would show, without building it:
/// stops at the first visible character.
func taskHasNotesPreview(_ task: TaskItem) -> Bool {
    task.notes?.contains(where: { !$0.isWhitespace }) ?? false
}

struct TaskListTaskEntry {
    var task: TaskItem
    let indentLevel: Int
    let section: TaskRowSection
    /// A queued edit of this task has not reached Google yet.
    var isPending = false
    /// The task's list, named under its title where a view mixes lists.
    var listTag: String?
}

/// Pure read helpers over one pane's tasks and filter (the primary pane when
/// `pane` is nil).
@MainActor
enum TaskListPresentation {
    static func displayRootTasks(from appState: AppState, pane: TaskListPane? = nil) -> [TaskItem] {
        let pane = pane ?? appState.primaryPane
        return pane.isSearching ? appState.searchFilteredRootTasks(in: pane) : appState.rootTasks(in: pane)
    }

    static func incompleteRootTasks(from appState: AppState, pane: TaskListPane? = nil) -> [TaskItem] {
        displayRootTasks(from: appState, pane: pane).filter { !$0.isCompleted }
    }

    /// Task set used to build the final completed section; search-filtered while searching.
    static func completedSectionSourceTasks(from appState: AppState, pane: TaskListPane? = nil) -> [TaskItem] {
        let pane = pane ?? appState.primaryPane
        return pane.isSearching ? appState.searchFilteredTasks(in: pane) : pane.tasks
    }

    /// Children shown under an open parent. While searching, matching subtasks
    /// (complete and incomplete) appear inline for context.
    static func displaySubtasks(of taskID: String, from appState: AppState, pane: TaskListPane? = nil) -> [TaskItem] {
        let pane = pane ?? appState.primaryPane
        // Where subtasks are rows of their own, they are not repeated.
        if appState.savedView(in: pane)?.show.isFlat == true { return [] }
        return pane.isSearching
            ? appState.searchFilteredSubtasks(of: taskID, in: pane)
            : appState.subtasks(of: taskID, in: pane)
    }
}
