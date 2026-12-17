import Foundation

/// A keyboard or context-menu move of one open task, the non-drag way to
/// reorder. Directions are on screen: in a reversed My order, `.up` moves a
/// top-level task later in Google's order, so it still rises in the list.
enum TaskMoveCommand: String, CaseIterable, Sendable {
    case up
    case down
    case top
    case bottom
    /// Nest a top-level leaf task as the last subtask of the task above it.
    case makeSubtask
    /// Put a subtask at the top level, just below its parent on screen.
    case moveOutOfParent

    /// Context-menu title.
    var title: String {
        switch self {
        case .up: "Move Up"
        case .down: "Move Down"
        case .top: "Move to Top"
        case .bottom: "Move to Bottom"
        case .makeSubtask: "Make Subtask"
        case .moveOutOfParent: "Move Out of Parent"
        }
    }
}

/// Where a move lands, in the terms `tasks.move` and
/// `tasksReorderedAfterMove(_:movedTaskID:newParentID:previousTaskID:)` use:
/// under `parentID` (top level when nil), directly after sibling
/// `previousTaskID` in Google order (first when nil).
struct TaskMoveDestination: Equatable, Sendable {
    let parentID: String?
    let previousTaskID: String?
}

/// Resolves `command` for the open task `taskID` against `tasks` (one list,
/// in any array order), or nil when it cannot apply: the task is missing or
/// completed, it is already at that end, there is no task above to nest
/// under, it has subtasks of its own (Google Tasks allows one level), or it
/// is not a subtask. Only open tasks count as siblings, as for dragging.
/// `rootsReversed` is true while My order is shown bottom to top; subtasks
/// keep Google order under every sort, so it only affects top-level rows.
func taskMoveDestination(
    for command: TaskMoveCommand,
    taskID: String,
    in tasks: [TaskItem],
    rootsReversed: Bool
) -> TaskMoveDestination? {
    guard let task = tasks.first(where: { $0.id == taskID }), !task.isCompleted else { return nil }

    func openSiblings(under parentID: String?) -> [TaskItem] {
        tasksSortedByGooglePosition(tasks.filter { $0.parent == parentID && !$0.isCompleted })
    }

    let parentID = task.parent
    let reversed = rootsReversed && parentID == nil
    var visible = openSiblings(under: parentID)
    if reversed { visible.reverse() }
    guard let index = visible.firstIndex(where: { $0.id == taskID }) else { return nil }
    let others = visible.filter { $0.id != taskID }

    switch command {
    case .up, .down, .top, .bottom:
        let insertionIndex: Int
        switch command {
        case .up:
            guard index > 0 else { return nil }
            insertionIndex = index - 1
        case .down:
            guard index < visible.count - 1 else { return nil }
            insertionIndex = index + 1
        case .top:
            guard index > 0 else { return nil }
            insertionIndex = 0
        default:
            guard index < visible.count - 1 else { return nil }
            insertionIndex = others.count
        }
        return TaskMoveDestination(
            parentID: parentID,
            previousTaskID: taskMovePreviousTaskID(
                visibleSiblingIDs: others.map(\.id),
                insertionIndex: insertionIndex,
                reversed: reversed
            )
        )

    case .makeSubtask:
        guard parentID == nil,
              index > 0,
              !tasks.contains(where: { $0.parent == taskID })
        else {
            return nil
        }
        let newParent = visible[index - 1]
        return TaskMoveDestination(parentID: newParent.id, previousTaskID: openSiblings(under: newParent.id).last?.id)

    case .moveOutOfParent:
        guard let parentID,
              let parent = tasks.first(where: { $0.id == parentID }),
              parent.parent == nil,
              !parent.isCompleted
        else {
            return nil
        }
        var roots = openSiblings(under: nil)
        if rootsReversed { roots.reverse() }
        guard let parentIndex = roots.firstIndex(where: { $0.id == parentID }) else { return nil }
        return TaskMoveDestination(
            parentID: nil,
            previousTaskID: taskMovePreviousTaskID(
                visibleSiblingIDs: roots.map(\.id),
                insertionIndex: parentIndex + 1,
                reversed: rootsReversed
            )
        )
    }
}

/// The Google-order `previous` sibling for a task inserted at
/// `insertionIndex` among `visibleSiblingIDs`, which are listed as shown on
/// screen. Shown top to bottom, that is the row above the gap; shown reversed,
/// Google's order runs bottom to top, so it is the row below the gap. Nil
/// means first in Google order. Shared by the Move commands and by drops.
func taskMovePreviousTaskID(visibleSiblingIDs: [String], insertionIndex: Int, reversed: Bool) -> String? {
    if reversed {
        return insertionIndex < visibleSiblingIDs.count ? visibleSiblingIDs[max(insertionIndex, 0)] : nil
    }
    return insertionIndex > 0 ? visibleSiblingIDs[min(insertionIndex, visibleSiblingIDs.count) - 1] : nil
}

/// The task's current place among the open tasks of its sibling group, as a
/// `TaskMoveDestination`: its parent and the open sibling directly before it
/// in Google order. Nil when the task is missing.
func taskCurrentPlacement(of taskID: String, in tasks: [TaskItem]) -> TaskMoveDestination? {
    guard let task = tasks.first(where: { $0.id == taskID }) else { return nil }
    let siblings = tasksSortedByGooglePosition(
        tasks.filter { $0.parent == task.parent && (!$0.isCompleted || $0.id == taskID) }
    )
    guard let index = siblings.firstIndex(where: { $0.id == taskID }) else { return nil }
    return TaskMoveDestination(parentID: task.parent, previousTaskID: index > 0 ? siblings[index - 1].id : nil)
}
