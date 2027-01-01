import Foundation

// The due date and deadline of a task, as the Mac and the iOS app show them.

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
    /// Whether `text` is the deadline rather than the due date.
    var showsDeadline = false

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
            showsDeadline = true
        }
        fullDescription = [
            due.map { "Scheduled: \(DateFormatting.displayString($0))" },
            "Deadline: \(DateFormatting.displayString(deadline))"
        ].compactMap { $0 }.joined(separator: "\n")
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

/// The quick choices of the due date menu.
enum TaskQuickAddDateChoice: CaseIterable {
    case today, tomorrow, nextWeek

    var title: String {
        switch self {
        case .today: "Today"
        case .tomorrow: "Tomorrow"
        case .nextWeek: "Next Week"
        }
    }

    func date(from now: Date = Date(), calendar: Calendar = .current) -> Date {
        let days = switch self {
        case .today: 0
        case .tomorrow: 1
        case .nextWeek: 7
        }
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: days, to: today) ?? today
    }
}
