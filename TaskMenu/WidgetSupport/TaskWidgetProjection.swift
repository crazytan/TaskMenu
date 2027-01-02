import Foundation

/// Presentation-facing row budgets. Kept as plain tunable constants (rather
/// than folded into a WidgetKit-only type) so both the widget provider and
/// tests can reference them without this file importing WidgetKit.
enum TaskWidgetProjectionConstants {
    /// The Lock Screen's rectangle, on iOS.
    static let lockScreenRowBudget = 2
    static let smallRowBudget = 3
    static let mediumRowBudget = 6
    static let largeRowBudget = 10
    /// In two columns.
    static let extraLargeRowBudget = 24
    /// Each of two lists side by side in the Extra Large size.
    static let extraLargePairedRowBudget = 12

    /// Room for the tasks that only fit with Text Size on Small.
    static func smallTextRowBudget(_ budget: Int) -> Int {
        Int((Double(budget) * 17 / 15).rounded(.up))
    }
}

/// Compact due-date presentation bucket for one row. Computed with the
/// repository's date-only Google due-date semantics
/// (`TaskItem.dueDate(in:)` / `DateFormatting`), never by comparing raw wire
/// strings.
enum TaskWidgetDueTreatment: Sendable, Equatable {
    /// No due date set.
    case undated
    /// Due date's local calendar day is strictly before `now`'s.
    case overdue
    /// Due date's local calendar day matches `now`'s.
    case dueToday
    /// Due date's local calendar day is `now`'s plus one day.
    case dueTomorrow
    /// Any other dated due date (future beyond tomorrow, or malformed-but-present).
    case dated(Date)
}

/// One row the widget can render: either a visible root task or one of its
/// open direct subtasks, immediately following that root.
struct TaskWidgetProjectedRow: Sendable, Equatable, Identifiable {
    var id: String { task.id }
    let task: TaskWidgetTaskSnapshot
    /// `true` for an open direct subtask row, rendered indented under its
    /// parent. `false` for a root row (including an orphaned subtask — see
    /// `TaskWidgetProjection`'s orphan policy).
    let isSubtask: Bool
    let dueTreatment: TaskWidgetDueTreatment
    /// In a view: the task's own list, and its name, with the account when
    /// two accounts have a list of that name.
    var listID: String? = nil
    var listName: String? = nil

    /// Its day in as few letters as say it: "Yesterday", "Dec 19", and the
    /// year only when it is another one.
    func shortDateText(now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String? {
        task.due.flatMap { DateFormatting.parseGoogleTaskDueDate($0, calendar: calendar) }
            .map { DateFormatting.shortString(from: $0, relativeTo: now, calendar: calendar, locale: locale) }
    }
}

/// The rows selected for one widget rendering, plus how many additional
/// open rows did not fit inside the family's row budget.
struct TaskWidgetProjectedList: Sendable, Equatable {
    let rows: [TaskWidgetProjectedRow]
    /// Count backing the "+N more" affordance. Zero when everything fit.
    let remainderCount: Int
}

/// Where a list breaks between the two columns of the Extra Large widget.
/// Works from estimated row heights; the view still measures the real columns.
enum TaskWidgetColumns {
    // Measured with `TaskListWidgetView`'s fonts, where a row with a due date
    // has a second line. They vary by half a point with the version of macOS.
    // Update them with the fonts. They are for a `textScale` of 1 and grow with
    // it; the spacing does not.
    static let datedRowHeight: Double = 32.75
    static let undatedRowHeight: Double = 21.5
    static let rowSpacing: Double = 4
    /// What parting a task from its subtasks costs, so it happens only when
    /// a group is too tall to stay in one column.
    private static let splitGroupPenalty: Double = 60

    static func height(of rows: some Collection<TaskWidgetProjectedRow>, textScale: Double = 1) -> Double {
        rows.reduce(0) { $0 + ($1.dueTreatment == .undated ? undatedRowHeight : datedRowHeight) * textScale }
            + rowSpacing * Double(max(rows.count - 1, 0))
    }

