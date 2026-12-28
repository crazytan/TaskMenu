import XCTest
@testable import TaskMenu

/// `PendingEditQueue`'s coalescing and temporary-id rules, and the text a
/// `PendingEditConflict` shows in the Review list. Pure values, no I/O.
final class PendingEditQueueTests: XCTestCase {
    private func task(
        _ id: String,
        _ title: String,
        parent: String? = nil,
        updated: String? = "2026-12-10T10:00:00.000Z"
    ) -> TaskItem {
        TaskItem(
            id: id,
            title: title,
            notes: nil,
            status: .needsAction,
            due: nil,
            selfLink: nil,
            parent: parent,
            position: nil,
            updated: updated
        )
    }

    private func renamed(_ task: TaskItem, _ title: String) -> TaskItem {
        var copy = task
        copy.title = title
        return copy
    }

    private func completed(_ task: TaskItem, _ isCompleted: Bool = true) -> TaskItem {
        var copy = task
        copy.isCompleted = isCompleted
        return copy
    }

    // MARK: - Temporary ids

    func testTemporaryIDsAreRecognizable() {
        let id = PendingEditQueue.makeTemporaryID()
        XCTAssertTrue(PendingEditQueue.isTemporaryID(id))
        XCTAssertFalse(PendingEditQueue.isTemporaryID("MTIzNDU2Nzg5"))
        XCTAssertNotEqual(id, PendingEditQueue.makeTemporaryID())
    }

    // MARK: - Coalescing

    func testCreateThenDeleteLeavesNothing() {
        var queue = PendingEditQueue()
        let created = task("local-1", "Eggs", updated: nil)
        queue.enqueue(.createTask(listID: "list1", task: created))
        queue.enqueue(.delete(listID: "list1", task: created))

        XCTAssertTrue(queue.isEmpty)
    }

    func testDeletingAnOfflineParentAlsoDropsItsOfflineSubtasks() {
        var queue = PendingEditQueue()
        let parent = task("local-P", "Trip", updated: nil)
        let child = task("local-C", "Pack", parent: "local-P", updated: nil)
        queue.enqueue(.createTask(listID: "list1", task: parent))
        queue.enqueue(.createTask(listID: "list1", task: child))
        queue.enqueue(.update(listID: "list1", before: child, after: renamed(child, "Pack bags")))
        queue.enqueue(.delete(listID: "list1", task: parent))

        XCTAssertTrue(queue.isEmpty)
    }

    func testTwoUpdatesKeepTheLastFieldsAndTheFirstBase() throws {
        var queue = PendingEditQueue()
        let original = task("t1", "Buy milk")
        let first = renamed(original, "Buy oat milk")
        let second = renamed(first, "Buy almond milk")
        queue.enqueue(.update(listID: "list1", before: original, after: first))
        queue.enqueue(.update(listID: "list1", before: first, after: second))

        XCTAssertEqual(queue.count, 1)
        let edit = try XCTUnwrap(queue.edits.first)
        XCTAssertEqual(edit.kind, .update(listID: "list1", before: original, after: second))
    }

    func testCompleteThenUncompleteLeavesNothing() {
        var queue = PendingEditQueue()
        let original = task("t1", "Buy milk")
        queue.enqueue(.update(listID: "list1", before: original, after: completed(original)))
        queue.enqueue(.update(listID: "list1", before: completed(original), after: original))

        XCTAssertTrue(queue.isEmpty)
    }

    func testUpdatingAnOfflineTaskIsFoldedIntoItsCreate() throws {
        var queue = PendingEditQueue()
        let created = task("local-1", "Eggs", updated: nil)
        queue.enqueue(.createTask(listID: "list1", task: created))
        queue.enqueue(.update(listID: "list1", before: created, after: completed(renamed(created, "Free-range eggs"))))

        XCTAssertEqual(queue.count, 1)
        guard case let .createTask(listID, folded) = try XCTUnwrap(queue.edits.first).kind else {
            return XCTFail("Expected the create to remain")
        }
        XCTAssertEqual(listID, "list1")
        XCTAssertEqual(folded.id, "local-1")
        XCTAssertEqual(folded.title, "Free-range eggs")
        XCTAssertTrue(folded.isCompleted)
    }

    func testDeleteReplacesEarlierUpdatesAndKeepsTheServerBase() throws {
        var queue = PendingEditQueue()
        let original = task("t1", "Buy milk")
        queue.enqueue(.update(listID: "list1", before: original, after: renamed(original, "Buy oat milk")))
        queue.enqueue(.delete(listID: "list1", task: renamed(original, "Buy oat milk")))

        XCTAssertEqual(queue.count, 1)
        guard case let .delete(_, deleted) = try XCTUnwrap(queue.edits.first).kind else {
            return XCTFail("Expected a delete")
        }
        XCTAssertEqual(deleted.updated, original.updated)
        XCTAssertEqual(deleted.title, "Buy milk")
    }

