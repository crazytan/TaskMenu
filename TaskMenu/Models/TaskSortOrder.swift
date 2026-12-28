import Foundation

/// How root tasks are ordered in the task list. Subtasks always keep Google's
/// sibling order under their parent, and the completed section is unaffected.
/// Any order can also be reversed (`tasksSorted(_:by:reversed:calendar:)`).
enum TaskSortOrder: String, Codable, Sendable, CaseIterable {
    /// Google's `position` order — the order shown on the Google Tasks website.
    case myOrder
    /// Ascending due date, undated tasks last, ties broken by Google position.
    case dueDate
    /// Most recently changed first (Google's `updated` timestamp), tasks
    /// without one last, ties broken by Google position. The Tasks API has no
    /// creation time, so this is the closest exact "recent" ordering.
    case lastModified

    /// Menu title shown in the "Sort by" submenu.
    var displayName: String {
        switch self {
        case .myOrder: "My order"
        case .dueDate: "Scheduled"
        case .lastModified: "Last modified"
        }
    }
}

/// Orders tasks by due date ascending (overdue first), all dated tasks before
/// undated ones, and falls back to Google position (`tasksSortedByGooglePosition`)
/// for tasks due on the same day and for the undated tail. Due dates are
/// compared as the local calendar day `TaskItem.dueDate(in:)` resolves them to.
/// `reversed` puts the latest due date first; the undated tail and the
/// position tie-break are kept either way.
func tasksSortedByDueDate(_ tasks: [TaskItem], reversed: Bool = false, calendar: Calendar = .current) -> [TaskItem] {
    tasksSortedByKey(tasks, newestFirst: reversed) { $0.dueDate(in: calendar) }
}

/// Orders tasks by Google's `updated` timestamp, most recent first, with tasks
/// whose timestamp is missing or unparseable last and ties broken by Google
/// position. `reversed` puts the least recently changed first; the tail of
/// tasks without a timestamp and the position tie-break are kept either way.
func tasksSortedByLastModified(_ tasks: [TaskItem], reversed: Bool = false) -> [TaskItem] {
    tasksSortedByKey(tasks, newestFirst: !reversed) { task in
        task.updated.flatMap(DateFormatting.parseRFC3339)
    }
}

/// Shared date-keyed sort: tasks with a key first, ordered by it (descending
/// when `newestFirst`), then tasks without one. Equal keys and the keyless
/// tail keep Google position order. The key is computed once per task so the
/// comparator never re-parses a date string.
private func tasksSortedByKey(
    _ tasks: [TaskItem],
    newestFirst: Bool,
    key: (TaskItem) -> Date?
) -> [TaskItem] {
    // Position order first so the date sort only has to decide ties.
    let positioned = tasksSortedByGooglePosition(tasks)
    let keyed = positioned.enumerated().map { offset, task in
        (offset: offset, task: task, date: key(task))
    }
    return keyed
        .sorted { left, right in
            switch (left.date, right.date) {
            case let (leftDate?, rightDate?) where leftDate != rightDate:
                return newestFirst ? leftDate > rightDate : leftDate < rightDate
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                return left.offset < right.offset
            }
        }
        .map(\.task)
}

/// Dispatches to the sorter for `order`. `reversed` flips the order: My order
/// runs bottom to top; the date sorts flip their direction but keep tasks
/// without a date at the end.
func tasksSorted(
    _ tasks: [TaskItem],
    by order: TaskSortOrder,
    reversed: Bool = false,
    calendar: Calendar = .current
) -> [TaskItem] {
    switch order {
    case .myOrder:
        let positioned = tasksSortedByGooglePosition(tasks)
        return reversed ? Array(positioned.reversed()) : positioned
    case .dueDate:
        return tasksSortedByDueDate(tasks, reversed: reversed, calendar: calendar)
    case .lastModified:
        return tasksSortedByLastModified(tasks, reversed: reversed)
    }
}