    /// How many of `rows` go in the first column: the break that keeps the
    /// taller column shortest, the first column being the longer one when it
    /// can. `footerHeight` is what follows the rows in the second column.
    static func firstColumnCount(of rows: [TaskWidgetProjectedRow], footerHeight: Double, textScale: Double = 1) -> Int {
        guard rows.count > 1 else { return rows.count }
        var best = (count: rows.count, cost: Double.infinity)
        for count in 1..<rows.count {
            let cost = max(
                height(of: rows.prefix(count), textScale: textScale),
                height(of: rows.dropFirst(count), textScale: textScale) + footerHeight
            ) + (rows[count].isSubtask ? splitGroupPenalty * textScale : 0)
            if cost <= best.cost { best = (count, cost) }
        }
        return best.count
    }
}

/// One way to lay out the first `visibleCount` rows of the Extra Large
/// widget: in one column, or with the first `firstColumnCount` of them in the
/// first of two.
struct TaskWidgetArrangement: Hashable, Sendable {
    let visibleCount: Int
    var firstColumnCount: Int? = nil

    /// How far the estimated height of a layout may be from the real one.
    static let tolerance: Double = 10
    /// It is 19 to 23.
    private static let headerHeight: Double = 20
    private static let headerSpacing: Double = 6
    private static let footerSpacing: Double = 6
    private static let footerLineHeight: Double = 15