    func testEditsOnDifferentTasksKeepTheirOrder() {
        var queue = PendingEditQueue()
        let a = task("a", "A")
        let b = task("b", "B")
        queue.enqueue(.update(listID: "list1", before: a, after: renamed(a, "A2")))
        queue.enqueue(.delete(listID: "list1", task: b))
        queue.enqueue(.move(listID: "list1", task: a, parentID: nil, previousID: "c", destinationListID: nil))

        XCTAssertEqual(queue.edits.map(\.kind), [
            .update(listID: "list1", before: a, after: renamed(a, "A2")),
            .delete(listID: "list1", task: b),
            .move(listID: "list1", task: a, parentID: nil, previousID: "c", destinationListID: nil),
        ])
    }

    // MARK: - Replacing temporary ids

    func testReplacingATaskIDRewritesLaterReferences() {
        var queue = PendingEditQueue()
        let parent = task("local-P", "Trip", updated: nil)
        let child = task("local-C", "Pack", parent: "local-P", updated: nil)
        let other = task("t9", "Other")
        queue.enqueue(.createTask(listID: "list1", task: parent))
        queue.enqueue(.createTask(listID: "list1", task: child))
        queue.enqueue(.move(listID: "list1", task: other, parentID: "local-P", previousID: "local-C", destinationListID: nil))
        queue.remove(id: queue.edits[0].id)

        queue.replaceTaskID("local-P", with: "real-P")

        XCTAssertEqual(queue.edits.map(\.kind), [
            .createTask(listID: "list1", task: task("local-C", "Pack", parent: "real-P", updated: nil)),
            .move(listID: "list1", task: other, parentID: "real-P", previousID: "local-C", destinationListID: nil),
        ])

        queue.replaceTaskID("local-C", with: "real-C")
        XCTAssertEqual(queue.edits.map(\.kind), [
            .createTask(listID: "list1", task: task("real-C", "Pack", parent: "real-P", updated: nil)),
            .move(listID: "list1", task: other, parentID: "real-P", previousID: "real-C", destinationListID: nil),
        ])
    }

    func testReplacingAListIDRewritesListAndDestinationReferences() {
        var queue = PendingEditQueue()
        let created = task("local-T", "Eggs", updated: nil)
        let moved = task("t1", "Milk")
        queue.enqueue(.createList(listID: "local-L", title: "Groceries"))
        queue.enqueue(.createTask(listID: "local-L", task: created))
        queue.enqueue(.move(listID: "list1", task: moved, parentID: nil, previousID: nil, destinationListID: "local-L"))
        queue.remove(id: queue.edits[0].id)

        queue.replaceListID("local-L", with: "real-L")

        XCTAssertEqual(queue.edits.map(\.kind), [
            .createTask(listID: "real-L", task: created),
            .move(listID: "list1", task: moved, parentID: nil, previousID: nil, destinationListID: "real-L"),
        ])
    }

    // MARK: - Conflict text

    func testConflictDescribesATitleChange() {
        let original = task("t1", "Buy milk")
        let conflict = PendingEditConflict(
            edit: PendingEdit(kind: .update(listID: "list1", before: original, after: renamed(original, "Buy oat milk"))),
            serverTask: renamed(original, "Buy soy milk"),
            reason: .changedElsewhere
        )

        XCTAssertEqual(conflict.title, "Buy oat milk")
        XCTAssertEqual(conflict.changeDescription, "Title: Buy milk → Buy oat milk")
    }

    func testConflictDescribesCompletionDeleteAndMove() {
        let original = task("t1", "Buy milk")
        let completion = PendingEditConflict(
            edit: PendingEdit(kind: .update(listID: "list1", before: original, after: completed(original))),
            serverTask: nil,
            reason: .deletedElsewhere
        )
        let deletion = PendingEditConflict(
            edit: PendingEdit(kind: .delete(listID: "list1", task: original)),
            serverTask: original,
            reason: .changedElsewhere
        )
        let move = PendingEditConflict(
            edit: PendingEdit(kind: .move(
                listID: "list1",
                task: original,
                parentID: nil,
                previousID: nil,
                destinationListID: "list2"
            )),
            serverTask: original,
            reason: .changedElsewhere
        )

        XCTAssertEqual(completion.changeDescription, "Marked completed")
        XCTAssertEqual(deletion.changeDescription, "Deleted")
        XCTAssertEqual(move.changeDescription, "Moved to another list")
        XCTAssertEqual(deletion.title, "Buy milk")
    }

