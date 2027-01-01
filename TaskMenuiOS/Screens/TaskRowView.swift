import SwiftUI

enum TaskRowMetrics {
    /// Between the circle and the title.
    static let spacing: CGFloat = 10
    /// Puts a subtask's circle under the start of its parent's title.
    static let indent: CGFloat = 38
    static let insets = EdgeInsets(top: 9, leading: 16, bottom: 9, trailing: 16)
}

/// Ticks a task without opening it.
struct TaskCheckbox: View {
    let task: TaskItem
    var isSubtask = false
    let toggle: () -> Void
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 23
    @ScaledMetric(relativeTo: .body) private var subtaskSize: CGFloat = 20
    @ScaledMetric(relativeTo: .body) private var width: CGFloat = 28

    // Not a button: after one, the list takes a quick second tap for a tap on
    // the row, and the system styles fade the new circle in.
    var body: some View {
        Image(systemName: task.isCompleted ? "checkmark.circle.fill" : "circle")
            .font(.system(size: isSubtask ? subtaskSize : size))
            .foregroundStyle(task.isCompleted ? Color.accentColor : .secondary)
            .frame(width: width, alignment: .leading)
            // The row is lower than a finger: the space around counts too.
            .padding(.vertical, 8)
            .contentShape(.rect)
            .onTapGesture(perform: toggle)
            .padding(.vertical, -8)
            // On the middle of the title's first line, as on the Mac.
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 6 }
            .accessibilityElement()
            .accessibilityLabel(task.isCompleted ? "Mark \(task.title) not done" : "Mark \(task.title) done")
            .accessibilityAddTraits(.isButton)
            // VoiceOver takes the filled checkmark for a selection.
            .accessibilityRemoveTraits([.isSelected, .isImage])
            .accessibilityAction(.default, toggle)
    }
}

/// The arrow at the end of a row that folds the subtasks of its task.
struct FoldButton: View {
    let isFolded: Bool
    let title: String
    let toggle: () -> Void

    var body: some View {
        Image(systemName: "chevron.down")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tint)
            .rotationEffect(.degrees(isFolded ? -90 : 0))
            .frame(width: 28)
            .padding(.vertical, 12)
            .contentShape(.rect)
            .onTapGesture(perform: toggle)
            .padding(.vertical, -12)
            .accessibilityElement()
            .accessibilityLabel(isFolded ? "Expand subtasks of \(title)" : "Collapse subtasks of \(title)")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, toggle)
    }
}

/// In place of the circle while several tasks are selected, and in the row of
/// a new task.
struct SelectionMark: View {
    let isSelected: Bool
    var isSubtask = false
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 23
    @ScaledMetric(relativeTo: .body) private var subtaskSize: CGFloat = 20
    @ScaledMetric(relativeTo: .body) private var width: CGFloat = 28

    var body: some View {
        // Filled in blue only when selected, also for a completed task.
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle.dotted")
            .font(.system(size: isSubtask ? subtaskSize : size))
            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
            .frame(width: width, alignment: .leading)
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 6 }
            .accessibilityHidden(true)
    }
}

/// The title over the whole width, the notes preview, then a line with the
/// date and, in a view, the list.
struct TaskRowText: View {
    let task: TaskItem
    let showsNotes: Bool
    var formatsNotes = false
    /// Whether a tap on an address in the title opens it. Not inside a button,
    /// which takes every tap.
    var linksTitle = false
    /// Off under the heading of its day.
    var showsDate = true
    let isPending: Bool
    /// In a view: the task's list.
    var listTag: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            (linksTitle ? Text(TaskLinks.linked(task.title)) : Text(task.title))
                .strikethrough(task.isCompleted)
                .foregroundStyle(task.isCompleted ? .secondary : .primary)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 4)
            TaskRowDetails(
                task: task, showsNotes: showsNotes, formatsNotes: formatsNotes, showsDate: showsDate,
                isPending: isPending, listTag: listTag
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityValue(task.isCompleted ? "Completed" : "")
    }
}

/// The lines under the title.
struct TaskRowDetails: View {
    let task: TaskItem
    let showsNotes: Bool
    var formatsNotes = false
    var showsDate = true
    let isPending: Bool
    var listTag: String?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.today) private var today

    private var notesPreview: AttributedString? {
        formatsNotes
            ? task.notes.flatMap(MarkdownText.preview)
            : taskNotesPreview(for: task).map { AttributedString($0) }
    }

    var body: some View {
        if showsNotes, let notes = notesPreview {
            Text(notes)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        if listTag != nil || dates != nil || isPending {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 10))
            layout { details }.font(.footnote)
        }
    }

    private var dates: TaskRowDateLabel? {
        guard let label = TaskRowDateLabel(row: task, now: today) else { return nil }
        // A deadline is news also under the heading of the day.
        return showsDate || label.flagTone != nil ? label : nil
    }

    @ViewBuilder
    private var details: some View {
        if let dates {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let flagTone = dates.flagTone {
                    Image(systemName: "flag.fill").imageScale(.small).foregroundStyle(flagTone.color)
                }
                if !dates.showsDeadline {
                    Image(systemName: "calendar").imageScale(.small).foregroundStyle(dates.tone.color)
                }
                Text(dates.text).foregroundStyle(dates.tone.color)
            }
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(dates.spoken)
        }
        if let listTag {
            Text(listTag).foregroundStyle(.secondary).lineLimit(1)
                .accessibilityLabel("List: \(listTag)")
        }
        if isPending {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: "clock.arrow.circlepath").imageScale(.small)
                Text("Not sent yet")
            }
            .foregroundStyle(Color.readableOrange)
            .fixedSize()
            .accessibilityElement(children: .combine)
        }
    }
}

extension TaskRowDateLabel {
    /// As on the Mac, but a completed task is not overdue.
    init?(row task: TaskItem, now: Date = Date()) {
        self.init(task: task, now: now)
        if task.isCompleted { tone = .normal }
    }

    /// For VoiceOver: both dates in full when there is a deadline.
    var spoken: String {
        if let fullDescription { return fullDescription.replacingOccurrences(of: "\n", with: ", ") }
        return tone == .overdue ? "Overdue, \(text)" : "Scheduled \(text)"
    }
}

private extension TaskRowDateLabel.Tone {
    var color: Color {
        switch self {
        case .normal: .secondary
        case .dueToday: .accentColor
        case .deadlineSoon: .readableOrange
        case .overdue: .red
        }
    }
}