    /// The few layouts to measure in `height`, from the most rows to none;
    /// the last one, without rows, always fits. Two columns only once the
    /// rows do not fit in one. `ViewThatFits` builds every layout it is
    /// given, so one per possible row count would mean some 300 rows here.
    /// Instead, the heights are estimated first, and only the layouts that
    /// may fit are measured, down to the first that fits even if the estimate
    /// is off by `tolerance`. `remainderCount` is what the row budget left out.
    /// A list beside another one has no room for two columns. `textScale` is the
    /// text's size, 1 being Medium; bigger text makes the estimates miss by more.
    static func candidates(
        rows: [TaskWidgetProjectedRow], remainderCount: Int, showsLastUpdated: Bool, height: Double,
        allowsTwoColumns: Bool = true, textScale: Double = 1
    ) -> [TaskWidgetArrangement] {
        let tolerance = Self.tolerance * max(textScale, 1)
        func footerHeight(visibleCount: Int) -> Double {
            let lines = (showsLastUpdated ? 1 : 0) + (remainderCount + rows.count - visibleCount > 0 ? 1 : 0)
            return lines == 0 ? 0 : footerSpacing + footerLineHeight * textScale * Double(lines)
        }
        func estimatedHeight(_ arrangement: TaskWidgetArrangement) -> Double {
            let visible = rows.prefix(arrangement.visibleCount)
            let first = arrangement.firstColumnCount ?? 0
            let content = max(
                TaskWidgetColumns.height(of: visible.prefix(first), textScale: textScale),
                TaskWidgetColumns.height(of: visible.dropFirst(first), textScale: textScale)
                    + footerHeight(visibleCount: arrangement.visibleCount)
            )
            return headerHeight * textScale + headerSpacing + content
        }

        var all = [TaskWidgetArrangement(visibleCount: rows.count)]
        for count in stride(from: rows.count, to: 1, by: -1) {
            guard allowsTwoColumns else {
                all.append(TaskWidgetArrangement(visibleCount: count - 1))
                continue
            }
            all.append(TaskWidgetArrangement(visibleCount: count, firstColumnCount: TaskWidgetColumns.firstColumnCount(
                of: Array(rows.prefix(count)), footerHeight: footerHeight(visibleCount: count), textScale: textScale
            )))
        }
        if allowsTwoColumns, rows.count > 1 { all.append(TaskWidgetArrangement(visibleCount: 1)) }
        var measured: [TaskWidgetArrangement] = []
        for arrangement in all where arrangement.visibleCount > 0 {
            let estimate = estimatedHeight(arrangement)
            guard estimate <= height + tolerance else { continue }
            measured.append(arrangement)
            if estimate <= height - tolerance { break }
        }
        return measured + [TaskWidgetArrangement(visibleCount: 0)]
    }
}

/// Turns a list's minimized, unordered task cache into the rows one widget
/// family should render: open-only filtering, root ordering, subtask
/// flattening, and row-budget truncation.
enum TaskWidgetProjection {
    /// Projects `tasks` (one list's full minimized cache, any status/order)
    /// into a widget-ready row list.
    ///
    /// Rules:
    /// - Only `needsAction` tasks are ever shown; a completed task (parent
    ///   or child) disappears from the projection entirely.
    /// - A task is a **root** when it has no `parent`, or when its `parent`
    ///   is not present among the open tasks. The latter is the orphan
    ///   policy: a subtask whose parent is completed, deleted, or otherwise
    ///   missing from this snapshot is promoted to a root rather than
    ///   silently dropped, since Google Tasks is only one parent level deep
    ///   and there is no ancestor to reattach it to.
    /// - Roots are ordered by `sortOrder` (backwards when `sortReversed`),
    ///   reusing `tasksSorted(_:by:reversed:calendar:)` (the same function
    ///   `AppState`/`TaskSortOrder` use) so every sort matches the app
    ///   exactly, including the Google-position tie-break.
    /// - Each visible root is immediately followed by its open direct
    ///   subtasks in Google sibling order (`tasksSortedByGooglePosition`),
    ///   each consuming its own row slot.
    /// - Rows are truncated to `rowBudget` (see `TaskWidgetProjectionConstants`);
    ///   `remainderCount` is however many rows were cut, even if the cut
    ///   lands in the middle of one root's subtask group.
    static func project(
        tasks: [TaskWidgetTaskSnapshot],
        sortOrder: TaskSortOrder,
        sortReversed: Bool = false,
        rowBudget: Int,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> TaskWidgetProjectedList {
        let openTasks = tasks.filter { $0.status == .needsAction }
        let openIDs = Set(openTasks.map(\.id))

        func isRoot(_ task: TaskWidgetTaskSnapshot) -> Bool {
            guard let parent = task.parent else { return true }
            return !openIDs.contains(parent)
        }

        let roots = openTasks.filter(isRoot)
        let sortedRoots = orderPreservingTaskItemSort(roots) { tasksSorted($0, by: sortOrder, reversed: sortReversed, calendar: calendar) }

        var subtasksByParent: [String: [TaskWidgetTaskSnapshot]] = [:]
        for task in openTasks where !isRoot(task) {
            subtasksByParent[task.parent!, default: []].append(task)
        }
        for (parentID, children) in subtasksByParent {
            subtasksByParent[parentID] = orderPreservingTaskItemSort(children, tasksSortedByGooglePosition)
        }

        var rows: [TaskWidgetProjectedRow] = []
        rows.reserveCapacity(openTasks.count)
        for root in sortedRoots {
            rows.append(
                TaskWidgetProjectedRow(
                    task: root,
                    isSubtask: false,
                    dueTreatment: dueTreatment(for: root.due, now: now, calendar: calendar)
                )
            )
            for subtask in subtasksByParent[root.id] ?? [] {
                rows.append(
                    TaskWidgetProjectedRow(
                        task: subtask,
                        isSubtask: true,
                        dueTreatment: dueTreatment(for: subtask.due, now: now, calendar: calendar)
                    )
                )
            }
        }

        let visibleRows = Array(rows.prefix(max(0, rowBudget)))
        return TaskWidgetProjectedList(rows: visibleRows, remainderCount: rows.count - visibleRows.count)
    }

    /// A view's rows, by the app's own rules (`FixedView`): the tasks it
    /// includes from every list, ordered by `SavedViewSorting`. In All each
    /// task is followed by its subtasks; in Today and Scheduled a subtask is a
    /// row like any other.
    static func project(
        _ view: FixedView,
        tasksByListID: [String: [TaskWidgetTaskSnapshot]],
        lists: [TaskList],
        accounts: TaskWidgetAccounts,
        rowBudget: Int,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> TaskWidgetProjectedList {
        let rules = view.view
        var tasks: [TaskWidgetTaskSnapshot] = []
        var listByTaskID: [String: TaskList] = [:]
        for list in lists {
            for task in tasksByListID[list.id] ?? [] where task.status == .needsAction && rules.show.includes(
                isCompleted: false,
                dueDate: task.due.flatMap { DateFormatting.parseGoogleTaskDueDate($0, calendar: calendar) },
                now: now, calendar: calendar
            ) {
                // On two lists for a moment while a move is on its way.
                guard listByTaskID.updateValue(list, forKey: task.id) == nil else { continue }
                tasks.append(task)
            }
        }
        let listIDByTaskID = listByTaskID.mapValues(\.id)

        func isRoot(_ task: TaskWidgetTaskSnapshot) -> Bool {
            guard !rules.show.isFlat, let parent = task.parent else { return true }
            return listByTaskID[parent] == nil
        }
        func row(_ task: TaskWidgetTaskSnapshot, isSubtask: Bool) -> TaskWidgetProjectedRow {
            TaskWidgetProjectedRow(
                task: task,
                isSubtask: isSubtask,
                dueTreatment: dueTreatment(for: task.due, now: now, calendar: calendar),
                listID: listIDByTaskID[task.id],
                listName: listByTaskID[task.id].map { list in
                    SavedViewPresentation.rowTag(for: list, among: lists, accountName: accounts.email(of: list.accountID))
                }
            )
        }
        let roots = orderPreservingTaskItemSort(tasks.filter(isRoot)) {
            SavedViewSorting.sorted(
                $0, by: rules.sort, reversed: rules.isSortReversed,
                listIDByTaskID: listIDByTaskID, lists: lists, calendar: calendar
            )
        }
        let subtasksByParent = Dictionary(grouping: tasks.filter { !isRoot($0) }) { $0.parent ?? "" }
        let rows = roots.flatMap { root in
            [row(root, isSubtask: false)]
                + orderPreservingTaskItemSort(subtasksByParent[root.id] ?? [], tasksSortedByGooglePosition)
                    .map { row($0, isSubtask: true) }
        }
        let visibleRows = Array(rows.prefix(max(0, rowBudget)))
        return TaskWidgetProjectedList(rows: visibleRows, remainderCount: rows.count - visibleRows.count)
    }

    /// Computes the due treatment for a raw Google due-date wire string
    /// (`yyyy-MM-ddT00:00:00.000Z`, or `nil` for undated), using
    /// `TaskItem.dueDate(in:)`'s date-only parsing so a task at midnight UTC
    /// lands on the correct local calendar day across time zones and DST
    /// boundaries.
    static func dueTreatment(for due: String?, now: Date = Date(), calendar: Calendar = .current) -> TaskWidgetDueTreatment {
        // Mirrors `TaskItem.dueDate(in:)` exactly (it forwards to the same
        // `DateFormatting` call); calling `DateFormatting` directly avoids
        // constructing a throwaway `TaskItem` just to parse a due string.
        guard let due, let dueDate = DateFormatting.parseGoogleTaskDueDate(due, calendar: calendar) else {
            return .undated
        }

        let today = calendar.startOfDay(for: now)
        if calendar.isDate(dueDate, inSameDayAs: today) {
            return .dueToday
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: today), calendar.isDate(dueDate, inSameDayAs: tomorrow) {
            return .dueTomorrow
        }
        if dueDate < today {
            return .overdue
        }
        return .dated(dueDate)
    }

    /// Adapts the widget's minimized task snapshots into `TaskItem`
    /// instances (using only the fields the sorters read: `position`/`due`/`updated`)
    /// so root ordering can call the exact same sorters `AppState` uses,
    /// then maps the sorted order back onto the original snapshots by id.
    /// This keeps ordering semantics as a single source of truth instead of
    /// re-implementing position/due-date comparison here.
    private static func orderPreservingTaskItemSort(
        _ tasks: [TaskWidgetTaskSnapshot],
        _ sort: ([TaskItem]) -> [TaskItem]
    ) -> [TaskWidgetTaskSnapshot] {
        guard !tasks.isEmpty else { return [] }
        let byID = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
        let items = tasks.map { snapshot in
            TaskItem(
                id: snapshot.id,
                title: snapshot.title,
                notes: nil,
                status: snapshot.status,
                due: snapshot.due,
                selfLink: nil,
                parent: snapshot.parent,
                position: snapshot.position,
                updated: snapshot.updated
            )
        }
        return sort(items).compactMap { byID[$0.id] }
    }
}
