import AppKit
import Foundation
import os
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
    /// The label's own inset, both sides together.
    static let labelPadding: CGFloat = 4

    /// Most preview lines a row may take in a list `listWidth` wide (#63).
    static func maxLines(listWidth: CGFloat) -> Int {
        switch listWidth {
        case 560...: 3
        case 400...: 2
        default: 1
        }
    }

    /// Lines `text` takes when wrapped at `width`, from 1 to `maxLines`.
    /// `singleLineWidth` is its width unwrapped: most notes are clearly short
    /// or clearly long, and need no layout.
    static func wrappedLineCount(
        _ text: NSAttributedString,
        singleLineWidth: CGFloat,
        width: CGFloat,
        maxLines: Int
    ) -> Int {
        guard maxLines > 1, width > 0, singleLineWidth > width else { return 1 }
        guard singleLineWidth < width * CGFloat(maxLines) else { return maxLines }
        let height = text.boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height
        // One line of the same text, so the count doesn't depend on the font.
        let lineHeight = text.boundingRect(
            with: NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height
        guard lineHeight > 0 else { return maxLines }
        return min(max(Int((height / lineHeight).rounded()), 2), maxLines)
    }

    /// Preview lines the row shows: none without notes, otherwise `maxLines`
    /// (0 when previews are off). Completed tasks keep theirs, dimmed.
    static func lineCount(for task: TaskItem, maxLines: Int) -> Int {
        guard maxLines > 0, taskHasNotesPreview(task) else { return 0 }
        return maxLines
    }

    /// The row's height at a text size of `scale`.
    static func rowHeight(previewLines: Int, scale: CGFloat = 1) -> CGFloat {
        guard previewLines > 0 else { return (baseRowHeight * scale).rounded() }
        return ((baseRowHeight - titleOverlap + CGFloat(previewLines) * lineHeight) * scale).rounded()
    }
}

/// What a task row shows for its due date and deadline: one date at most, so
/// titles keep their room in the popover (#45).
struct TaskRowDateLabel: Equatable {
    enum Tone: Equatable {
        case normal
        case dueToday
        case deadlineSoon
        case overdue
    }

    /// The date shown.
    var text: String
    var tone: Tone
    /// Nil without a deadline.
    var flagTone: Tone?
    /// Both dates in full, for the tooltip and VoiceOver. Nil without a
    /// deadline, when `text` says it all.
    var fullDescription: String?

    /// A deadline that is today, tomorrow or past takes the due date's place;
    /// a later one is only a flag beside it, or shows its date when there is
    /// no due date. On completed tasks a deadline is never urgent.
    init?(task: TaskItem, now: Date = Date(), calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        let due = task.dueDate(in: calendar)
        let dueTone: Tone = due.map { date in
            calendar.isDate(date, inSameDayAs: now) ? .dueToday : (date < today ? .overdue : .normal)
        } ?? .normal

        guard let deadline = task.deadlineDate(in: calendar) else {
            guard let due else { return nil }
            text = DateFormatting.relativeString(from: due, relativeTo: now, calendar: calendar)
            tone = dueTone
            return
        }

        let dayAfterTomorrow = calendar.date(byAdding: .day, value: 2, to: today) ?? today
        let deadlineTone: Tone
        if task.isCompleted || deadline >= dayAfterTomorrow {
            deadlineTone = .normal
        } else {
            deadlineTone = deadline < today ? .overdue : .deadlineSoon
        }
        flagTone = deadlineTone
        if let due, deadlineTone == .normal {
            text = DateFormatting.relativeString(from: due, relativeTo: now, calendar: calendar)
            tone = dueTone
        } else {
            text = DateFormatting.relativeString(from: deadline, relativeTo: now, calendar: calendar)
            tone = deadlineTone
        }
        fullDescription = [
            due.map { "Scheduled: \(DateFormatting.displayString($0))" },
            "Deadline: \(DateFormatting.displayString(deadline))"
        ].compactMap { $0 }.joined(separator: "\n")
    }
}

struct TaskDetailDueDateState {
    var isEnabled: Bool
    var selection: Date

