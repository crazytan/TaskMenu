import XCTest
@testable import TaskMenu

/// Today, Scheduled, All and Completed in `AppState`, across two accounts:
/// "111" has Inbox (list1) and Work (list2), "222" has Inbox (list3).
@MainActor
final class AppStateFixedViewsTests: SeveralAccountsTestCase {
    override func setUp() async throws {
        try await super.setUp()
        api = ServerTasksAPI(
            taskLists: [Self.list("list1", "Inbox"), Self.list("list2", "Work")],
            tasksByListID: [
                "list1": [dated("today", 0), dated("undated"), dated("done", isCompleted: true)],
                "list2": [
                    dated("late", -3), dated("parent", position: 1), dated("child", 0, parent: "parent"),
                    dated("plain child", parent: "parent", position: 1)
                ]
            ]
        )
        secondAPI = ServerTasksAPI(
            taskLists: [Self.list("list3", "Inbox")],
            tasksByListID: ["list3": [dated("other today", 0), dated("later", 4, position: 1)]]
        )
        provider.apis["222"] = secondAPI
    }

    private func dated(
        _ id: String, _ days: Int? = nil, parent: String? = nil, position: Int = 0, isCompleted: Bool = false
    ) -> TaskItem {
        var task = Self.task(id, id, parent: parent, position: position)
        task.dueDate = days.flatMap { Calendar.current.date(byAdding: .day, value: $0, to: Date()) }
        task.isCompleted = isCompleted
        return task
    }

    private func showing(_ view: FixedView) async -> AppState {
        let state = await makeLoadedState()
        await state.selectView(view.id)
        return state
    }

    private func rows(_ state: AppState) -> [String] { state.rootTasks.map(\.id) }

    private func task(_ id: String, in state: AppState) throws -> TaskItem {
        try XCTUnwrap(state.tasks.first { $0.id == id })
    }

    // MARK: - What they show

    func testTodayMergesEveryAccountOverdueFirst() async {
        let state = await showing(.today)

        XCTAssertEqual(rows(state), ["late", "today", "child", "other today"])
        XCTAssertEqual(state.paneTitle(state.primaryPane), "Today")
        XCTAssertNil(state.selectedListId)
        XCTAssertEqual(state.openTaskCount(of: FixedView.today.view), 4)
        XCTAssertEqual(state.pendingTaskCount(for: .dueToday), 4, "the same as the menu bar count")
    }

    func testScheduledAllAndCompleted() async {
        let state = await showing(.scheduled)
        XCTAssertEqual(rows(state), ["late", "today", "child", "other today", "later"])

        await state.selectView(FixedView.all.id)
        XCTAssertEqual(rows(state).count, 6)
        XCTAssertEqual(rows(state).suffix(2), ["other today", "later"], "by list, in the picker's order")
        XCTAssertEqual(state.subtasks(of: "parent").map(\.id), ["child", "plain child"])
        XCTAssertEqual(state.openTaskCount(of: FixedView.all.view), 8)

        await state.selectView(FixedView.completed.id)
        XCTAssertEqual(rows(state), ["done"])
    }

    func testRowsNameTheAccountOnlyForASharedListName() async throws {
        let state = await showing(.today)

        XCTAssertEqual(state.listTag(for: try task("late", in: state), in: state.primaryPane), "Work")
        XCTAssertEqual(
            state.listTag(for: try task("other today", in: state), in: state.primaryPane), "Inbox · second@example.com"
        )
        XCTAssertEqual(state.listHeading(forListID: "list2"), "Work · first@example.com")
    }

    func testSearchingAViewLooksInEveryList() async {
        let state = await showing(.scheduled)
        state.searchText = "today"

        XCTAssertEqual(state.searchFilteredRootTasks(in: state.primaryPane).map(\.id), ["today", "other today"])
        XCTAssertEqual(state.searchMatchCount(in: state.primaryPane), 2)
    }

    // MARK: - Changes

    func testCompletingChangesTheTasksOwnListAndLeavesToday() async throws {
        let state = await showing(.today)

        await state.toggleTask(try task("other today", in: state))

        XCTAssertEqual(rows(state), ["late", "today", "child"])
        XCTAssertEqual(state.tasks(in: "list3").first { $0.id == "other today" }?.isCompleted, true)
        let first = await api.writes
        let second = await secondAPI.writes
        XCTAssertEqual(first, [])
        XCTAssertEqual(second.count, 1)
    }

    func testCompletingAParentAlsoCompletesSubtasksTheViewHides() async throws {
        await api.changeElsewhere("parent", in: "list2") { $0.dueDate = Date() }
        let state = await showing(.today)

        await state.toggleTask(try task("parent", in: state))

        let done = state.tasks(in: "list2").filter(\.isCompleted).map(\.id)
        XCTAssertEqual(Set(done), ["parent", "child", "plain child"])
        XCTAssertFalse(rows(state).contains("child"))
    }

