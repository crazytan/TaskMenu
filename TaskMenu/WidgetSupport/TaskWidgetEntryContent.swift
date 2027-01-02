import Foundation

/// Coarse state the widget UI renders, decided by `TaskWidgetTimelineLoader`.
/// Foundation-only (no WidgetKit) so both the loader and its tests can
/// construct/compare it without importing WidgetKit; `TaskListWidgetEntry`
/// (extension-only, in `TaskMenuWidget`) wraps this together with a
/// `TimelineEntry` `date`.
enum TaskWidgetTimelineStatus: Sendable, Equatable {
    /// No shared Google credentials, or a definitive auth rejection just
    /// cleared them. No cached task titles should render alongside this.
    case signedOut
    /// The configured list no longer exists on Google (404 on the latest
    /// live fetch). Never silently substitute another list.
    case listUnavailable
    /// Signed in, but no cached tasks exist yet for this list (first run, or
    /// no live fetch has ever succeeded for it).
    case noCache
    /// A live Google fetch just succeeded; `projection` reflects fresh data.
    case live
    /// A live fetch was skipped or failed transiently (offline, timeout,
    /// cancellation, decode/server error); `projection` reflects the most
    /// recent cache. `lastUpdated` backs the "Last updated" treatment.
    case stale(lastUpdated: Date?)
}

/// Everything one widget rendering needs, independent of `WidgetFamily`
/// beyond the already-applied `rowBudget`. Pure data — no WidgetKit/SwiftUI
/// import here, so it stays constructible/comparable from plain unit tests.
struct TaskWidgetEntryContent: Sendable, Equatable {
    let status: TaskWidgetTimelineStatus
    /// The configured Google list id, when known. `nil` only for the
    /// fictional placeholder sample, which must never carry a real id.
    let listID: String?
    let listTitle: String?
    let sortOrder: TaskSortOrder
    /// `nil` for `.signedOut`, `.listUnavailable`, and `.noCache`; present
    /// for `.live`/`.stale` (including an empty list, which projects to zero
    /// rows and a zero remainder).
    let projection: TaskWidgetProjectedList?
    /// Set when the widget shows a view; `listID` is then nil, and `listTitle`
    /// the view's name.
    var view: FixedView? = nil

    /// What it says without tasks. Today can be empty while there are some.
    var emptyMessage: String {
        switch view {
        case .today: "Nothing due today"
        case .scheduled: "Nothing scheduled"
        case .all, .completed, nil: "No open tasks"
        }
    }

    /// The list `row` is completed in: in a view, the task's own.
    func listID(of row: TaskWidgetProjectedRow) -> String { row.listID ?? listID ?? "" }

    /// Every open task of the list or view, subtasks and the rows past the budget
    /// included; nil when there is nothing to count.
    var openTaskCount: Int? {
        projection.map { $0.rows.count + $0.remainderCount }
    }

    /// Fictional, clearly-sample content for the widget placeholder and the
    /// gallery/preview snapshot when `context.isPreview` is true. Never
    /// reads Keychain, the App Group container, or the network — every field
    /// here is constructed in memory from literals. `listID` is deliberately
    /// `nil` so a `Button`/`Link` built from this content can never address
    /// a real list or task, even outside the OS's redacted placeholder
    /// rendering.
    static func placeholderSample(rowBudget: Int, now: Date = Date(), calendar: Calendar = .current) -> TaskWidgetEntryContent {
        func due(_ dayOffset: Int) -> String? {
            guard let date = calendar.date(byAdding: .day, value: dayOffset, to: now) else { return nil }
            return DateFormatting.formatGoogleTaskDueDate(date, calendar: calendar)
        }

        var sampleTasks: [TaskWidgetTaskSnapshot] = [
            TaskWidgetTaskSnapshot(id: "sample-1", title: "Draft the quarterly outline", due: due(-1), position: "00001"),
            TaskWidgetTaskSnapshot(id: "sample-2", title: "Reply to Sam about the offsite", due: due(0), position: "00002"),
            TaskWidgetTaskSnapshot(id: "sample-3", title: "Book the dentist appointment", position: "00003"),
            TaskWidgetTaskSnapshot(id: "sample-3a", title: "Confirm insurance details", parent: "sample-3", position: "00001"),
            TaskWidgetTaskSnapshot(id: "sample-4", title: "Pack for the trip", due: due(1), position: "00004"),
            TaskWidgetTaskSnapshot(id: "sample-5", title: "Review the open pull request", position: "00005"),
        ]
        if rowBudget > TaskWidgetProjectionConstants.largeRowBudget {
            // Enough to show the Extra Large widget's two columns.
            sampleTasks += [
                TaskWidgetTaskSnapshot(id: "sample-6", title: "Plan the team dinner", due: due(3), position: "00006"),
                TaskWidgetTaskSnapshot(id: "sample-6a", title: "Ask about food allergies", parent: "sample-6", position: "00001"),
                TaskWidgetTaskSnapshot(id: "sample-6b", title: "Reserve a table", parent: "sample-6", position: "00002"),
                TaskWidgetTaskSnapshot(id: "sample-7", title: "Return the library books", due: due(5), position: "00007"),
                TaskWidgetTaskSnapshot(id: "sample-8", title: "Update the shared calendar", position: "00008"),
                TaskWidgetTaskSnapshot(id: "sample-9", title: "Renew the parking permit", due: due(9), position: "00009"),
            ]
        }
        let projection = TaskWidgetProjection.project(
            tasks: sampleTasks,
            sortOrder: .myOrder,
            rowBudget: rowBudget,
            now: now,
            calendar: calendar
        )
        return TaskWidgetEntryContent(status: .live, listID: nil, listTitle: "Sample List", sortOrder: .myOrder, projection: projection)
    }

    /// The same for a widget that starts on Today: made up, and no row has a
    /// real list or task to address.
    static func todaySample(rowBudget: Int, now: Date = Date(), calendar: Calendar = .current) -> TaskWidgetEntryContent {
        let samples = [
            ("Book a dentist appointment", "Personal", -3), ("Send the December invoice", "Work", -1),
            ("Pick up groceries", "Personal", 0), ("Write up standup notes", "Work", 0),
            ("Water the plants", "Personal", 0), ("Reply to Sam about the offsite", "Work", 0),
        ]
        let rows = samples.enumerated().map { index, sample in
            let due = calendar.date(byAdding: .day, value: sample.2, to: now)
                .map { DateFormatting.formatGoogleTaskDueDate($0, calendar: calendar) }
            return TaskWidgetProjectedRow(
                task: TaskWidgetTaskSnapshot(id: "sample-\(index + 1)", title: sample.0, due: due),
                isSubtask: false,
                dueTreatment: TaskWidgetProjection.dueTreatment(for: due, now: now, calendar: calendar),
                listID: "",
                listName: sample.1
            )
        }
        let visible = Array(rows.prefix(max(0, rowBudget)))
        return TaskWidgetEntryContent(
            status: .live, listID: nil, listTitle: FixedView.today.name, sortOrder: .myOrder,
            projection: TaskWidgetProjectedList(rows: visible, remainderCount: rows.count - visible.count),
            view: .today
        )
    }
}
