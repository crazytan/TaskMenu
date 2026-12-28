import Foundation

struct TaskItem: Codable, Identifiable, Sendable, Equatable {
    let id: String
    var title: String
    var notes: String?
    var status: TaskStatus
    var due: String? // RFC 3339 date-time
    let selfLink: String?
    var parent: String?
    var position: String?
    let updated: String?
    /// The day the task has to be done by, set separately from `due` (the day
    /// it is planned for). Google refuses one on repeating tasks.
    var deadline: TaskDeadline?

    enum TaskStatus: String, Codable, Sendable {
        case needsAction
        case completed
    }

    var isCompleted: Bool {
        get { status == .completed }
        set { status = newValue ? .completed : .needsAction }
    }

    var dueDate: Date? {
        get {
            dueDate(in: .current)
        }
        set {
            due = newValue.map { DateFormatting.formatGoogleTaskDueDate($0) }
        }
    }

    func dueDate(in calendar: Calendar) -> Date? {
        guard let due else { return nil }
        return DateFormatting.parseGoogleTaskDueDate(due, calendar: calendar)
    }

    /// The deadline as the start of that day in the user's calendar.
    var deadlineDate: Date? {
        get {
            deadlineDate(in: .current)
        }
        set {
            deadline = newValue.map { TaskDeadline(date: $0) }
        }
    }

    func deadlineDate(in calendar: Calendar) -> Date? {
        deadline?.localDate(in: calendar)
    }

    mutating func enableDueDate(defaultDate: Date = Date()) {
        guard dueDate == nil else { return }
        dueDate = defaultDate
    }

    mutating func clearDueDate() {
        dueDate = nil
    }
}

extension TaskItem {
    /// A copy with `updated` replaced. `updated` stays a `let` because only
    /// Google (or a fake standing in for it) sets it; local optimistic edits
    /// stamp a copy so the Last modified sort moves the task right away.
    func withUpdated(_ updated: String?) -> TaskItem {
        TaskItem(
            id: id,
            title: title,
            notes: notes,
            status: status,
            due: due,
            selfLink: selfLink,
            parent: parent,
            position: position,
            updated: updated,
            deadline: deadline
        )
    }

    /// A copy stamped as modified at `date`, in the RFC 3339 shape Google uses.
    func stampedAsModified(at date: Date = Date()) -> TaskItem {
        withUpdated(DateFormatting.formatRFC3339Timestamp(date))
    }
}

/// Google's deadline object: a calendar day without a time zone. Every field
/// is optional so an incomplete one never makes the whole list fail to load.
struct TaskDeadline: Codable, Sendable, Equatable {
    struct Day: Codable, Sendable, Equatable {
        var year: Int?
        var month: Int?
        var day: Int?
    }

    var date: Day?

    init(year: Int, month: Int, day: Int) {
        date = Day(year: year, month: month, day: day)
    }

    /// The day `date` falls on in the user's time zone.
    init(date: Date, calendar: Calendar = .current) {
        let components = DateFormatting.gregorianDay(of: date, calendar: calendar)
        self.date = Day(year: components.year, month: components.month, day: components.day)
    }

    /// Nil for an incomplete day: Google sends 0, or leaves the field out.
    func localDate(in calendar: Calendar = .current) -> Date? {
        guard let year = date?.year, let month = date?.month, let day = date?.day,
              year > 0, month > 0, day > 0
        else { return nil }
        return DateFormatting.startOfGregorianDay(year: year, month: month, day: day, calendar: calendar)
    }
}

struct TaskItemList: Codable, Sendable {
    let kind: String?
    let etag: String?
    let items: [TaskItem]?
    let nextPageToken: String?
}
