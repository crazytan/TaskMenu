import XCTest
@testable import TaskMenu

/// Covers `TaskWidgetProjection`'s open-task filtering, root ordering,
/// subtask flattening/orphan policy, row-budget truncation, and due-date
/// bucketing.
final class TaskWidgetProjectionTests: XCTestCase {
    private func makeTask(
        id: String,
        parent: String? = nil,
        status: TaskItem.TaskStatus = .needsAction,
        due: String? = nil,
        position: String? = nil,
        updated: String? = nil
    ) -> TaskWidgetTaskSnapshot {
        TaskWidgetTaskSnapshot(
            id: id, title: "Task \(id)", status: status, due: due, parent: parent, position: position, updated: updated
        )
    }

    private func wireString(daysFromNow offset: Int, now: Date, calendar: Calendar) -> String {
        let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now))!
        return DateFormatting.formatGoogleTaskDueDate(day, calendar: calendar)
    }

    // MARK: Open-only filtering

    func testOpenOnlyFilteringExcludesCompletedTasks() {
        let open = makeTask(id: "open", status: .needsAction, position: "1")
        let completed = makeTask(id: "done", status: .completed, position: "2")

        let result = TaskWidgetProjection.project(tasks: [open, completed], sortOrder: .myOrder, rowBudget: 10)

        XCTAssertEqual(result.rows.map(\.task.id), ["open"])
    }

    // MARK: Root ordering — Google position / due date / ties

    func testGoogleOrderSortsByPositionWithMissingPositionsLastTiedByOriginalOrder() {
        let noPosition = makeTask(id: "c", position: nil)
        let bPosition = makeTask(id: "b", position: "b-position")
        let aPosition = makeTask(id: "a", position: "a-position")

        let result = TaskWidgetProjection.project(tasks: [noPosition, bPosition, aPosition], sortOrder: .myOrder, rowBudget: 10)

        XCTAssertEqual(result.rows.map(\.task.id), ["a", "b", "c"])
    }

    func testPositionTieBreaksByOriginalInputOrder() {
        let first = makeTask(id: "first", position: "00000000000000000000")
        let second = makeTask(id: "second", position: "00000000000000000000")

        let result = TaskWidgetProjection.project(tasks: [first, second], sortOrder: .myOrder, rowBudget: 10)

        XCTAssertEqual(result.rows.map(\.task.id), ["first", "second"])
    }

    func testDueDateOrderSortsAscendingWithUndatedLast() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let now = Date()

        let overdue = makeTask(id: "overdue", due: wireString(daysFromNow: -2, now: now, calendar: calendar), position: "3")
        let today = makeTask(id: "today", due: wireString(daysFromNow: 0, now: now, calendar: calendar), position: "1")
        let undated = makeTask(id: "undated", due: nil, position: "0")

        let result = TaskWidgetProjection.project(
            tasks: [undated, today, overdue],
            sortOrder: .dueDate,
            rowBudget: 10,
            now: now,
            calendar: calendar
        )

        XCTAssertEqual(result.rows.map(\.task.id), ["overdue", "today", "undated"])
    }

    func testLastModifiedOrderMatchesAppAndHonoursReverse() {
        let older = makeTask(id: "older", position: "0", updated: "2026-03-01T10:00:00.000Z")
        let newer = makeTask(id: "newer", position: "1", updated: "2026-03-02T10:00:00.000Z")
        let never = makeTask(id: "never", position: "2")

        let normal = TaskWidgetProjection.project(tasks: [older, newer, never], sortOrder: .lastModified, rowBudget: 10)
        XCTAssertEqual(normal.rows.map(\.task.id), ["newer", "older", "never"])

        let reversed = TaskWidgetProjection.project(
            tasks: [older, newer, never], sortOrder: .lastModified, sortReversed: true, rowBudget: 10
        )
        XCTAssertEqual(reversed.rows.map(\.task.id), ["older", "newer", "never"])
    }

    func testReversedMyOrderKeepsSubtasksUnderTheirParent() {
        let first = makeTask(id: "first", position: "1")
        let firstChild = makeTask(id: "first-child", parent: "first", position: "1")
        let second = makeTask(id: "second", position: "2")

        let result = TaskWidgetProjection.project(
            tasks: [first, firstChild, second], sortOrder: .myOrder, sortReversed: true, rowBudget: 10
        )

        XCTAssertEqual(result.rows.map(\.task.id), ["second", "first", "first-child"])
    }

    func testMinimizeKeepsUpdatedTimestamp() {
        let task = TaskItem(
            id: "t", title: "T", notes: "private", status: .needsAction, due: nil,
            selfLink: nil, parent: nil, position: "1", updated: "2026-03-02T10:00:00.000Z"
        )

        XCTAssertEqual(TaskWidgetTimelineLoader.minimize([task]).first?.updated, "2026-03-02T10:00:00.000Z")
    }

    /// Snapshots written before `updated` existed must still decode.
    func testTaskSnapshotDecodesWithoutUpdated() throws {
        let json = Data(#"{"id":"t","title":"T","status":"needsAction","position":"1"}"#.utf8)

        let snapshot = try JSONDecoder().decode(TaskWidgetTaskSnapshot.self, from: json)

        XCTAssertNil(snapshot.updated)
        XCTAssertEqual(snapshot.position, "1")
    }

    // MARK: Subtask placement and orphan policy

    func testSubtasksFollowParentImmediatelyInGoogleOrderRegardlessOfSortOrder() {
        let root = makeTask(id: "root", position: "1")
        let sub2 = makeTask(id: "sub2", parent: "root", position: "2")
        let sub1 = makeTask(id: "sub1", parent: "root", position: "1")

        // Sort order is .dueDate; subtasks must still follow in Google
        // (position) order, matching AppState's subtasks(of:) behavior.
        let result = TaskWidgetProjection.project(tasks: [root, sub2, sub1], sortOrder: .dueDate, rowBudget: 10)

        XCTAssertEqual(result.rows.map(\.task.id), ["root", "sub1", "sub2"])
        XCTAssertEqual(result.rows.map(\.isSubtask), [false, true, true])
    }

    func testOrphanSubtaskWithCompletedParentIsPromotedToRoot() {
        let completedParent = makeTask(id: "parent", status: .completed, position: "1")
        let orphan = makeTask(id: "child", parent: "parent", position: "1")

        let result = TaskWidgetProjection.project(tasks: [completedParent, orphan], sortOrder: .myOrder, rowBudget: 10)

        XCTAssertEqual(result.rows.map(\.task.id), ["child"])
        XCTAssertFalse(result.rows[0].isSubtask, "an orphaned subtask must render as a root row")
    }

    func testOrphanSubtaskWithMissingParentIsPromotedToRoot() {
        let orphan = makeTask(id: "child", parent: "does-not-exist", position: "1")

        let result = TaskWidgetProjection.project(tasks: [orphan], sortOrder: .myOrder, rowBudget: 10)

        XCTAssertEqual(result.rows.map(\.task.id), ["child"])
        XCTAssertFalse(result.rows[0].isSubtask)
    }

    // MARK: Row budgets and "+N more"

    func testDefaultRowBudgetConstantsMatchContract() {
        XCTAssertEqual(TaskWidgetProjectionConstants.smallRowBudget, 3)
        XCTAssertEqual(TaskWidgetProjectionConstants.mediumRowBudget, 6)
        XCTAssertEqual(TaskWidgetProjectionConstants.largeRowBudget, 10)
        XCTAssertEqual(TaskWidgetProjectionConstants.extraLargeRowBudget, 24)
        XCTAssertEqual(TaskWidgetProjectionConstants.extraLargePairedRowBudget, 12)
    }

    // MARK: Extra Large — two columns

    /// "r" a task, "s" a subtask; capital letters have a due date.
    private func columnRows(_ pattern: String) -> [TaskWidgetProjectedRow] {
        pattern.enumerated().map { index, kind in
            TaskWidgetProjectedRow(
                task: makeTask(id: "\(index)", position: "\(index)"),
                isSubtask: kind.lowercased() == "s",
                dueTreatment: kind.isUppercase ? .dueToday : .undated
            )
        }
    }

    private func firstColumn(_ pattern: String, footerHeight: Double = 0) -> Int {
        TaskWidgetColumns.firstColumnCount(of: columnRows(pattern), footerHeight: footerHeight)
    }

    func testColumnsAreEvenAndTheFirstIsTheLongerOne() {
        XCTAssertEqual(firstColumn("rrrrrr"), 3)
        XCTAssertEqual(firstColumn("rrrrr"), 3)
        XCTAssertEqual(firstColumn("RRrrr"), 2, "rows with a due date are taller")
    }

    func testMoreCountsAsPartOfTheSecondColumn() {
        XCTAssertEqual(firstColumn("rrrr"), 2)
        XCTAssertEqual(firstColumn("rrrr", footerHeight: 26), 3)
    }

    func testColumnsKeepATaskWithItsSubtasks() {
        XCTAssertEqual(firstColumn("rrrssr"), 2)
    }

    func testColumnsSplitAGroupTooTallForOne() {
        XCTAssertEqual(firstColumn("rsssssssss"), 5)
    }

    func testColumnsOfHardlyAnyRows() {
        XCTAssertEqual(firstColumn(""), 0)
        XCTAssertEqual(firstColumn("r"), 1)
        XCTAssertEqual(firstColumn("rs"), 1)
    }

    private func arrangements(
        _ pattern: String, remainder: Int = 0, stale: Bool = false, height: Double, textScale: Double = 1
    ) -> [TaskWidgetArrangement] {
        TaskWidgetArrangement.candidates(
            rows: columnRows(pattern), remainderCount: remainder, showsLastUpdated: stale, height: height,
            textScale: textScale
        )
    }

    func testTwoColumnsOnlyOnceTheRowsDoNotFitInOne() {
        XCTAssertEqual(arrangements("rrrr", height: 300).first, TaskWidgetArrangement(visibleCount: 4))
        XCTAssertEqual(
            arrangements("rrrrrrrrrrrr", height: 200).first,
            TaskWidgetArrangement(visibleCount: 12, firstColumnCount: 6)
        )
    }

    /// Each of two lists side by side has one column, and the same guarantee:
    /// the layout with the most rows that fits is measured.
    func testAListBesideAnotherHasOneColumn() {
        for pattern in ["rrrrrrrrrrrr", "RRRRRRRRRRRR", "RsrRsrRsrRsr", "rs", "R"] {
            let rows = columnRows(pattern)
            for height in stride(from: 60.0, through: 500, by: 5) {
                let measured = TaskWidgetArrangement.candidates(
                    rows: rows, remainderCount: 0, showsLastUpdated: false, height: height, allowsTwoColumns: false
                )
                XCTAssertTrue(measured.allSatisfy { $0.firstColumnCount == nil })
                XCTAssertLessThanOrEqual(measured.count, 4, "three with rows, \(pattern) \(height)")
                let best = (1...rows.count).last { count in
                    25 + TaskWidgetColumns.height(of: rows.prefix(count)) + (count < rows.count ? 21 : 0) <= height
                } ?? 0
                XCTAssertTrue(measured.contains { $0.visibleCount == best }, "\(pattern) \(height): \(measured)")
            }
        }
    }

    /// Small, Medium, Large and Extra Large of Text Size.
    private let textScales = [15.0 / 17, 1, 21.0 / 17, 28.0 / 17]

    func testBiggerTextLeavesRoomForFewerRows() {
        let most = textScales.map { scale in
            TaskWidgetArrangement.candidates(
                rows: columnRows("rrrrrrrrrrrr"), remainderCount: 0, showsLastUpdated: false, height: 250,
                allowsTwoColumns: false, textScale: scale
            ).first?.visibleCount ?? 0
        }
        XCTAssertEqual(most, most.sorted(by: >))
        XCTAssertEqual(Set(most).count, 4, "\(most)")
    }

    func testSmallTextHasABiggerRowBudget() {
        XCTAssertEqual([3, 6, 10].map(TaskWidgetProjectionConstants.smallTextRowBudget), [4, 7, 12])
    }

    func testLayoutsEndWithoutRows() {
        XCTAssertEqual(arrangements("", height: 300), [TaskWidgetArrangement(visibleCount: 0)])
        XCTAssertEqual(arrangements("rrr", height: 5), [TaskWidgetArrangement(visibleCount: 0)])
        XCTAssertEqual(arrangements("rrr", height: 300).last, TaskWidgetArrangement(visibleCount: 0))
    }

    func testTheFooterLeavesRoomForFewerRows() {
        let pattern = String(repeating: "R", count: 24)
        let live = arrangements(pattern, height: 340).first?.visibleCount ?? 0
        let stale = arrangements(pattern, remainder: 5, stale: true, height: 340).first?.visibleCount ?? 0
        XCTAssertGreaterThan(live, 0)
        XCTAssertLessThan(stale, live)
    }

    /// The heights are estimates: with real ones a little different, the
    /// layout with the most rows must still be among those measured, at every
    /// text size. Two columns lose two rows for each step in height, so a fixed
    /// number of layouts can miss it and leave the widget empty.
    func testTheBestLayoutIsAlwaysMeasured() {
        let budget = TaskWidgetProjectionConstants.extraLargeRowBudget
        for scale in textScales {
            for (header, undated, dated) in [(19.0, 21.0, 32.5), (23.0, 21.0, 32.5), (19.0, 22.0, 33.0), (23.0, 22.0, 33.0)] {
                for pattern in ["r", "R", "Rr", "rrR", "rss", "Rsssss"].map({ String(repeating: $0, count: budget / $0.count) }) {
                    let rows = columnRows(pattern)
                    func height(_ rows: some Collection<TaskWidgetProjectedRow>) -> Double {
                        rows.reduce(0) { $0 + ($1.dueTreatment == .undated ? undated : dated) * scale } + 4 * Double(max(rows.count - 1, 0))
                    }
                    func fits(_ arrangement: TaskWidgetArrangement, in available: Double) -> Bool {
                        let visible = rows.prefix(arrangement.visibleCount)
                        let first = arrangement.firstColumnCount ?? 0
                        let footer = arrangement.visibleCount < rows.count ? 6 + 14.5 * scale : 0
                        return header * scale + 6 + max(height(visible.prefix(first)), height(visible.dropFirst(first)) + footer) <= available
                    }
                    let twoColumns = (2...rows.count).map { count in
                        TaskWidgetArrangement(visibleCount: count, firstColumnCount: TaskWidgetColumns.firstColumnCount(
                            of: Array(rows.prefix(count)), footerHeight: count < rows.count ? 6 + 15 * scale : 0, textScale: scale
                        ))
                    }
                    for available in stride(from: 200.0, through: 400, by: 2) {
                        let best = twoColumns.last { fits($0, in: available) }?.visibleCount ?? 0
                        let measured = arrangements(pattern, height: available, textScale: scale)
                        let shown = measured.first { $0.visibleCount == 0 || fits($0, in: available) }?.visibleCount ?? 0
                        XCTAssertGreaterThanOrEqual(shown, best, "\(scale) \(pattern) \(available): \(measured)")
                        XCTAssertLessThanOrEqual(measured.map(\.visibleCount).reduce(0, +), 150, "half of one layout per row count")
                    }
                }
            }
        }
    }

    func testRowBudgetTruncatesMidSubtaskGroupAndReportsRemainder() {
        let root1 = makeTask(id: "root1", position: "1")
        let sub1a = makeTask(id: "sub1a", parent: "root1", position: "1")
        let root2 = makeTask(id: "root2", position: "2")

        let result = TaskWidgetProjection.project(tasks: [root1, sub1a, root2], sortOrder: .myOrder, rowBudget: 2)

        XCTAssertEqual(result.rows.map(\.task.id), ["root1", "sub1a"])
        XCTAssertEqual(result.remainderCount, 1)
    }

    func testRowBudgetNotExceededReportsZeroRemainder() {
        let root = makeTask(id: "root1", position: "1")

        let result = TaskWidgetProjection.project(tasks: [root], sortOrder: .myOrder, rowBudget: TaskWidgetProjectionConstants.smallRowBudget)

        XCTAssertEqual(result.rows.count, 1)
        XCTAssertEqual(result.remainderCount, 0)
    }

    // MARK: Due treatment

    func testDueTreatmentUndatedWhenNoDueDate() {
        XCTAssertEqual(TaskWidgetProjection.dueTreatment(for: nil), .undated)
    }

    func testDueTreatmentBucketsAcrossTimeZones() {
        for identifier in ["America/Los_Angeles", "Asia/Tokyo", "Pacific/Kiritimati"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: identifier)!
            let now = Date()

            let overdueWire = wireString(daysFromNow: -1, now: now, calendar: calendar)
            let todayWire = wireString(daysFromNow: 0, now: now, calendar: calendar)
            let tomorrowWire = wireString(daysFromNow: 1, now: now, calendar: calendar)
            let futureWire = wireString(daysFromNow: 5, now: now, calendar: calendar)

            XCTAssertEqual(TaskWidgetProjection.dueTreatment(for: overdueWire, now: now, calendar: calendar), .overdue, identifier)
            XCTAssertEqual(TaskWidgetProjection.dueTreatment(for: todayWire, now: now, calendar: calendar), .dueToday, identifier)
            XCTAssertEqual(TaskWidgetProjection.dueTreatment(for: tomorrowWire, now: now, calendar: calendar), .dueTomorrow, identifier)

            guard case .dated(let futureDate) = TaskWidgetProjection.dueTreatment(for: futureWire, now: now, calendar: calendar) else {
                XCTFail("expected .dated for a future date beyond tomorrow in \(identifier)")
                continue
            }
            let expectedFutureDay = calendar.date(byAdding: .day, value: 5, to: calendar.startOfDay(for: now))!
            XCTAssertTrue(calendar.isDate(futureDate, inSameDayAs: expectedFutureDay), identifier)
        }
    }

    func testDueTreatmentAcrossDSTSpringForwardBoundary() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        // March 8, 2026 is the US spring-forward DST transition (2:00am -> 3:00am).
        let now = calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 12))!

        let overdueWire = wireString(daysFromNow: -1, now: now, calendar: calendar)
        let todayWire = wireString(daysFromNow: 0, now: now, calendar: calendar)
        let tomorrowWire = wireString(daysFromNow: 1, now: now, calendar: calendar)

        XCTAssertEqual(TaskWidgetProjection.dueTreatment(for: overdueWire, now: now, calendar: calendar), .overdue)
        XCTAssertEqual(TaskWidgetProjection.dueTreatment(for: todayWire, now: now, calendar: calendar), .dueToday)
        XCTAssertEqual(TaskWidgetProjection.dueTreatment(for: tomorrowWire, now: now, calendar: calendar), .dueTomorrow)
    }

    func testDueTreatmentAcrossDSTFallBackBoundary() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        // November 1, 2026 is the US fall-back DST transition (2:00am -> 1:00am).
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 12))!

        let todayWire = wireString(daysFromNow: 0, now: now, calendar: calendar)
        let tomorrowWire = wireString(daysFromNow: 1, now: now, calendar: calendar)

        XCTAssertEqual(TaskWidgetProjection.dueTreatment(for: todayWire, now: now, calendar: calendar), .dueToday)
        XCTAssertEqual(TaskWidgetProjection.dueTreatment(for: tomorrowWire, now: now, calendar: calendar), .dueTomorrow)
    }
}