    // MARK: - Deleting a new task others were placed after (second #30 review)

    func testDeletingANewTaskKeepsTheReorderOfATaskPlacedAfterIt() {
        var queue = PendingEditQueue()
        let created = task("local-1", "Eggs", updated: nil)
        let known = task("t1", "Buy milk")
        queue.enqueue(.createTask(listID: "list1", task: created))
        queue.enqueue(.move(listID: "list1", task: known, parentID: nil, previousID: "local-1", destinationListID: nil))
        queue.enqueue(.delete(listID: "list1", task: created))

        XCTAssertEqual(queue.edits.map(\.kind), [
            .move(listID: "list1", task: known, parentID: nil, previousID: nil, destinationListID: nil),
        ], "a new task comes first, so the one after it takes that place")
    }

    func testTheReorderKeptTakesThePlaceOfTheDeletedTask() {
        var queue = PendingEditQueue()
        let created = task("local-1", "Eggs", updated: nil)
        let known = task("t1", "Buy milk")
        queue.enqueue(.createTask(listID: "list1", task: created))
        queue.enqueue(.move(listID: "list1", task: created, parentID: nil, previousID: "t3", destinationListID: nil))
        queue.enqueue(.move(listID: "list1", task: known, parentID: nil, previousID: "local-1", destinationListID: nil))
        queue.enqueue(.delete(listID: "list1", task: created))

        XCTAssertEqual(queue.edits.map(\.kind), [
            .move(listID: "list1", task: known, parentID: nil, previousID: "t3", destinationListID: nil),
        ])
    }

    // MARK: - Deleting a parent goes by where its subtasks are now

    func testANewSubtaskMovedOutBeforeItsParentIsDeletedStays() {
        var queue = PendingEditQueue()
        let parent = task("t1", "Buy milk")
        let child = task("local-X", "X", parent: "t1", updated: nil)
        queue.enqueue(.createTask(listID: "list1", task: child))
        queue.enqueue(.move(listID: "list1", task: child, parentID: nil, previousID: nil, destinationListID: nil))
        queue.enqueue(.delete(listID: "list1", task: parent))

        XCTAssertEqual(queue.edits.map(\.kind), [
            .createTask(listID: "list1", task: child),
            .move(listID: "list1", task: child, parentID: nil, previousID: nil, destinationListID: nil),
            .delete(listID: "list1", task: parent),
        ])
    }

    func testANewSubtaskMovedOutOfANewParentNoLongerNamesIt() {
        var queue = PendingEditQueue()
        let parent = task("local-P", "Trip", updated: nil)
        let child = task("local-X", "X", parent: "local-P", updated: nil)
        queue.enqueue(.createTask(listID: "list1", task: parent))
        queue.enqueue(.createTask(listID: "list1", task: child))
        queue.enqueue(.move(listID: "list1", task: child, parentID: nil, previousID: "local-P", destinationListID: nil))
        queue.enqueue(.delete(listID: "list1", task: parent))

        XCTAssertEqual(queue.edits.map(\.kind), [
            .createTask(listID: "list1", task: task("local-X", "X", updated: nil)),
            .move(listID: "list1", task: child, parentID: nil, previousID: nil, destinationListID: nil),
        ])
    }

    func testANewTaskMovedUnderTheDeletedParentGoesWithIt() {
        var queue = PendingEditQueue()
        let parent = task("t1", "Buy milk")
        let created = task("local-X", "X", updated: nil)
        queue.enqueue(.createTask(listID: "list1", task: created))
        queue.enqueue(.move(listID: "list1", task: created, parentID: "t1", previousID: nil, destinationListID: nil))
        queue.enqueue(.delete(listID: "list1", task: parent))

        XCTAssertEqual(queue.edits.map(\.kind), [.delete(listID: "list1", task: parent)])
    }

    // MARK: - What Google had before a create

    func testKnownIDsAreKeptUntilTheEditIsReplacedAndGrow() throws {
        var queue = PendingEditQueue()
        queue.enqueue(.createTask(listID: "list1", task: task("local-1", "Eggs", updated: nil)))
        queue.enqueue(.createTask(listID: "list1", task: task("local-2", "Eggs", updated: nil)))
        let first = queue.edits[0].id
        queue.markSendAttempted(id: first, knownIDs: ["t1"])
        queue.addKnownID("srv-1")

        XCTAssertEqual(queue.edits[0].knownIDs, ["t1", "srv-1"])
        XCTAssertNil(queue.edits[1].knownIDs, "not sent yet: read when it is")

        let restored = try JSONDecoder().decode(PendingEditQueue.self, from: JSONEncoder().encode(queue))
        XCTAssertEqual(restored, queue)

        queue.unmarkSendAttempted(id: first)
        XCTAssertNil(queue.edits[0].sendAttempted)
        XCTAssertNil(queue.edits[0].knownIDs)
    }
}

