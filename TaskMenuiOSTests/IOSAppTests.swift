import XCTest
@testable import TaskMenu

@MainActor
final class LaunchOptionsTests: XCTestCase {
    func testSwitchesAreIgnoredWithoutTestingWindow() {
        XCTAssertEqual(LaunchOptions(arguments: ["TaskMenu", "--demo", "--accounts", "2"]), LaunchOptions())
    }

    func testParsesEverySwitch() {
        let options = LaunchOptions(arguments: [
            "TaskMenu", "--testing-window", "--accounts", "2", "--settings", "--offline", "--list", "work-team",
        ])
        XCTAssertEqual(options, LaunchOptions(
            isTesting: true, isOffline: true, hasTwoAccounts: true, opensSettings: true, listID: "work-team"
        ))
    }

    func testAFlagWithoutItsValueIsIgnored() {
        XCTAssertNil(LaunchOptions(arguments: ["TaskMenu", "--testing-window", "--list"]).listID)
    }
}

@MainActor
final class TestingStateTests: XCTestCase {
    private func sections(_ state: AppState) -> [ListSection] {
        ListSections.make(taskLists: state.taskLists, accounts: state.accounts)
    }

    func testSignedOutStartsOnSignIn() {
        let state = AppStateFactory.testing(LaunchOptions(isTesting: true, isSignedOut: true))
        XCTAssertFalse(state.isSignedIn)
        XCTAssertTrue(state.accounts.isEmpty)
    }

    func testTwoAccountsLoadGroupedListsWithCounts() async throws {
        let state = AppStateFactory.testing(LaunchOptions(isTesting: true, hasTwoAccounts: true))
        XCTAssertTrue(state.isSignedIn)
        await state.refreshEverything()

        XCTAssertEqual(sections(state).map(\.title), ["testing-window@example.com", "work@example.com"])
        XCTAssertEqual(sections(state).last?.lists.map(\.id), ["work-projects", "work-team"])

        // The lists off screen are fetched in the background for their counts.
        for _ in 0..<200 where state.openTaskCount(ofListID: "work-team") == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(state.openTaskCount(ofListID: "work-projects"), 2)
        XCTAssertEqual(state.openTaskCount(ofListID: "work-team"), 1)
        XCTAssertEqual(state.openTaskCount(ofListID: "seeded-empty"), 0)
    }

    func testAnAccountThatMustSignInAgainKeepsItsSection() async {
        let state = AppStateFactory.testing(
            LaunchOptions(isTesting: true, hasTwoAccounts: true, isSecondAccountExpired: true)
        )
        await state.refreshEverything()
        XCTAssertEqual(sections(state).map(\.needsSignIn), [false, true])
        XCTAssertEqual(sections(state).last?.lists, [])

        await state.addAccount(signingInAgainTo: sections(state).last?.id)
        XCTAssertEqual(sections(state).map(\.needsSignIn), [false, false])
        XCTAssertEqual(sections(state).last?.lists.count, 2)
    }

    func testAddAccountAddsAThirdSection() async {
        let state = AppStateFactory.testing(LaunchOptions(isTesting: true, hasTwoAccounts: true))
        await state.refreshEverything()
        await state.addAccount()
        XCTAssertNil(state.accountErrorMessage)
        XCTAssertEqual(
            sections(state).map(\.title), ["testing-window@example.com", "work@example.com", "home@example.com"]
        )
    }

    func testDemoHasListsAndNoAccounts() async throws {
        let state = AppStateFactory.testing(LaunchOptions(isTesting: true, isDemo: true))
        XCTAssertTrue(state.isDemoMode)
        for _ in 0..<200 where state.taskLists.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(sections(state).map(\.title), [nil])
        XCTAssertEqual(sections(state).first?.lists.count, 3)
    }

    func testOfflineOpensOnTheSavedTasks() async {
        let state = AppStateFactory.testing(LaunchOptions(isTesting: true, isOffline: true))
        XCTAssertFalse(state.taskLists.isEmpty)
        await state.refreshEverything()
        XCTAssertTrue(state.isOffline)
        XCTAssertNotNil(state.errorMessage)
        XCTAssertFalse(TaskRows(state: state, pane: state.primaryPane).isEmpty)
    }

    func testARefreshClearsAnEarlierError() async {
        let state = AppStateFactory.testing(LaunchOptions(isTesting: true))
        state.errorMessage = "Old error"
        await state.refreshEverything()
        XCTAssertNil(state.errorMessage)
    }
}

final class ListSectionsTests: XCTestCase {
    /// Lists fetched before Google identified the account carry no ID.
    func testALoneAccountShowsListsWithoutAnAccountID() {
        let list = TaskList(id: "x", title: "x", selfLink: nil, updated: nil)
        let account = SignedInAccount(id: "a", email: "a@example.com", isDefault: true, needsSignIn: false)
        XCTAssertEqual(ListSections.make(taskLists: [list], accounts: [account]).map { $0.lists.map(\.id) }, [["x"]])
    }
}

