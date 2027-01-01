import Foundation

/// Rows under one heading: the days of Today and Scheduled, the lists of All.
/// A list is one section without a heading.
struct TaskSection: Identifiable {
    var heading: FixedViewHeading?
    var rows: [TaskListRow]
    /// The place of its first task among all of them.
    var start: Int

    var id: FixedViewHeading? { heading }

    /// Where the row of a new task goes.
    struct NewRow {
        var listID: String
        var parentID: String?
    }

    /// `rowID` is the ID a task's row keeps when Google gives the task its
    /// real one.
    static func make(
        _ entries: [TaskListTaskEntry],
        in view: FixedView?,
        now: Date = Date(),
        listID: (String) -> String?,
        rowID: (String) -> String = { $0 },
        newRow: NewRow? = nil
    ) -> [TaskSection] {
        var start = 0
        var sections = FixedViewHeading.sections(entries) { entry in
            view.flatMap { FixedViewHeading.of(entry.task, listID: listID(entry.task.id), in: $0, now: now) }
        }.map { section in
            defer { start += section.items.count }
            return TaskSection(
                heading: section.heading,
                rows: section.items.map { .task($0, id: rowID($0.task.id)) },
                start: start
            )
        }
        guard let newRow else { return sections }

        if let parentID = newRow.parentID {
            for index in sections.indices {
                // Under the parent and its open subtasks.
                let last = sections[index].rows.lastIndex { row in
                    guard case .task(let entry, _) = row else { return false }
                    return entry.task.id == parentID || (entry.task.parent == parentID && !entry.task.isCompleted)
                }
                guard let last else { continue }
                sections[index].rows.insert(.newTask, at: last + 1)
                return sections
            }
        }
        let heading: FixedViewHeading? = view == .all ? .list(newRow.listID) : sections.last?.heading
        if let index = sections.lastIndex(where: { $0.heading == heading }) {
            sections[index].rows.append(.newTask)
        } else {
            sections.append(TaskSection(heading: heading, rows: [.newTask], start: start))
        }
        return sections
    }
}