/// The status-only completion a widget tap queues for a task the app had not
/// loaded.
final class PendingEditQueueWidgetCompletionTests: XCTestCase {
    private func task(_ id: String, updated: String? = "2026-12-10T10:00:00.000Z") -> TaskItem {
        TaskItem(
            id: id, title: "Task \(id)", notes: nil, status: .needsAction, due: nil,
            selfLink: nil, parent: nil, position: nil, updated: updated
        )
    }

    func testTappingTwiceQueuesOneCompletion() {
        var queue = PendingEditQueue()
        queue.enqueue(.complete(listID: "l1", task: task("t1")))
        queue.enqueue(.complete(listID: "l1", task: task("t1")))

        XCTAssertEqual(queue.count, 1)
    }

    func testACompletionKeepsGooglesCopyAsTheConflictBase() throws {
        var queue = PendingEditQueue()
        queue.enqueue(.complete(listID: "l1", task: task("t1")))

        let edit = try XCTUnwrap(queue.edits.first)
        XCTAssertEqual(edit.taskID, "t1")
        XCTAssertEqual(edit.listID, "l1")
        XCTAssertEqual(edit.serverBase?.updated, "2026-12-10T10:00:00.000Z")
    }

    /// The widget may have completed a newer copy than the app shows. The
    /// user deleted the one in the app, so that is what the conflict check
    /// compares with: with the widget's copy as the base, a change from
    /// another device that nobody here saw would be deleted without asking.
    func testDeletingReplacesTheCompletionAndKeepsTheAppsOwnBase() throws {
        var queue = PendingEditQueue()
        var shown = task("t1")
        shown.isCompleted = true
        queue.enqueue(.complete(listID: "l1", task: task("t1", updated: "2026-12-11T10:00:00.000Z")))
        queue.enqueue(.delete(listID: "l1", task: shown))

        XCTAssertEqual(queue.count, 1)
        guard case let .delete(_, base) = try XCTUnwrap(queue.edits.first).kind else {
            return XCTFail("expected a delete")
        }
        XCTAssertEqual(base.updated, "2026-12-10T10:00:00.000Z")
        XCTAssertFalse(base.isCompleted, "completed only on screen, for the widget")
    }

    func testIDSwapsAndRebasesReachTheCompletion() throws {
        var queue = PendingEditQueue()
        queue.enqueue(.complete(listID: "local-list", task: task("local-task")))
        queue.replaceTaskID("local-task", with: "srv-1")
        queue.replaceListID("local-list", with: "srv-list")
        queue.rebase(taskID: "srv-1", updated: "2026-12-12T10:00:00.000Z")

        let edit = try XCTUnwrap(queue.edits.first)
        guard case let .complete(listID, completed) = edit.kind else { return XCTFail("expected a completion") }
        XCTAssertEqual(listID, "srv-list")
        XCTAssertEqual(completed.id, "srv-1")
        XCTAssertEqual(completed.updated, "2026-12-12T10:00:00.000Z")
    }

    func testConflictDescribesAWidgetCompletion() {
        let conflict = PendingEditConflict(
            edit: PendingEdit(kind: .complete(listID: "l1", task: task("t1"))),
            serverTask: nil,
            reason: .deletedElsewhere
        )

        XCTAssertEqual(conflict.title, "Task t1")
        XCTAssertEqual(conflict.changeDescription, "Marked completed from the widget")
    }

    func testACompletionInFlightIsNeverDroppedByADelete() {
        var queue = PendingEditQueue()
        let sent = UUID()
        queue.enqueue(.complete(listID: "l1", task: task("t1")), id: sent)
        queue.enqueue(.delete(listID: "l1", task: task("t1")), sending: sent)

        XCTAssertEqual(queue.count, 2)
        XCTAssertEqual(queue.edits.first?.id, sent)
    }

    /// Completed, reopened in the app, then completed in the widget again.
    func testACompletionAfterAReopeningIsKept() {
        var queue = PendingEditQueue()
        var done = task("t1")
        done.isCompleted = true
        queue.enqueue(.complete(listID: "l1", task: task("t1")))
        queue.enqueue(.update(listID: "l1", before: done, after: task("t1")))
        queue.enqueue(.complete(listID: "l1", task: task("t1")))

        XCTAssertEqual(queue.count, 3)
    }
}