final class MainLayoutTests: XCTestCase {
    func testTheSidebarNeedsAWideWindow() {
        XCTAssertTrue(MainLayout.hasRoomForSidebar(in: CGSize(width: 1180, height: 820)))
        XCTAssertFalse(MainLayout.hasRoomForSidebar(in: CGSize(width: 820, height: 1180)), "upright")
        XCTAssertFalse(MainLayout.hasRoomForSidebar(in: CGSize(width: 600, height: 500)), "too narrow")
    }
}

@MainActor
final class TaskRowsTests: XCTestCase {
    private func loadedState(list: String) async -> AppState {
        let state = AppStateFactory.testing(LaunchOptions(isTesting: true))
        await state.refreshEverything()
        await state.show(.list(list), in: state.primaryPane)
        return state
    }

    private func rows(_ state: AppState) -> TaskRows { TaskRows(state: state, pane: state.primaryPane) }

    func testSubtasksAreIndentedAndCompletedOnesComeLast() async {
        let rows = rows(await loadedState(list: "seeded-due-dates"))
        XCTAssertEqual(rows.active.prefix(4).map(\.task.id), [
            "due-parent", "due-child-today", "due-child-overdue", "due-child-completed",
        ])
        XCTAssertEqual(rows.active.prefix(5).map(\.indentLevel), [0, 1, 1, 1, 0])
        XCTAssertEqual(rows.completed.map(\.task.id), ["due-completed-root"])
    }

    func testFoldingATaskHidesOnlyItsSubtasks() async {
        let rows = rows(await loadedState(list: "seeded-due-dates"))
        XCTAssertEqual(rows.parentIDs, ["due-parent"])
        let all = rows.active.map(\.task.id)
        XCTAssertEqual(
            rows.active(folding: ["due-parent"]).map(\.task.id), all.filter { !$0.hasPrefix("due-child") }
        )
        XCTAssertEqual(rows.active(folding: []).map(\.task.id), all)
    }

    func testSearchKeepsTheParentOfAMatchingSubtask() async {
        let state = await loadedState(list: "seeded-due-dates")
        state.searchText = "overdue by two"
        XCTAssertEqual(rows(state).active.map(\.task.id), ["due-parent", "due-child-overdue"])
        XCTAssertTrue(rows(state).completed.isEmpty)
        // Another list starts without it.
        await state.show(.list("seeded-list"), in: state.primaryPane)
        XCTAssertEqual(state.searchText, "")
    }

    func testAnEmptyListSaysWhy() async {
        let state = await loadedState(list: "seeded-empty")
        XCTAssertTrue(rows(state).isEmpty)
        XCTAssertEqual(EmptyTaskList.reason(in: state, pane: state.primaryPane), .noTasks)
        state.searchText = "milk"
        XCTAssertEqual(EmptyTaskList.reason(in: state, pane: state.primaryPane), .noSearchResults)
    }

    /// "No Tasks" would be a guess for a list that never loaded.
    func testAListThatFailedToLoadIsNotCalledEmpty() async {
        let state = AppStateFactory.testing(LaunchOptions(isTesting: true, isOffline: true))
        state.taskLists.append(TaskList(id: "new", title: "New", selfLink: nil, updated: nil))
        await state.show(.list("new"), in: state.primaryPane)
        XCTAssertTrue(rows(state).isEmpty)
        XCTAssertEqual(EmptyTaskList.reason(in: state, pane: state.primaryPane), .notLoaded)
    }
}

final class RowDateLabelTests: XCTestCase {
    private let now = Date()

    private func task(days: Int, completed: Bool = false) -> TaskItem {
        let date = Calendar.current.date(byAdding: .day, value: days, to: now)!
        return TaskItem(
            id: "t", title: "t", notes: nil, status: completed ? .completed : .needsAction,
            due: DateFormatting.formatGoogleTaskDueDate(date), selfLink: nil, parent: nil, position: nil, updated: nil
        )
    }

    private func label(days: Int, completed: Bool = false) -> TaskRowDateLabel? {
        TaskRowDateLabel(row: task(days: days, completed: completed), now: now)
    }

    func testDueTones() {
        XCTAssertEqual(label(days: -1)?.text, "Yesterday")
        XCTAssertEqual(label(days: -1)?.tone, .overdue)
        XCTAssertEqual(label(days: 0)?.tone, .dueToday)
        XCTAssertEqual(label(days: 1)?.tone, .normal)
        XCTAssertEqual(label(days: -1, completed: true)?.tone, .normal, "a completed task is not overdue")
    }

    func testVoiceOverHearsBothDates() throws {
        var item = task(days: 0)
        XCTAssertEqual(TaskRowDateLabel(row: item, now: now)?.spoken, "Scheduled Today")
        item.deadlineDate = Calendar.current.date(byAdding: .day, value: 1, to: now)
        let label = try XCTUnwrap(TaskRowDateLabel(row: item, now: now))
        XCTAssertTrue(label.showsDeadline)
        XCTAssertTrue(label.spoken.hasPrefix("Scheduled: "))
        XCTAssertTrue(label.spoken.contains(", Deadline: "))
    }
}
