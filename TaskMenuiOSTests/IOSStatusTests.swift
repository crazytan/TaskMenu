import XCTest
@testable import TaskMenu

/// The line under the title, and the two cards of a conflict.
@MainActor
final class IOSStatusTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func note(
        error: String? = nil, offline: Bool = false, saved: Date? = nil, waiting: Int = 0, conflicts: Int = 0,
        signingOut: Bool = false
    ) -> StatusNote? {
        StatusNote.make(
            error: error, isOffline: offline, savedAt: saved, waitingCount: waiting, conflictCount: conflicts,
            isSigningOut: signingOut, now: now
        )
    }

    func testItSaysNothingWhileAllIsWell() {
        XCTAssertNil(note())
        XCTAssertNil(note(saved: now, waiting: 2), "changes on their way are not news")
    }

    func testTheMostUrgentComesFirst() {
        XCTAssertEqual(note(error: "No", offline: true, conflicts: 1)?.kind, .error)
        XCTAssertEqual(note(offline: true, waiting: 1, conflicts: 1, signingOut: true)?.kind, .signingOut)
        XCTAssertEqual(note(offline: true, waiting: 1, conflicts: 1)?.kind, .conflicts)
        XCTAssertEqual(note(offline: true, waiting: 1)?.kind, .offline)
    }

    func testItCounts() {
        XCTAssertEqual(note(offline: true, waiting: 1)?.text, "Offline. 1 change will be sent later.")
        XCTAssertEqual(note(offline: true, waiting: 3)?.text, "Offline. 3 changes will be sent later.")
        XCTAssertEqual(note(conflicts: 1)?.text, "1 change needs your review.")
        XCTAssertEqual(note(offline: true)?.text, "Offline.")
    }

    func testItSaysHowOldTheTasksAre() {
        XCTAssertEqual(note(offline: true, saved: now.addingTimeInterval(-20))?.text, "Offline. Updated just now.")
        XCTAssertEqual(note(offline: true, saved: now.addingTimeInterval(-5 * 60))?.text, "Offline. Updated 5 min ago.")
        XCTAssertFalse(updatedText(now.addingTimeInterval(-3 * 86400), now: now).contains("ago"))
    }

    private func task(_ title: String, due: String? = nil) -> TaskItem {
        TaskItem(
            id: "t", title: title, notes: nil, status: .needsAction, due: due, selfLink: nil, parent: nil,
            position: nil, updated: "2026-12-29T09:00:00.000Z"
        )
    }

    func testTheReviewShowsBothVersions() {
        let conflict = PendingEditConflict(
            edit: PendingEdit(kind: .update(
                listID: "l", before: task("Call"), after: task("Call Ana", due: "2026-12-31T00:00:00.000Z")
            )),
            serverTask: task("Call Ben"), reason: .changedElsewhere
        )
        let review = ConflictReview(conflict, accountName: "Work", listTitle: "Home")
        XCTAssertEqual(review.place, "Work · Home")
        XCTAssertEqual(review.mine.title, "Call Ana")
        XCTAssertEqual(review.googles.title, "Call Ben")
        XCTAssertEqual(review.googles.details, ["No date"])
        XCTAssertTrue(review.googles.heading.hasPrefix("Google Tasks · "))
        XCTAssertNotNil(review.mine.button)
        XCTAssertNotNil(review.googles.button)
    }

    func testTheReviewSaysWhenTheTaskIsGone() {
        let conflict = PendingEditConflict(
            edit: PendingEdit(kind: .update(listID: "l", before: task("Call"), after: task("Call Ana"))),
            serverTask: nil, reason: .deletedElsewhere
        )
        let review = ConflictReview(conflict, accountName: nil, listTitle: nil)
        XCTAssertNil(review.place)
        XCTAssertEqual(review.googles.title, "Deleted")
        XCTAssertNotNil(review.explanation)
    }

    func testTheConflictSwitchEndsOnAReview() async throws {
        let state = AppStateFactory.testing(LaunchOptions(arguments: ["TaskMenu", "--testing-window", "--conflict"]))
        // Its fake writes take their time.
        for _ in 0..<1000 where state.pendingEditConflicts.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(state.statusNote?.kind, .conflicts)
    }
}