    func testUntickingInCompletedReopensTheTask() async throws {
        let state = await showing(.completed)

        await state.toggleTask(try task("done", in: state))

        XCTAssertEqual(rows(state), [])
        XCTAssertEqual(state.tasks(in: "list1").first { $0.id == "done" }?.isCompleted, false)
    }

    func testEditingAndDeleting() async throws {
        let state = await showing(.today)
        var edited = try task("other today", in: state)
        edited.title = "Renamed"

        let outcome = await state.updateTask(edited)
        await state.deleteTask(try task("late", in: state))

        XCTAssertEqual(outcome, .saved)
        XCTAssertEqual(state.tasks(in: "list3").first?.title, "Renamed")
        XCTAssertFalse(state.tasks(in: "list2").contains { $0.id == "late" })
        XCTAssertEqual(state.rootTasks.map(\.title), ["today", "child", "Renamed"])
    }

    func testMovingATaskGoesToAnotherListOfItsAccount() async throws {
        let state = await showing(.today)
        let late = try task("late", in: state)
        XCTAssertEqual(state.moveDestinationLists(for: late, in: state.primaryPane).map(\.id), ["list1"])

        await state.moveTask(late, toList: "list1")

        XCTAssertEqual(state.listID(ofTaskID: "late", in: state.primaryPane), "list1")
        XCTAssertFalse(state.canReorderTasks(in: state.primaryPane))
    }

    func testNewTasksGetTodaysDateInTheDefaultAccountsDefaultList() async throws {
        let state = await showing(.today)
        state.setDefaultAccount("222")

        let added = await state.addTask(title: "New")

        XCTAssertEqual(state.addTargetList(in: state.primaryPane)?.id, "list3")
        XCTAssertTrue(Calendar.current.isDateInToday(try XCTUnwrap(added?.dueDate)))
        XCTAssertTrue(state.rootTasks.contains { $0.title == "New" })

        await state.selectView(FixedView.all.id)
        let undated = await state.addTask(title: "Whenever")
        XCTAssertNotNil(undated)
        XCTAssertNil(undated?.due)

        await state.selectView(FixedView.completed.id)
        let refused = await state.addTask(title: "Nowhere")
        XCTAssertNil(refused)
    }

    func testChangesMadeOfflineReachTheRightAccounts() async throws {
        let state = await showing(.today)
        await api.setOffline(true)
        await secondAPI.setOffline(true)
        monitor.send(false)

        await state.addTask(title: "Offline")
        await state.toggleTask(try task("other today", in: state))
        XCTAssertEqual(state.rootTasks.map(\.title), ["late", "Offline", "today", "child"])

        await secondAPI.setOffline(false)
        await goOnline(state)

        let created = await api.serverTasks(in: "list1").first { $0.title == "Offline" }
        XCTAssertTrue(Calendar.current.isDateInToday(try XCTUnwrap(created?.dueDate)))
        let completed = await secondAPI.serverTasks(in: "list3").first { $0.id == "other today" }
        XCTAssertEqual(completed?.isCompleted, true)
        XCTAssertEqual(rows(state).count, 4)
    }

    // MARK: - Loading and launching

    func testARefreshFetchesEveryList() async {
        let state = await showing(.today)
        await secondAPI.editElsewhere("other today", in: "list3", title: "Changed there")

        await state.refreshTasks()

        XCTAssertTrue(state.rootTasks.contains { $0.title == "Changed there" })
        XCTAssertFalse(state.isLoading)
        XCTAssertFalse(state.primaryPane.isLoading)
    }

    func testOneUnreachableAccountIsNamedAndTheOtherStillRefreshes() async throws {
        let state = await showing(.today)
        await secondAPI.setOffline(true)
        await api.editElsewhere("today", in: "list1", title: "Changed there")

        await state.refreshTasks()

        XCTAssertTrue(state.rootTasks.contains { $0.title == "Changed there" })
        XCTAssertTrue(state.rootTasks.contains { $0.id == "other today" }, "as last known")
        XCTAssertEqual(state.errorMessage?.contains("second@example.com"), true)
    }

    func testAnAccountThatHasToSignInAgainLeavesTheView() async {
        let state = await showing(.today)

        await expireSecondAccount(state)

        XCTAssertEqual(rows(state), ["late", "today", "child"])
        XCTAssertEqual(state.fixedView(in: state.primaryPane), .today)
    }

    func testRemovingAnAccountTakesItsTasksOutOfTheView() async {
        let state = await showing(.today)

        await state.removeAccount("222")

        XCTAssertEqual(rows(state), ["late", "today", "child"])
        XCTAssertEqual(state.fixedView(in: state.primaryPane), .today)
        XCTAssertEqual(state.addTargetList(in: state.primaryPane)?.id, "list1")
        XCTAssertNil(state.primaryPane.viewListIDByTaskID["other today"])
    }

