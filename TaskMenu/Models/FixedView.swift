import Foundation

/// The four views every account's tasks are in, with nothing to set up:
/// Today, Scheduled, All and Completed. They are ordinary `SavedView`s that
/// the app fills in: never saved, never synced, and not to be edited.
enum FixedView: CaseIterable, Sendable {
    case today, scheduled, all, completed

    /// The same on every device, so a widget or a link finds the view.
    var id: UUID {
        let last: UInt8 = switch self {
        case .today: 1
        case .scheduled: 2
        case .all: 3
        case .completed: 4
        }
        return UUID(uuid: (0xF1, 0x8E, 0xD0, 0x00, 0, 0, 0x40, 0, 0x80, 0, 0, 0, 0, 0, 0, last))
    }

    init?(id: UUID) {
        guard let match = Self.allCases.first(where: { $0.id == id }) else { return nil }
        self = match
    }

    var name: String {
        switch self {
        case .today: "Today"
        case .scheduled: "Scheduled"
        case .all: "All"
        case .completed: "Completed"
        }
    }

    /// Its icon, an SF Symbol.
    var symbolName: String {
        switch self {
        case .today: "calendar"
        case .scheduled: "calendar.badge.clock"
        case .all: "tray.fill"
        case .completed: "checkmark"
        }
    }

    var view: SavedView {
        SavedView(
            id: id,
            name: name,
            members: [],
            searchText: "",
            showsCompleted: self == .completed,
            sort: sort,
            defaultListID: nil,
            show: show,
            includesEveryAccount: true
        )
    }

    private var show: SavedViewFilter {
        switch self {
        case .today: .dueToday
        case .scheduled: .scheduled
        case .all: .open
        case .completed: .completed
        }
    }

    private var sort: SavedViewSort {
        switch self {
        case .today, .scheduled: .dueDate
        case .all: .byList
        // Google says when a task was completed only as its last change.
        case .completed: .lastModified
        }
    }

    /// The date a task added here gets, or it would not show up.
    func newTaskDueDate(now: Date = Date(), calendar: Calendar = .current) -> Date? {
        switch self {
        case .today, .scheduled: calendar.startOfDay(for: now)
        case .all, .completed: nil
        }
    }
}

/// Which tasks of its lists a view shows. Dates are the scheduled ones, not
/// the deadlines.
enum SavedViewFilter: String, Codable, Sendable, CaseIterable {
    /// Every task, completed ones as the view's "Show completed" says.
    case all
    /// Open and scheduled for today or earlier, as the menu bar count.
    case dueToday
    /// Open, with a date.
    case scheduled
    case open
    case completed

    func includes(
        isCompleted: Bool, dueDate: @autoclosure () -> Date?, now: Date = Date(), calendar: Calendar = .current
    ) -> Bool {
        switch self {
        case .all: true
        case .dueToday:
            !isCompleted && dueDate().map { calendar.compare($0, to: now, toGranularity: .day) != .orderedDescending } ?? false
        case .scheduled: !isCompleted && dueDate() != nil
        case .open: !isCompleted
        case .completed: isCompleted
        }
    }

    func includes(_ task: TaskItem, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        includes(isCompleted: task.isCompleted, dueDate: task.dueDate(in: calendar), now: now, calendar: calendar)
    }

    /// Whether a subtask is a row like any other: these go by the task's own
    /// date, which its parent may not have.
    var isFlat: Bool {
        switch self {
        case .all, .open: false
        case .dueToday, .scheduled, .completed: true
        }
    }

    /// The tasks that are not under another one of `tasks`. An open subtask
    /// of a completed task has no parent in the view, and is a row itself.
    func roots(of tasks: [TaskItem]) -> [TaskItem] {
        switch self {
        case .all: return tasks.filter { $0.parent == nil }
        case .dueToday, .scheduled, .completed: return tasks
        case .open:
            let ids = Set(tasks.map(\.id))
            return tasks.filter { !($0.parent.map(ids.contains) ?? false) }
        }
    }
}

/// The headings of a fixed view: days, or lists.
enum FixedViewHeading: Hashable {
    case overdue
    case today
    case tomorrow
    case day(Date)
    case list(String)

    /// The heading of a task; nil in Completed, which has none.
    static func of(
        _ task: TaskItem, listID: String?, in view: FixedView, now: Date = Date(), calendar: Calendar = .current
    ) -> FixedViewHeading? {
        switch view {
        case .completed: return nil
        case .all: return listID.map(FixedViewHeading.list)
        case .today, .scheduled:
            guard let due = task.dueDate(in: calendar) else { return nil }
            let day = calendar.startOfDay(for: due)
            let today = calendar.startOfDay(for: now)
            if day < today { return .overdue }
            if day == today { return .today }
            return calendar.date(byAdding: .day, value: 1, to: today) == day ? .tomorrow : .day(day)
        }
    }

    /// Nil for a list, which is named after its title and account.
    func title(now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String? {
        switch self {
        case .overdue: return "Overdue"
        case .today: return "Today"
        case .tomorrow: return "Tomorrow"
        case .day(let date):
            let isThisYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
            let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                .weekday(.wide).month(.abbreviated).day()
            return date.formatted(isThisYear ? style : style.year())
        case .list: return nil
        }
    }

    /// `items` cut where the heading changes, in the order they come.
    static func sections<Item>(
        _ items: [Item], heading: (Item) -> FixedViewHeading?
    ) -> [(heading: FixedViewHeading?, items: [Item])] {
        var sections: [(heading: FixedViewHeading?, items: [Item])] = []
        for item in items {
            let heading = heading(item)
            if let last = sections.last, last.heading == heading {
                sections[sections.count - 1].items.append(item)
            } else {
                sections.append((heading, [item]))
            }
        }
        return sections
    }
}
