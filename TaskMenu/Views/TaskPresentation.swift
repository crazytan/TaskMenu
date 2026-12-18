import Foundation
import CoreGraphics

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

/// Sizes of the notes preview under a task row's title.
enum TaskRowNotesPreviewLayout {
    /// A row without a preview, unchanged from before previews existed.
    static let baseRowHeight: CGFloat = 34
    /// One line of the 11.5 pt preview text.
    static let lineHeight: CGFloat = 14
    /// The preview tucks this far up under the title's line box so the two
    /// read as one block.
    static let titleOverlap: CGFloat = 3
    static let fontSize: CGFloat = 11.5

    /// Preview lines the row shows: none without notes, otherwise `maxLines`
    /// (0 when previews are off). Completed tasks keep theirs, dimmed.
    static func lineCount(for task: TaskItem, maxLines: Int) -> Int {
        guard maxLines > 0, taskHasNotesPreview(task) else { return 0 }
        return maxLines
    }

    static func rowHeight(previewLines: Int) -> CGFloat {
        guard previewLines > 0 else { return baseRowHeight }
        return baseRowHeight - titleOverlap + CGFloat(previewLines) * lineHeight
    }
}

struct TaskDetailDueDateState {
    var isEnabled: Bool
    var selection: Date

    init(task: TaskItem, defaultDate: @autoclosure () -> Date = Date()) {
        if let dueDate = task.dueDate {
            isEnabled = true
            selection = dueDate
        } else {
            isEnabled = false
            selection = defaultDate()
        }
    }

    mutating func enable(defaultDate: @autoclosure () -> Date = Date()) {
        guard !isEnabled else { return }
        isEnabled = true
        selection = defaultDate()
    }

    mutating func clear() {
        isEnabled = false
    }

    func applying(to task: TaskItem) -> TaskItem {
        var updatedTask = task
        if isEnabled {
            updatedTask.dueDate = selection
        } else {
            updatedTask.clearDueDate()
        }
        return updatedTask
    }
}

struct TaskListTaskEntry {
    let task: TaskItem
    let indentLevel: Int
    let section: TaskRowSection
    /// A queued edit of this task has not reached Google yet.
    var isPending = false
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
        return pane.isSearching
            ? appState.searchFilteredSubtasks(of: taskID, in: pane)
            : appState.subtasks(of: taskID, in: pane)
    }
}

/// Built once (lazily, like every global) instead of per call: links are
/// detected twice per task-row render and on every keystroke in the notes
/// editor. `NSDataDetector` is immutable once created and safe to match with
/// from several threads at once (the SDK marks it `Sendable`), so one shared
/// instance needs no isolation.
private let taskLinkDetector = try? NSDataDetector(
    types: NSTextCheckingResult.CheckingType.link.rawValue
)

/// A web or mail link found in a task's title or notes. `range` is in UTF-16
/// units, ready for `NSAttributedString`.
struct TaskTextLink: Equatable, Sendable {
    let range: NSRange
    let url: URL
}

/// Finds the links in task text that TaskMenu makes clickable: `http(s)://` and
/// `www.` addresses, and email addresses (as `mailto:`). `NSDataDetector` also
/// reports bare domains, but titles such as "Update README.md" would then turn
/// into links, so a web match has to start with a scheme or `www.`. The text
/// itself is never changed.
func taskTextLinks(in text: String) -> [TaskTextLink] {
    guard text.contains(where: { $0 == "." || $0 == ":" || $0 == "@" }),
          let detector = taskLinkDetector
    else {
        return []
    }

    let nsText = text as NSString
    let matches = detector.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length))
    return matches.compactMap { match in
        guard let url = match.url, let scheme = url.scheme?.lowercased() else { return nil }
        let matchedText = nsText.substring(with: match.range).lowercased()
        switch scheme {
        case "http", "https":
            let isExplicit = matchedText.hasPrefix("http://")
                || matchedText.hasPrefix("https://")
                || matchedText.hasPrefix("www.")
            return isExplicit ? TaskTextLink(range: match.range, url: url) : nil
        case "mailto":
            return TaskTextLink(range: match.range, url: url)
        default:
            return nil
        }
    }
}
