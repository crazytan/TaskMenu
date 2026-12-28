import XCTest
@testable import TaskMenu

final class PendingEditPresentationTests: XCTestCase {
    private func task(_ title: String, completed: Bool = false) -> TaskItem {
        var task = TaskItem(
            id: "t1",
            title: title,
            notes: nil,
            status: .needsAction,
            due: nil,
            selfLink: nil,
            parent: nil,
            position: nil,
            updated: "2026-12-10T10:00:00.000Z"
        )
        task.isCompleted = completed
        return task
    }

    // MARK: Strip

    func testNoStripWithNothingQueuedOrInConflict() {
        XCTAssertNil(PendingEditPresentation.stripStyle(progress: nil, isOffline: false, queuedCount: 0, conflictCount: 0))
    }

    func testQueuedEditsShowTheOfflineStrip() {
        XCTAssertEqual(
            PendingEditPresentation.stripStyle(progress: nil, isOffline: true, queuedCount: 2, conflictCount: 1),
            .offline
        )
    }

    func testQueuedEditsShowAPlainWaitingStripWhileOnline() {
        XCTAssertEqual(
            PendingEditPresentation.stripStyle(progress: nil, isOffline: false, queuedCount: 1, conflictCount: 0),
            .waiting
        )
    }

    func testAReplayShowsProgressAheadOfEverythingElse() {
        XCTAssertEqual(
            PendingEditPresentation.stripStyle(
                progress: PendingEditSyncProgress(completed: 1, total: 4),
                isOffline: false,
                queuedCount: 3,
                conflictCount: 2
            ),
            .syncing(fractionCompleted: 0.25)
        )
    }

    func testConflictsAloneShowTheReviewStrip() {
        XCTAssertEqual(
            PendingEditPresentation.stripStyle(progress: nil, isOffline: false, queuedCount: 0, conflictCount: 1),
            .conflicts
        )
    }

    func testAWaitingSignOutAlwaysShowsAStrip() {
        XCTAssertEqual(
            PendingEditPresentation.stripStyle(
                progress: nil,
                isOffline: false,
                queuedCount: 0,
                conflictCount: 0,
                isSignOutWaiting: true
            ),
            .waiting
        )
    }

    // MARK: Conflict alerts

    func testChangedElsewhereOffersKeepMineAndShowsGooglesVersion() {
        let conflict = PendingEditConflict(
            edit: PendingEdit(kind: .update(listID: "l", before: task("Buy milk"), after: task("Buy oat milk"))),
            serverTask: task("Buy soy milk"),
            reason: .changedElsewhere
        )

        let alert = PendingEditPresentation.conflictAlert(for: conflict)

        XCTAssertEqual(alert.messageText, "“Buy oat milk” was changed on another device")
        XCTAssertEqual(
            alert.informativeText,
            "Your change: Title: Buy milk → Buy oat milk.\nGoogle Tasks now has: “Buy soy milk”."
        )
        XCTAssertEqual(alert.keepMineTitle, "Keep Mine")
        XCTAssertEqual(alert.keepGooglesTitle, "Keep Google's")
        XCTAssertEqual(alert.laterTitle, "Later")
    }

    /// With the same title, the question would not show what else is there.
    func testChangedElsewhereNamesTheOtherFieldsChangedThere() {
        var server = task("Buy milk", completed: true)
        server.notes = "Two litres"
        server.due = "2026-12-30T00:00:00.000Z"
        let conflict = PendingEditConflict(
            edit: PendingEdit(kind: .update(listID: "l", before: task("Buy milk"), after: task("Buy oat milk"))),
            serverTask: server,
            reason: .changedElsewhere
        )

        XCTAssertEqual(
            PendingEditPresentation.conflictAlert(for: conflict).informativeText,
            "Your change: Title: Buy milk → Buy oat milk.\nGoogle Tasks now has: “Buy milk”."
                + "\nAlso changed there: notes, scheduled date, marked completed."
        )
    }

    func testAWidgetCompletionDoesNotClaimTheNotesChanged() {
        var server = task("Buy soy milk")
        server.notes = "Two litres"
        let conflict = PendingEditConflict(
            edit: PendingEdit(kind: .complete(listID: "l", task: task("Buy milk"))),
            serverTask: server,
            reason: .changedElsewhere
        )

        XCTAssertFalse(PendingEditPresentation.conflictAlert(for: conflict).informativeText.contains("notes"))
    }

    func testAnEditOfATaskDeletedElsewhereCanRecreateIt() {
        let conflict = PendingEditConflict(
            edit: PendingEdit(kind: .update(listID: "l", before: task("Call Sam"), after: task("Call Sam", completed: true))),
            serverTask: nil,
            reason: .deletedElsewhere
        )

        let alert = PendingEditPresentation.conflictAlert(for: conflict)

        XCTAssertEqual(alert.messageText, "“Call Sam” was deleted on another device")
        XCTAssertEqual(
            alert.informativeText,
            "Your change: Marked completed.\nKeep Mine adds the task back with your change."
        )
        XCTAssertEqual(alert.keepMineTitle, "Keep Mine")
        XCTAssertEqual(alert.keepGooglesTitle, "Keep Google's")
    }

