import SwiftUI

/// Keeps the rows of the task list where they are for a moment after a tap
/// on a circle, showing the new circles; the change itself is sent at once.
/// A second tap in that time undoes the first, with the subtasks it ticked.
@MainActor @Observable
final class TickPause {
    /// What the list shows. Only the same list, search and sort is held still.
    struct Shown: Equatable {
        var selection: Selection?
        var search: String
        var sort: TaskSortOrder
        var isSortReversed: Bool
        var showsCompleted: Bool

        @MainActor
        init(state: AppState, pane: TaskListPane, showsCompleted: Bool = true) {
            selection = state.selection(in: pane)
            search = pane.searchText
            sort = pane.sortOrder
            isSortReversed = pane.isSortReversed
            self.showsCompleted = showsCompleted
        }
    }

    private struct Hold {
        var shown: Shown
        /// The rows as they were at the first tap.
        var rows: TaskRows
        /// Circles shown ahead of the rows, by task ID.
        var completion: [String: Bool] = [:]
        /// The open subtasks a tap on their parent ticked with it.
        var tickedWithParent: [String: [TaskItem]] = [:]
    }

    @ObservationIgnored var duration: Duration
    private var hold: Hold?
    @ObservationIgnored private var end: Task<Void, Never>?

    init(duration: Duration = .milliseconds(500)) {
        self.duration = duration
    }

    /// The rows to show instead of the current ones, while they are held.
    func rows(for shown: Shown) -> TaskRows? {
        guard let hold, hold.shown == shown else { return nil }
        var rows = hold.rows
        rows.setCompletion(hold.completion)
        return rows
    }

    /// A tap on the circle of `task`, a row of what the list shows now.
    /// `saved` is the task as it was just typed in that row.
    func toggle(
        _ task: TaskItem, in state: AppState, pane: TaskListPane, showsCompleted: Bool = true, saved: TaskItem? = nil
    ) {
        let shown = Shown(state: state, pane: pane, showsCompleted: showsCompleted)
        var hold = hold.flatMap { $0.shown == shown ? $0 : nil }
            ?? Hold(shown: shown, rows: TaskRows(state: state, pane: pane, showsCompleted: showsCompleted))
        let completes = !(hold.completion[task.id] ?? task.isCompleted)
        var changed = [task]
        hold.completion[task.id] = completes
        if completes {
            // As `AppState.toggleTask` does, also those a search or a view hides.
            let subtasks = state.siblingTasks(ofTaskID: task.id, in: pane).filter {
                $0.parent == task.id && !(hold.completion[$0.id] ?? $0.isCompleted)
            }
            hold.tickedWithParent[task.id] = subtasks
            subtasks.forEach { hold.completion[$0.id] = true }
        } else {
            // Those tapped open again meanwhile are open already.
            let ticked = (hold.tickedWithParent.removeValue(forKey: task.id) ?? [])
                .filter { hold.completion[$0.id] == true }
            ticked.forEach { hold.completion[$0.id] = false }
            changed += ticked
        }
        self.hold = hold
        for task in changed {
            Task {
                await state.finishSaving(saved)
                await state.toggleTask(task, in: pane)
            }
        }

        end?.cancel()
        end = Task { [weak self, duration] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            withAnimation { self?.hold = nil }
        }
    }
}

private extension TaskRows {
    mutating func setCompletion(_ completion: [String: Bool]) {
        for index in active.indices {
            if let completed = completion[active[index].task.id] { active[index].task.isCompleted = completed }
        }
        for index in completed.indices {
            if let isCompleted = completion[completed[index].task.id] { completed[index].task.isCompleted = isCompleted }
        }
    }
}
