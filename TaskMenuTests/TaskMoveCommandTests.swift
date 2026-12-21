import AppKit
import XCTest
@testable import TaskMenu

/// The pure resolution of a Move command into `tasks.move`'s parent and
/// previous sibling, in both My order directions.
final class TaskMoveCommandTests: XCTestCase {
    private func task(
        _ id: String,
        parent: String? = nil,
        position: Int,
        completed: Bool = false
    ) -> TaskItem {
        TaskItem(
            id: id,
            title: id,
            notes: nil,
            status: completed ? .completed : .needsAction,
            due: nil,
            selfLink: nil,
            parent: parent,
            position: String(format: "%020d", position),
            updated: nil
        )
    }

    /// Google order: a, b (with b1, b2, done subtask bx), c, d, plus a
    /// completed root that never counts as a sibling. The array is shuffled
    /// so nothing depends on array order.
    private var tasks: [TaskItem] {
        [
            task("c", position: 2),
            task("b2", parent: "b", position: 1),
            task("a", position: 0),
            task("done", position: 4, completed: true),
            task("b", position: 1),
            task("bx", parent: "b", position: 2, completed: true),
            task("d", position: 3),
            task("b1", parent: "b", position: 0)
        ]
    }

    private func destination(
        _ command: TaskMoveCommand,
        _ id: String,
        reversed: Bool = false
    ) -> TaskMoveDestination? {
        taskMoveDestination(for: command, taskID: id, in: tasks, rootsReversed: reversed)
    }

    /// Applies the command the way AppState will and returns the open roots
    /// (or a parent's open subtasks) as shown on screen.
    private func shownOrder(
        after command: TaskMoveCommand,
        _ id: String,
        reversed: Bool = false,
        parent: String? = nil
    ) throws -> [String] {
        let target = try XCTUnwrap(destination(command, id, reversed: reversed))
        let moved = try XCTUnwrap(tasksReorderedAfterMove(
            tasks,
            movedTaskID: id,
            newParentID: target.parentID,
            previousTaskID: target.previousTaskID
        ))
        let group = tasksSortedByGooglePosition(moved.filter { $0.parent == parent && !$0.isCompleted }).map(\.id)
        return reversed && parent == nil ? group.reversed() : group
    }

    // MARK: - Top-level, My order

    func testUpAndDownStepPastWholeNeighbouringTasks() throws {
        XCTAssertEqual(try shownOrder(after: .down, "a"), ["b", "a", "c", "d"])
        XCTAssertEqual(try shownOrder(after: .up, "c"), ["a", "c", "b", "d"])
        XCTAssertEqual(destination(.down, "a"), TaskMoveDestination(parentID: nil, previousTaskID: "b"))
        XCTAssertEqual(destination(.up, "b"), TaskMoveDestination(parentID: nil, previousTaskID: nil))
    }

    func testTopAndBottomGoToTheEndsOfTheOpenTasks() throws {
        XCTAssertEqual(try shownOrder(after: .top, "c"), ["c", "a", "b", "d"])
        XCTAssertEqual(try shownOrder(after: .bottom, "b"), ["a", "c", "d", "b"])
        XCTAssertEqual(destination(.bottom, "b"), TaskMoveDestination(parentID: nil, previousTaskID: "d"))
    }

    func testCommandsAtAnEndDoNotApply() {
        XCTAssertNil(destination(.up, "a"))
        XCTAssertNil(destination(.top, "a"))
        XCTAssertNil(destination(.down, "d"))
        XCTAssertNil(destination(.bottom, "d"))
    }

    func testCompletedAndMissingTasksCannotMove() {
        for command in TaskMoveCommand.allCases {
            XCTAssertNil(destination(command, "done"), "\(command)")
            XCTAssertNil(destination(command, "bx"), "\(command)")
            XCTAssertNil(destination(command, "missing"), "\(command)")
        }
    }

    // MARK: - Subtasks

    func testSubtasksMoveWithinTheirParentOnly() throws {
        XCTAssertEqual(try shownOrder(after: .down, "b1", parent: "b"), ["b2", "b1"])
        XCTAssertEqual(try shownOrder(after: .up, "b2", parent: "b"), ["b2", "b1"])
        XCTAssertEqual(destination(.top, "b2"), TaskMoveDestination(parentID: "b", previousTaskID: nil))
        XCTAssertNil(destination(.up, "b1"))
        XCTAssertNil(destination(.down, "b2"), "a completed subtask below is not a sibling to pass")
    }

    func testSubtasksKeepGoogleOrderWhenRootsAreReversed() {
        XCTAssertEqual(destination(.down, "b1", reversed: true), TaskMoveDestination(parentID: "b", previousTaskID: "b2"))
        XCTAssertNil(destination(.up, "b1", reversed: true))
    }

    // MARK: - Nesting

    func testMakeSubtaskNestsUnderTheTaskAboveAsItsLastOpenSubtask() throws {
        XCTAssertEqual(destination(.makeSubtask, "c"), TaskMoveDestination(parentID: "b", previousTaskID: "b2"))
        XCTAssertEqual(try shownOrder(after: .makeSubtask, "c", parent: "b"), ["b1", "b2", "c"])
        XCTAssertEqual(destination(.makeSubtask, "b"), nil, "b has subtasks: Google Tasks allows one level")
        XCTAssertEqual(destination(.makeSubtask, "d"), TaskMoveDestination(parentID: "c", previousTaskID: nil))
        XCTAssertNil(destination(.makeSubtask, "a"), "nothing above")
        XCTAssertNil(destination(.makeSubtask, "b1"), "already a subtask")
    }