    func testAMoveOfATaskDeletedElsewhereCanOnlyBeDiscarded() {
        let conflict = PendingEditConflict(
            edit: PendingEdit(kind: .move(
                listID: "l",
                task: task("Call Sam"),
                parentID: nil,
                previousID: nil,
                destinationListID: nil
            )),
            serverTask: nil,
            reason: .deletedElsewhere
        )

        let alert = PendingEditPresentation.conflictAlert(for: conflict)

        XCTAssertEqual(alert.messageText, "“Call Sam” was deleted on another device")
        XCTAssertEqual(alert.informativeText, "Your change: Reordered.\nThe task no longer exists, so this change can't be saved.")
        XCTAssertNil(alert.keepMineTitle)
        XCTAssertEqual(alert.keepGooglesTitle, "Discard")
    }

    func testAFailedEditOffersToTryAgain() {
        let conflict = PendingEditConflict(
            edit: PendingEdit(kind: .delete(listID: "l", task: task("Call Sam"))),
            serverTask: nil,
            reason: .failed(message: "Server error 500: Backend error")
        )

        let alert = PendingEditPresentation.conflictAlert(for: conflict)

        XCTAssertEqual(alert.messageText, "“Call Sam” could not be saved")
        XCTAssertEqual(alert.informativeText, "Your change: Deleted.\nGoogle Tasks said: Server error 500: Backend error")
        XCTAssertEqual(alert.keepMineTitle, "Try Again")
        XCTAssertEqual(alert.keepGooglesTitle, "Discard")
    }

    // MARK: Sign-out confirmation

    func testSignOutConfirmationOffersToSyncFirst() {
        let one = PendingEditPresentation.signOutConfirmation(queuedCount: 1, conflictCount: 0, action: "Sign Out")
        XCTAssertEqual(one.messageText, "Sign out and discard 1 unsynced change?")
        XCTAssertEqual(
            one.informativeText,
            "It hasn't reached Google Tasks yet. Sync and Sign Out sends it first; Sign Out Anyway deletes it from this Mac."
        )
        XCTAssertEqual(one.syncFirstTitle, "Sync and Sign Out")
        XCTAssertEqual(one.discardTitle, "Sign Out Anyway")
        XCTAssertEqual(one.cancelTitle, "Cancel")

        let three = PendingEditPresentation.signOutConfirmation(queuedCount: 2, conflictCount: 1, action: "Disconnect")
        XCTAssertEqual(three.messageText, "Disconnect and discard 3 unsynced changes?")
        XCTAssertEqual(
            three.informativeText,
            "They haven't reached Google Tasks yet. Sync and Disconnect sends them first; Disconnect Anyway deletes them from this Mac."
        )
        XCTAssertEqual(three.syncFirstTitle, "Sync and Disconnect")
        XCTAssertEqual(three.discardTitle, "Disconnect Anyway")
    }

    func testWithOnlyConflictsThereIsNothingToSyncFirst() {
        let conflictsOnly = PendingEditPresentation.signOutConfirmation(queuedCount: 0, conflictCount: 2, action: "Sign Out")
        XCTAssertEqual(conflictsOnly.messageText, "Sign out and discard 2 unsynced changes?")
        XCTAssertEqual(
            conflictsOnly.informativeText,
            "They conflict with edits made elsewhere. Review them first, or Sign Out Anyway to delete them from this Mac."
        )
        XCTAssertNil(conflictsOnly.syncFirstTitle)
        XCTAssertEqual(conflictsOnly.discardTitle, "Sign Out Anyway")
    }

    func testOtherAccountQuestionSaysWhoseChangesGo() {
        let alert = PendingEditPresentation.otherAccountAlert(
            for: OtherAccountEdits(count: 3, ownerEmail: "me@example.com", currentEmail: "work@example.com")
        )
        XCTAssertEqual(alert.title, "Delete 3 unsynced changes?")
        XCTAssertEqual(
            alert.message,
            "They were made by me@example.com and haven't reached Google Tasks yet. "
                + "Signing in as work@example.com deletes them from this Mac. "
                + "Cancel signs out and keeps them for me@example.com."
        )
        XCTAssertEqual(alert.buttons.map(\.title), ["Cancel", "Sign In Anyway"])
        XCTAssertEqual(alert.buttons.map(\.role), [.cancel, .destructive])

        let unknown = PendingEditPresentation.otherAccountAlert(
            for: OtherAccountEdits(count: 1, ownerEmail: nil, currentEmail: "work@example.com")
        )
        XCTAssertEqual(unknown.title, "Delete 1 unsynced change?")
        XCTAssertTrue(unknown.message.hasPrefix("It was made by another account and hasn't reached"))
    }

}