    init(task: TaskItem, defaultDate: @autoclosure () -> Date = Date()) {
        self.init(date: task.dueDate, defaultDate: defaultDate())
    }

    init(date: Date?, defaultDate: @autoclosure () -> Date = Date()) {
        if let date {
            isEnabled = true
            selection = date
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

enum TaskDetailDeadline {
    /// Whether the editor's deadline is another day than the one it opened
    /// with, or was set or cleared. Only then is it saved.
    static func isChanged(from original: Date?, to edited: Date?, calendar: Calendar = .current) -> Bool {
        switch (original, edited) {
        case (nil, nil):
            false
        case let (original?, edited?):
            !calendar.isDate(original, inSameDayAs: edited)
        default:
            true
        }
    }

    /// The day "Set" starts from: the due date, or today when that is past
    /// or missing. A deadline before the due date is rarely meant.
    static func defaultDate(dueDate: Date?, now: Date = Date()) -> Date {
        max(dueDate ?? now, now)
    }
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

/// Built once (lazily, like every global) instead of per call: links are
/// detected twice per task-row render and on every keystroke in the notes
/// editor. `NSDataDetector` is immutable once created and safe to match with
/// from several threads at once (the SDK marks it `Sendable`), so one shared
/// instance needs no isolation.
private let taskLinkDetector = try? NSDataDetector(
    types: NSTextCheckingResult.CheckingType.link.rawValue
)

/// A web, mail or app link found in a task's title or notes. `range` is in
/// UTF-16 units, ready for `NSAttributedString`. `appName` names the app that
/// opens an app link (`claude://…` opens in Claude); nil for web and mail.
struct TaskTextLink: Equatable, Sendable {
    let range: NSRange
    let url: URL
    var appName: String? = nil
}

/// Which app links are clickable, and the app on this Mac that opens one.
/// Only the schemes in `allowedSchemes` are considered, because some apps act
/// on a link at once (join a call, run something) and macOS does not ask
/// first; one with no app to open it stays plain text, so a click never ends
/// in an error. Tests inject their own `appName`.
struct TaskAppLinkResolver: Sendable {
    static let allowedSchemes = [
        "claude", "slack", "zoommtg", "msteams", "notion", "obsidian",
        "things", "linear", "figma", "vscode", "message"
    ]

    /// The display name of the app that opens `url`, or nil when none does.
    let appName: @Sendable (URL) -> String?

    init(appName: @escaping @Sendable (URL) -> String?) {
        self.appName = appName
    }

    /// Asks Launch Services, once per scheme per launch: links are detected
    /// on every row render and every keystroke in the notes.
    static let system = TaskAppLinkResolver { url in
        guard let scheme = url.scheme?.lowercased() else { return nil }
        return systemAppNames.withLock { cache in
            if let cached = cache[scheme] { return cached }
            let name = NSWorkspace.shared.urlForApplication(toOpen: url).map {
                FileManager.default.displayName(atPath: $0.path)
                    .replacingOccurrences(of: ".app", with: "", options: [.anchored, .backwards])
            }
            cache[scheme] = .some(name)
            return name
        }
    }

    private static let systemAppNames = OSAllocatedUnfairLock<[String: String?]>(initialState: [:])
}

/// Finds the links in task text that TaskMenu makes clickable: `http(s)://` and
/// `www.` addresses, email addresses (as `mailto:`), and app links whose scheme
/// is in `TaskAppLinkResolver.allowedSchemes` and that an app on this Mac
/// opens. `NSDataDetector` also reports bare domains, but titles such as
/// "Update README.md" would then turn into links, so a web match has to start
/// with a scheme or `www.`, and an app link with its own scheme. The text
/// itself is never changed.
func taskTextLinks(in text: String, appResolver: TaskAppLinkResolver = .system) -> [TaskTextLink] {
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
        case _ where TaskAppLinkResolver.allowedSchemes.contains(scheme):
            guard matchedText.hasPrefix(scheme + ":"), let appName = appResolver.appName(url) else { return nil }
            return TaskTextLink(range: match.range, url: url, appName: appName)
        default:
            return nil
        }
    }
}
