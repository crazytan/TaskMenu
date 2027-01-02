import Foundation

/// Where a dragged row lands. The list shows parents and subtasks as one flat
/// run of rows, so a drop is translated into a parent and a sibling:
/// - a parent goes between other parents, taking its subtasks along;
/// - a subtask goes under the parent above the drop, which can be another one.
///   "Move Out of Parent" in the row's menu makes it a task of its own.
///
/// `offset` is SwiftUI's: the row index, before the move, to insert at. Nil
/// when the drop makes no sense, such as a subtask above every parent.
/// `reversed` is true while My order runs bottom to top. In All, `listIDs` has
/// each task's list: a task can only land among its own list's.
func taskDropDestination(
    in rows: [TaskListTaskEntry],
    from source: Int,
    to offset: Int,
    reversed: Bool,
    listIDs: [String: String]? = nil
) -> TaskMoveDestination? {
    guard rows.indices.contains(source), (0...rows.count).contains(offset) else { return nil }
    let moved = rows[source].task
    guard !moved.isCompleted else { return nil }
    let above = rows[..<offset].map(\.task).filter { $0.id != moved.id && $0.parent != moved.id }

    if rows[source].indentLevel == 0 {
        let roots = rows.filter { $0.indentLevel == 0 && $0.task.id != moved.id }.map(\.task.id)
        let index = roots.filter { id in above.contains { $0.id == id } }.count
        if let listIDs {
            func listID(at index: Int) -> String? { roots.indices.contains(index) ? listIDs[roots[index]] : nil }
            guard let own = listIDs[moved.id] else { return nil }
            guard listID(at: index - 1) == own || listID(at: index) == own else { return nil }
            // Not after a subtask shown without its completed parent: to
            // Google it is still a subtask.
            let previous = above.last { $0.parent == nil && listIDs[$0.id] == own }
            return TaskMoveDestination(parentID: nil, previousTaskID: previous?.id)
        }
        return TaskMoveDestination(
            parentID: nil,
            previousTaskID: taskMovePreviousTaskID(visibleSiblingIDs: roots, insertionIndex: index, reversed: reversed)
        )
    }

    let rootIDs = Set(rows.filter { $0.indentLevel == 0 }.map(\.task.id))
    guard let parent = above.last(where: { rootIDs.contains($0.id) }), parent.parent == nil,
          listIDs?[parent.id] == listIDs?[moved.id]
    else { return nil }
    return TaskMoveDestination(
        parentID: parent.id,
        previousTaskID: above.last { $0.parent == parent.id && !$0.isCompleted }?.id
    )
}