    /// The removed account's list is in the second group fetched, so it is
    /// asked for only after the account has gone.
    func testRemovingAnAccountDuringARefreshRefreshesTheRest() async {
        api = ServerTasksAPI(
            taskLists: ["a", "b", "c", "d"].map { Self.list($0, $0) },
            tasksByListID: ["a": [dated("today", 0)], "b": [dated("late", -3)]]
        )
        let state = await showing(.today)
        XCTAssertEqual(rows(state), ["late", "today", "other today"])
        await api.editElsewhere("late", in: "b", title: "Changed there")
        await api.pauseFetch(ofList: "a")
        let refresh = Task { await state.refreshTasks() }
        await waitUntil { await self.api.isPaused }

        await state.removeAccount("222")
        await api.resume()
        await refresh.value
        await waitUntil { !state.isLoading && state.rootTasks.first?.title == "Changed there" }

        XCTAssertEqual(state.rootTasks.map(\.title), ["Changed there", "today"])
        XCTAssertEqual(state.tasks(in: "list3"), [])
        XCTAssertFalse(state.primaryPane.isLoading)
        XCTAssertNil(state.errorMessage)
    }

    func testANewListTakesTheViewsPlace() async throws {
        let state = await showing(.today)

        let created = await state.createTaskList(title: "Ideas", accountID: "222")

        let list = try XCTUnwrap(created)
        XCTAssertNil(state.primaryPane.selectedViewID)
        XCTAssertEqual(state.selectedListId, list.id)
        XCTAssertEqual(state.tasks, [])
        XCTAssertEqual(userDefaults.string(forKey: Constants.UserDefaults.primarySelectedListIdKey), list.id)
    }

    func testANewListMadeOfflineTakesTheViewsPlaceAndIsThenInTheViews() async throws {
        let state = await showing(.today)
        await api.setOffline(true)
        await secondAPI.setOffline(true)
        monitor.send(false)
        await state.createTaskList(title: "Ideas", accountID: "222")
        XCTAssertNil(state.primaryPane.selectedViewID)
        await state.addTask(title: "Sketch")
        await state.selectView(FixedView.all.id)
        XCTAssertTrue(state.rootTasks.contains { $0.title == "Sketch" })

        await api.setOffline(false)
        await secondAPI.setOffline(false)
        await goOnline(state)

        let sketch = try XCTUnwrap(state.rootTasks.first { $0.title == "Sketch" })
        let listID = try XCTUnwrap(state.listID(ofTaskID: sketch.id, in: state.primaryPane))
        XCTAssertEqual(state.listHeading(forListID: listID), "Ideas · second@example.com")
        let sent = await secondAPI.serverTasks(in: listID).map(\.title)
        XCTAssertEqual(sent, ["Sketch"])
        XCTAssertEqual(state.fixedView(in: state.primaryPane), .all)
    }

    func testTheViewReopensAtTheNextLaunch() async {
        _ = await showing(.scheduled)

        let next = await makeLoadedState()

        XCTAssertEqual(next.fixedView(in: next.primaryPane), .scheduled)
        XCTAssertEqual(rows(next).count, 5)
    }

    func testAViewThisVersionDoesNotHaveGivesWayToAList() async {
        userDefaults.set("view:\(UUID().uuidString)", forKey: Constants.UserDefaults.primarySelectedListIdKey)

        let state = await makeLoadedState()

        XCTAssertNil(state.primaryPane.selectedViewID)
        XCTAssertEqual(state.selectedListId, "list1")
    }

    func testTheWidgetKeepsTheListShownBefore() async {
        let publisher = RecordingTaskWidgetSnapshotPublisher()
        widgetPublisher = publisher
        let state = await makeLoadedState()
        await state.selectList("list2")
        await state.selectView(FixedView.today.id)

        await state.loadTaskLists()

        let defaultListIDs: [String?] = publisher.calls.compactMap { call in
            if case let .catalog(_, _, defaultListID) = call { .some(defaultListID) } else { nil }
        }
        XCTAssertEqual(defaultListIDs.last, "list2")
    }

    func testBesideAViewTheOtherPaneKeepsItsList() async throws {
        let state = await makeLoadedState()
        state.sideBySideListsEnabled = true
        await state.selectList("list3", in: state.secondaryPane)
        await state.selectView(FixedView.today.id)

        await state.toggleTask(try task("other today", in: state))

        XCTAssertEqual(state.secondaryPane.tasks.first { $0.id == "other today" }?.isCompleted, true)
        XCTAssertFalse(rows(state).contains("other today"))
    }

    func testThePickersCountsFetchListsNotLoadedYet() async {
        let state = await makeLoadedState()
        XCTAssertNil(state.openTaskCount(of: FixedView.today.view))

        await state.refreshPickerCounts()

        XCTAssertEqual(state.openTaskCount(of: FixedView.today.view), 4)
        XCTAssertEqual(state.openTaskCount(of: FixedView.scheduled.view), 5)
        XCTAssertEqual(state.selectedListId, "list1")
    }

    func testSigningOutLeavesTheView() async {
        let state = await showing(.today)

        state.signOut()

        XCTAssertNil(state.primaryPane.selectedViewID)
        XCTAssertEqual(state.tasks, [])
        XCTAssertNil(userDefaults.string(forKey: Constants.UserDefaults.primarySelectedListIdKey))
    }
}