    func testMoveOutOfParentLandsJustBelowTheParentOnScreen() throws {
        XCTAssertEqual(destination(.moveOutOfParent, "b2"), TaskMoveDestination(parentID: nil, previousTaskID: "b"))
        XCTAssertEqual(try shownOrder(after: .moveOutOfParent, "b2"), ["a", "b", "b2", "c", "d"])
        XCTAssertNil(destination(.moveOutOfParent, "a"), "already top level")
    }

    // MARK: - Reversed My order

    func testReversedUpAndDownFollowTheScreen() throws {
        // Shown: d, c, b, a.
        XCTAssertEqual(try shownOrder(after: .up, "c", reversed: true), ["c", "d", "b", "a"])
        XCTAssertEqual(try shownOrder(after: .down, "c", reversed: true), ["d", "b", "c", "a"])
        XCTAssertEqual(destination(.up, "c", reversed: true), TaskMoveDestination(parentID: nil, previousTaskID: "d"))
        XCTAssertEqual(destination(.down, "b", reversed: true), TaskMoveDestination(parentID: nil, previousTaskID: nil))
        XCTAssertNil(destination(.up, "d", reversed: true))
        XCTAssertNil(destination(.down, "a", reversed: true))
    }

    func testReversedTopAndBottom() throws {
        XCTAssertEqual(try shownOrder(after: .top, "a", reversed: true), ["a", "d", "c", "b"])
        XCTAssertEqual(try shownOrder(after: .bottom, "d", reversed: true), ["c", "b", "a", "d"])
    }

    func testReversedNestingUsesTheTaskAboveOnScreen() throws {
        // Shown: d, c, b, a: the task above c is d.
        XCTAssertEqual(destination(.makeSubtask, "c", reversed: true), TaskMoveDestination(parentID: "d", previousTaskID: nil))
        XCTAssertEqual(try shownOrder(after: .moveOutOfParent, "b1", reversed: true), ["d", "c", "b", "b1", "a"])
    }

    // MARK: - Shared drop mapping

    func testPreviousTaskIDForAGapFollowsTheDirectionShown() {
        let shown = ["x", "y", "z"]
        XCTAssertNil(taskMovePreviousTaskID(visibleSiblingIDs: shown, insertionIndex: 0, reversed: false))
        XCTAssertEqual(taskMovePreviousTaskID(visibleSiblingIDs: shown, insertionIndex: 2, reversed: false), "y")
        XCTAssertEqual(taskMovePreviousTaskID(visibleSiblingIDs: shown, insertionIndex: 3, reversed: false), "z")
        XCTAssertEqual(taskMovePreviousTaskID(visibleSiblingIDs: shown, insertionIndex: 0, reversed: true), "x")
        XCTAssertEqual(taskMovePreviousTaskID(visibleSiblingIDs: shown, insertionIndex: 2, reversed: true), "z")
        XCTAssertNil(taskMovePreviousTaskID(visibleSiblingIDs: shown, insertionIndex: 3, reversed: true))
    }

    func testCurrentPlacementSkipsCompletedSiblings() {
        XCTAssertEqual(taskCurrentPlacement(of: "c", in: tasks), TaskMoveDestination(parentID: nil, previousTaskID: "b"))
        XCTAssertEqual(taskCurrentPlacement(of: "a", in: tasks), TaskMoveDestination(parentID: nil, previousTaskID: nil))
        XCTAssertEqual(taskCurrentPlacement(of: "b2", in: tasks), TaskMoveDestination(parentID: "b", previousTaskID: "b1"))
        XCTAssertNil(taskCurrentPlacement(of: "missing", in: tasks))
    }

    // MARK: - Keys

    func testShortcutsMapToCommands() {
        let optCmd: NSEvent.ModifierFlags = [.option, .command]
        XCTAssertEqual(TaskMoveCommand(keyCode: 126, characters: "", modifierFlags: optCmd.union([.numericPad, .function])), .up)
        XCTAssertEqual(TaskMoveCommand(keyCode: 125, characters: "", modifierFlags: optCmd), .down)
        XCTAssertEqual(TaskMoveCommand(keyCode: 126, characters: "", modifierFlags: optCmd.union(.shift)), .top)
        XCTAssertEqual(TaskMoveCommand(keyCode: 125, characters: "", modifierFlags: optCmd.union(.shift)), .bottom)
        XCTAssertEqual(TaskMoveCommand(keyCode: 30, characters: "]", modifierFlags: .command), .makeSubtask)
        XCTAssertEqual(TaskMoveCommand(keyCode: 33, characters: "[", modifierFlags: .command), .moveOutOfParent)

        XCTAssertNil(TaskMoveCommand(keyCode: 126, characters: "", modifierFlags: []), "plain arrows move the selection")
        XCTAssertNil(TaskMoveCommand(keyCode: 126, characters: "", modifierFlags: .command))
        XCTAssertNil(TaskMoveCommand(keyCode: 126, characters: "", modifierFlags: optCmd.union(.control)))
        XCTAssertNil(TaskMoveCommand(keyCode: 30, characters: "]", modifierFlags: [.command, .option]))
    }
}
