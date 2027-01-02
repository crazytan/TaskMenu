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
        // Showing the second list starts a load of its own.
        await waitUntil { !state.secondaryPane.isLoading }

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

    // MARK: - Refreshing many lists

    private final class Clock: @unchecked Sendable { var now = Date() }

    /// "a" to "d" are fetched first, "list3" and "list4" (the other account)
    /// after them.
    private func showingSixLists(
        _ view: FixedView, clock: Clock = Clock(), notifications: TestDueDateNotificationService = .init()
    ) async -> AppState {
        api = ServerTasksAPI(
            taskLists: ["a", "b", "c", "d"].map { Self.list($0, $0) },
            tasksByListID: ["a": [dated("in a", 0)], "b": [dated("in b", 0)]]
        )
        secondAPI = ServerTasksAPI(
            taskLists: [Self.list("list3", "Inbox"), Self.list("list4", "Plans")],
            tasksByListID: ["list3": [dated("in 3", 0)], "list4": [dated("in 4", 0)]]
        )
        provider.apis["222"] = secondAPI
        let state = makeAccountsState(notifications: notifications, currentDate: { clock.now })
        await state.loadTaskLists()
        await state.selectView(view.id)
        return state
    }

    private func fetchCount() async -> Int {
        let first = await api.fetches.count
        let second = await secondAPI.fetches.count
        return first + second
    }

    func testARefreshIsDrawnOnce() async {
        let state = await showingSixLists(.today)
        let before = state.rootTasks.map(\.title)
        XCTAssertEqual(before, ["in a", "in b", "in 3", "in 4"], "known tasks show at once")
        await api.editElsewhere("in a", in: "a", title: "changed a")
        await secondAPI.editElsewhere("in 3", in: "list3", title: "changed 3")
        await secondAPI.pauseFetch(ofList: "list4")

        let refresh = Task { await state.refreshTasks() }
        await waitUntil { state.cachedTasks(forListID: "list3")?.first?.title == "changed 3" }
        XCTAssertEqual(state.rootTasks.map(\.title), before, "not for each list")

        for _ in 0..<50 where state.rootTasks.first?.title != "changed a" {
            try? await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(state.rootTasks.first?.title, "changed a")
        XCTAssertTrue(state.primaryPane.isLoading, "a list that hangs doesn't hold back the others for long")
        await secondAPI.resume()
        await refresh.value
        XCTAssertEqual(state.rootTasks.map(\.title), ["changed a", "in b", "changed 3", "in 4"])
    }

    func testOpeningThePopoverLeavesRecentlyFetchedListsAlone() async {
        let clock = Clock()
        let state = await showingSixLists(.today, clock: clock)
        let first = await fetchCount()
        XCTAssertEqual(first, 6)

        await state.refreshForMenuPresentation()
        await state.selectView(FixedView.all.id)
        let opened = await fetchCount()
        XCTAssertEqual(opened, 6)

        await state.loadTaskLists(skippingRecent: true)
        let returned = await fetchCount()
        XCTAssertEqual(returned, 6, "coming back to the iOS app")

        await state.refreshTasks()
        let refreshed = await fetchCount()
        XCTAssertEqual(refreshed, 12, "the Refresh button asks for all of them")

        clock.now += 6 * 60
        await state.refreshForMenuPresentation()
        let later = await fetchCount()
        XCTAssertEqual(later, 18)
    }

    func testAnOfflineEditDuringARefreshStaysOnScreen() async throws {
        let state = await showingSixLists(.today)
        await api.pauseFetch(ofList: "a")
        let refresh = Task { await state.refreshTasks() }
        await waitUntil { [api] in await api!.isPaused }

        monitor.send(false)
        await state.toggleTask(try task("in 4", in: state))
        await api.resume()
        await refresh.value

        XCTAssertEqual(state.pendingEditCount, 1)
        XCTAssertFalse(rows(state).contains("in 4"))
        monitor.send(true)
        await state.waitForPendingEditSync()
        XCTAssertFalse(rows(state).contains("in 4"))
    }

    /// The lists left out because of the edit were not fetched: the
    /// connection is gone, not one list's answer.
    func testLosingTheConnectionDuringARefreshBlamesNoList() async throws {
        let state = await showingSixLists(.today)
        await api.setOffline(true)
        await secondAPI.setOffline(true)
        await api.pauseFetch(ofList: "a")
        let refresh = Task { await state.refreshTasks() }
        await waitUntil { [api] in await api!.isPaused }
        await state.toggleTask(try task("in 4", in: state))
        XCTAssertEqual(state.pendingEditCount, 1)
        await api.resume()
        await refresh.value

        XCTAssertNotEqual(state.errorMessage?.hasPrefix("Couldn’t refresh"), true, state.errorMessage ?? "")
    }

    func testAMoveOnItsWayStaysOnScreen() async throws {
        let state = await showingSixLists(.today)
        await api.pauseFetch(ofList: "a")
        let refresh = Task { await state.refreshTasks() }
        await waitUntil { [api] in await api!.isPaused }

        await secondAPI.pause(beforeWrite: 1)
        let moved = try task("in 3", in: state)
        let move = Task { await state.moveTask(moved, toList: "list4") }
        await waitUntil { [secondAPI] in await secondAPI!.isPaused }
        await api.resume()
        await refresh.value
        XCTAssertEqual(state.listID(ofTaskID: "in 3", in: state.primaryPane), "list4")

        await secondAPI.resume()
        await move.value
        XCTAssertEqual(state.listID(ofTaskID: "in 3", in: state.primaryPane), "list4")
        XCTAssertEqual(rows(state).filter { $0 == "in 3" }.count, 1)
    }

    // MARK: - Reminders

    /// A task finished on the phone since must not remind.
    func testAViewsOldCopiesGiveNoReminders() async {
        for coversEveryList in [true, false] {
            await secondAPI.setOffline(false)
            await showing(.today).waitForTaskCacheSave()
            // The next launch, without the second account.
            await secondAPI.setOffline(true)
            let service = TestDueDateNotificationService()
            let state = makeAccountsState(notifications: service)
            state.remindsAboutEveryList = coversEveryList
            XCTAssertTrue(rows(state).contains("other today"), "shown from the saved copy")

            await state.bootstrapSignedInState()
            await waitUntil { await service.syncCalls.contains { $0.list.id == "list1" } }
            state.dueDateNotificationsEnabled = false
            state.dueDateNotificationsEnabled = true
            await state.addTask(title: "New")
            await state.waitForNotificationWork()

            let lists = await Set(service.syncCalls.map(\.list.id))
            XCTAssertTrue(lists.isSuperset(of: ["list1", "list2"]))
            XCTAssertFalse(lists.contains("list3"))
            state.dueDateNotificationsEnabled = false
        }
    }

    func testATaskAddedOfflineInTodayGetsItsReminder() async throws {
        let service = TestDueDateNotificationService()
        let state = makeAccountsState(notifications: service)
        await state.loadTaskLists()
        await state.selectView(FixedView.today.id)
        monitor.send(false)

        let result = await state.addTask(title: "Added offline")

        let added = try XCTUnwrap(result)
        await waitUntil { await service.syncCalls.contains { $0.tasks.contains { $0.id == added.id } } }
        let dayAfter = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 3, to: Date()))
        let chosen = await state.addTask(title: "Later", dueDate: dayAfter)
        XCTAssertEqual(chosen?.dueDate.map { Calendar.current.isDate($0, inSameDayAs: dayAfter) }, true, "the chosen date wins")
    }

    // MARK: - Several tasks at once

    /// Everything shown is in line with Google once the queue is empty.
    private func finish(_ state: AppState) async {
        await state.waitForPendingEditSync()
        XCTAssertEqual(state.pendingEditCount, 0)
        XCTAssertTrue(state.pendingEditConflicts.isEmpty)
        for (server, lists) in [(api, ["list1", "list2"]), (secondAPI, ["list3"])] {
            for listID in lists {
                let google = await server?.serverTasks(in: listID) ?? []
                XCTAssertEqual(
                    Set(google.map { "\($0.id) \($0.isCompleted)" }),
                    Set(state.tasks(in: listID).map { "\($0.id) \($0.isCompleted)" }), listID
                )
            }
        }
    }

    func testSeveralTasksOfAViewAreCompletedInTheirOwnLists() async throws {
        let state = await showing(.today)
        await state.setTasksCompleted(true, state.rootTasks)
        XCTAssertEqual(rows(state), [])
        await finish(state)
        let first = await api.writes, second = await secondAPI.writes
        XCTAssertEqual(first, ["update late late completed", "update child child completed", "update today today completed"])
        XCTAssertEqual(second, ["update other today other today completed"])
    }

    /// Scheduled shows neither the parent nor its undated subtask.
    func testASubtaskTheViewHidesIsCompletedAndDeletedWithItsParent() async throws {
        await api.changeElsewhere("parent", in: "list2") { $0.dueDate = Date() }
        var state = await showing(.scheduled)
        await state.setTasksCompleted(true, [try task("parent", in: state), try task("late", in: state)])
        XCTAssertEqual(state.tasks(in: "list2").filter(\.isCompleted).map(\.id).sorted(), ["child", "late", "parent", "plain child"])
        await finish(state)

        await state.selectView(FixedView.completed.id)
        await state.deleteTasks([try task("parent", in: state), try task("done", in: state)])
        await finish(state)
        XCTAssertEqual(state.tasks(in: "list2").map(\.id), ["late"])
        XCTAssertEqual(state.tasks(in: "list1").map(\.id).sorted(), ["today", "undated"])
        state = await showing(.all)
        XCTAssertFalse(state.tasks.contains { $0.id == "parent" })
    }

    func testSeveralTasksOfAViewAreDeletedFromEveryAccount() async throws {
        let state = await showing(.today)
        await state.deleteTasks(state.rootTasks)
        XCTAssertEqual(rows(state), [])
        await finish(state)
        let left = await secondAPI.serverTasks(in: "list3").map(\.id)
        XCTAssertEqual(left, ["later"])
    }

    func testSeveralTasksMoveOnlyWithinOneAccount() async throws {
        let state = await showing(.today)
        let pane = state.primaryPane
        let late = try task("late", in: state), today = try task("today", in: state)
        let child = try task("child", in: state), other = try task("other today", in: state)
        XCTAssertEqual(state.moveDestinationLists(for: [late, today, child], in: pane).map(\.id), ["list1", "list2"])
        XCTAssertEqual(state.moveDestinationLists(for: [late, child], in: pane).map(\.id), ["list1"])
        XCTAssertEqual(state.moveDestinationLists(for: [late, other], in: pane).map(\.id), [], "two accounts")
        XCTAssertEqual(state.moveDestinationLists(for: [child], in: pane).map(\.id), [], "subtasks stay")

        await state.moveTasks([late, today, child, other], toList: "list1")
        await finish(state)
        let writes = await api.writes, others = await secondAPI.writes
        XCTAssertEqual(writes, ["move late to list1"])
        XCTAssertEqual(others, [])
    }

    func testSeveralTasksOfAViewWaitOffline() async throws {
        let state = await showing(.today)
        await api.setOffline(true)
        await secondAPI.setOffline(true)
        monitor.send(false)
        await state.setTasksCompleted(true, [try task("late", in: state), try task("other today", in: state)])
        await state.deleteTasks([try task("today", in: state)])
        await secondAPI.setOffline(false)
        await goOnline(state)
        await finish(state)
    }

    // MARK: - The check while the popover is open

    func testAViewsListsAreCheckedEveryFiveMinutes() async throws {
        let clock = TestClock()
        let state = makeAccountsState(currentDate: { clock.now })
        await state.loadTaskLists()
        await state.selectView(FixedView.today.id)
        await waitUntil { !state.isLoading }
        await secondAPI.changeElsewhere("other today", in: "list3") { $0.isCompleted = true }
        func count() async -> Int { await api.fetches.count + (await secondAPI.fetches.count) }
        let before = await count()

        for _ in 0..<4 {
            clock.now += 60
            await state.refreshShownQuietly()
        }
        let recent = await count()
        XCTAssertEqual(recent, before, "each list was fetched in the last five minutes")

        clock.now += 70
        await state.refreshShownQuietly()
        let after = await count()
        XCTAssertEqual(after, before + 3, "each list once")
        XCTAssertEqual(rows(state), ["late", "today", "child"], "the change elsewhere shows")
        await state.refreshShownQuietly()
        let again = await count()
        XCTAssertEqual(again, after)
    }
}

private final class TestClock: @unchecked Sendable {
    var now = Date()
}
