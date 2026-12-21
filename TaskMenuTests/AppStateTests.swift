import XCTest
import AuthenticationServices
@testable import TaskMenu

@MainActor
final class AppStateTests: XCTestCase {
    private var keychain: InMemoryKeychainService!
    private var userDefaults: UserDefaults!
    private var userDefaultsSuiteName: String!
    private var dueDateNotificationService: TestDueDateNotificationService!

    override func setUp() async throws {
        MockURLProtocol.reset()
        keychain = InMemoryKeychainService()
        userDefaultsSuiteName = "dev.crazytan.TaskMenu.tests.appstate.\(UUID().uuidString)"
        userDefaults = UserDefaults(suiteName: userDefaultsSuiteName)
        userDefaults.removePersistentDomain(forName: userDefaultsSuiteName)
        dueDateNotificationService = TestDueDateNotificationService()
    }

    override func tearDown() async throws {
        MockURLProtocol.reset()
        try? keychain.deleteAll()
        if let userDefaultsSuiteName {
            userDefaults.removePersistentDomain(forName: userDefaultsSuiteName)
        }
        userDefaults = nil
        userDefaultsSuiteName = nil
        dueDateNotificationService = nil
    }

    private func makeState(
        authService: GoogleAuthService,
        dueDateNotificationService: TestDueDateNotificationService? = nil
    ) -> AppState {
        AppState(
            authService: authService,
            userDefaults: userDefaults,
            dueDateNotificationService: dueDateNotificationService ?? self.dueDateNotificationService
        )
    }

    private func makeTask(
        id: String,
        title: String = "Task",
        parent: String? = nil,
        status: TaskItem.TaskStatus = .needsAction,
        position: String? = nil,
        dueInDays: Int? = nil,
        updatedHoursAgo: Double? = nil
    ) -> TaskItem {
        TaskItem(
            id: id,
            title: title,
            notes: nil,
            status: status,
            due: dueInDays.map { days in
                let date = Calendar.current.date(byAdding: .day, value: days, to: Date()) ?? Date()
                return DateFormatting.formatGoogleTaskDueDate(date)
            },
            selfLink: nil,
            parent: parent,
            position: position,
            updated: updatedHoursAgo.map { hours in
                DateFormatting.formatRFC3339Timestamp(Date().addingTimeInterval(-hours * 3600))
            }
        )
    }

    // MARK: - Initial State

    func testInitialStateWhenNotSignedIn() {
        let authService = GoogleAuthService(keychain: keychain)
        let state = makeState(authService: authService)

        XCTAssertFalse(state.isSignedIn)
        XCTAssertFalse(state.isLoading)
        XCTAssertNil(state.errorMessage)
        XCTAssertTrue(state.taskLists.isEmpty)
        XCTAssertTrue(state.tasks.isEmpty)
        XCTAssertNil(state.selectedListId)
        XCTAssertTrue(state.dueDateNotificationsEnabled)
    }

    func testInitialStateReflectsSignedInStatus() throws {
        try keychain.save(key: Constants.Keychain.refreshTokenKey, string: "some-refresh-token")
        let authService = GoogleAuthService(keychain: keychain)
        let state = makeState(authService: authService)

        XCTAssertTrue(state.isSignedIn)
    }

    func testInitialStateReflectsStoredGoogleAccountProfile() throws {
        try keychain.save(key: Constants.Keychain.refreshTokenKey, string: "some-refresh-token")
        try keychain.save(
            key: Constants.Keychain.accountProfileKey,
            data: JSONEncoder().encode(GoogleAccountProfile(email: "tan@example.com"))
        )

        let authService = GoogleAuthService(keychain: keychain)
        let state = makeState(authService: authService)

        XCTAssertEqual(state.googleAccountProfile?.displayEmail, "tan@example.com")
        XCTAssertEqual(state.googleAccountProfile?.email, "tan@example.com")
    }

    func testInitialTaskLoadingShowsForSignedInEmptyState() throws {
        try keychain.save(key: Constants.Keychain.refreshTokenKey, string: "some-refresh-token")
        let authService = GoogleAuthService(keychain: keychain)
        let state = makeState(authService: authService)

        XCTAssertTrue(state.isShowingInitialTaskLoad)

        state.hasCompletedInitialTaskLoad = true

        XCTAssertFalse(state.isShowingInitialTaskLoad)
    }

    func testInitialTaskLoadingDoesNotShowWhenSignedOut() {
        let authService = GoogleAuthService(keychain: keychain)
        let state = makeState(authService: authService)

        XCTAssertFalse(state.isShowingInitialTaskLoad)
    }

    func testInitialStateUsesStoredDueDateNotificationPreference() {
        userDefaults.set(false, forKey: Constants.UserDefaults.dueDateNotificationsEnabledKey)
        let authService = GoogleAuthService(keychain: keychain)
        let state = makeState(authService: authService)

        XCTAssertFalse(state.dueDateNotificationsEnabled)
    }

    func testInitialSortOrderDefaultsToMyOrder() {
        let state = makeState(authService: GoogleAuthService(keychain: keychain))

        XCTAssertEqual(state.taskSortOrder, .myOrder)
        XCTAssertTrue(state.canReorderTasks)
    }

    func testInitialStateUsesStoredSortOrder() {
        userDefaults.set("dueDate", forKey: Constants.UserDefaults.taskSortOrderKey)
        let state = makeState(authService: GoogleAuthService(keychain: keychain))

        XCTAssertEqual(state.taskSortOrder, .dueDate)
        XCTAssertFalse(state.canReorderTasks)
    }

    func testInitialStateIgnoresUnknownStoredSortOrder() {
        userDefaults.set("bogus", forKey: Constants.UserDefaults.taskSortOrderKey)
        let state = makeState(authService: GoogleAuthService(keychain: keychain))

        XCTAssertEqual(state.taskSortOrder, .myOrder)
    }

    func testChangingSortOrderPersistsPreference() {
        let state = makeState(authService: GoogleAuthService(keychain: keychain))

        state.taskSortOrder = .dueDate
        XCTAssertEqual(userDefaults.string(forKey: Constants.UserDefaults.taskSortOrderKey), "dueDate")

        state.taskSortOrder = .myOrder
        XCTAssertEqual(userDefaults.string(forKey: Constants.UserDefaults.taskSortOrderKey), "myOrder")
    }

    func testSignOutKeepsSortOrder() throws {
        try keychain.save(key: Constants.Keychain.refreshTokenKey, string: "token")
        let state = makeState(authService: GoogleAuthService(keychain: keychain))
        state.taskSortOrder = .dueDate

        state.signOut()

        XCTAssertFalse(state.isSignedIn)
        XCTAssertEqual(state.taskSortOrder, .dueDate)
        XCTAssertEqual(userDefaults.string(forKey: Constants.UserDefaults.taskSortOrderKey), "dueDate")
    }

    func testInitialSortIsNotReversed() {
        let state = makeState(authService: GoogleAuthService(keychain: keychain))

        XCTAssertFalse(state.isTaskSortReversed)
    }

    func testInitialStateUsesStoredSortReversal() {
        userDefaults.set(true, forKey: Constants.UserDefaults.taskSortReversedKey)
        let state = makeState(authService: GoogleAuthService(keychain: keychain))

        XCTAssertTrue(state.isTaskSortReversed)
    }

    func testChangingSortReversalPersistsPreference() {
        let state = makeState(authService: GoogleAuthService(keychain: keychain))

        state.isTaskSortReversed = true
        XCTAssertEqual(userDefaults.object(forKey: Constants.UserDefaults.taskSortReversedKey) as? Bool, true)

        state.isTaskSortReversed = false
        XCTAssertEqual(userDefaults.object(forKey: Constants.UserDefaults.taskSortReversedKey) as? Bool, false)
    }

    func testStoredLastModifiedSortOrderIsRestored() {
        userDefaults.set("lastModified", forKey: Constants.UserDefaults.taskSortOrderKey)
        let state = makeState(authService: GoogleAuthService(keychain: keychain))

        XCTAssertEqual(state.taskSortOrder, .lastModified)
        XCTAssertFalse(state.canReorderTasks)
    }

    /// A reversed My order still shows Google's positions, bottom to top, so
    /// drops and Move commands map back to a position; other sorts do not.
    func testReversedMyOrderKeepsReordering() {
        let state = makeState(authService: GoogleAuthService(keychain: keychain))

        state.isTaskSortReversed = true
        XCTAssertEqual(state.taskSortOrder, .myOrder)
        XCTAssertTrue(state.canReorderTasks)

        state.taskSortOrder = .dueDate
        XCTAssertFalse(state.canReorderTasks)
    }

    func testSignOutKeepsSortReversal() throws {
        try keychain.save(key: Constants.Keychain.refreshTokenKey, string: "token")
        let state = makeState(authService: GoogleAuthService(keychain: keychain))
        state.isTaskSortReversed = true

        state.signOut()

        XCTAssertTrue(state.isTaskSortReversed)
        XCTAssertEqual(userDefaults.object(forKey: Constants.UserDefaults.taskSortReversedKey) as? Bool, true)
    }

    // MARK: - Menu-bar counter preference

    func testInitialStateDefaultsMenuBarCounterToOff() {
        let state = makeState(authService: GoogleAuthService(keychain: keychain))

        XCTAssertEqual(state.menuBarCounterMode, .off)
        XCTAssertEqual(state.menuBarPendingCount, 0)
        XCTAssertFalse(state.isMenuBarCountRefreshLoopRunning)
    }

    func testInitialStateUsesStoredMenuBarCounterMode() {
        userDefaults.set("dueToday", forKey: Constants.UserDefaults.menuBarCounterModeKey)
        let state = makeState(authService: GoogleAuthService(keychain: keychain))

        XCTAssertEqual(state.menuBarCounterMode, .dueToday)
    }

    func testInitialStateIgnoresUnknownStoredMenuBarCounterMode() {
        userDefaults.set("bogus", forKey: Constants.UserDefaults.menuBarCounterModeKey)
        let state = makeState(authService: GoogleAuthService(keychain: keychain))

        XCTAssertEqual(state.menuBarCounterMode, .off)
    }

    func testChangingMenuBarCounterModePersistsRawValue() {
        let state = makeState(authService: GoogleAuthService(keychain: keychain))

        state.menuBarCounterMode = .openTasks
        XCTAssertEqual(userDefaults.string(forKey: Constants.UserDefaults.menuBarCounterModeKey), "openTasks")

        state.menuBarCounterMode = .off
        XCTAssertEqual(userDefaults.string(forKey: Constants.UserDefaults.menuBarCounterModeKey), "off")
    }

    func testMenuBarPendingCountIsZeroWhenSignedOut() {
        let state = makeState(authService: GoogleAuthService(keychain: keychain))
        state.menuBarCounterMode = .openTasks
        XCTAssertFalse(state.isSignedIn)
        state.selectedListId = "l1"
        state.tasks = [makeTask(id: "open")]

        XCTAssertEqual(state.menuBarPendingCount, 0)
        // Signed out, so enabling the counter must not start the loop either.
        XCTAssertFalse(state.isMenuBarCountRefreshLoopRunning)
    }

    func testMenuBarPendingCountIsZeroWhenOff() throws {
        try keychain.save(key: Constants.Keychain.refreshTokenKey, string: "token")
        let state = makeState(authService: GoogleAuthService(keychain: keychain))
        XCTAssertTrue(state.isSignedIn)
        state.selectedListId = "l1"
        state.tasks = [makeTask(id: "open"), makeTask(id: "open-2")]

        XCTAssertEqual(state.menuBarCounterMode, .off)
        XCTAssertEqual(state.menuBarPendingCount, 0)
    }

    func testMenuBarPendingCountReadsLiveTasksForSelectedList() throws {
        try keychain.save(key: Constants.Keychain.refreshTokenKey, string: "token")
        let state = makeState(authService: GoogleAuthService(keychain: keychain))
        state.selectedListId = "l1"
        state.tasks = [
            makeTask(id: "open"),
            makeTask(id: "child", parent: "open"),
            makeTask(id: "done", status: .completed)
        ]
        state.menuBarCounterMode = .openTasks
        defer { state.menuBarCounterMode = .off }

        XCTAssertEqual(state.menuBarPendingCount, 2)

        state.tasks[0].isCompleted = true
        XCTAssertEqual(state.menuBarPendingCount, 1)
    }

    func testMenuBarPendingCountDueTodayIncludesOverdue() throws {
        try keychain.save(key: Constants.Keychain.refreshTokenKey, string: "token")
        let state = makeState(authService: GoogleAuthService(keychain: keychain))
        state.selectedListId = "l1"
        state.tasks = [
            makeTask(id: "today", dueInDays: 0),
            makeTask(id: "overdue", dueInDays: -2),
            makeTask(id: "tomorrow", dueInDays: 1),
            makeTask(id: "undated")
        ]
        state.menuBarCounterMode = .dueToday
        defer { state.menuBarCounterMode = .off }

        XCTAssertEqual(state.menuBarPendingCount, 2)
    }

    func testPendingTaskCountForModeIgnoresCurrentMode() throws {
        try keychain.save(key: Constants.Keychain.refreshTokenKey, string: "token")
        let state = makeState(authService: GoogleAuthService(keychain: keychain))
        state.selectedListId = "l1"
        state.tasks = [makeTask(id: "open"), makeTask(id: "today", dueInDays: 0)]

        XCTAssertEqual(state.menuBarCounterMode, .off)
        XCTAssertEqual(state.menuBarPendingCount, 0)
        XCTAssertEqual(state.pendingTaskCount(for: .openTasks), 2)
        XCTAssertEqual(state.pendingTaskCount(for: .dueToday), 1)
        XCTAssertEqual(state.pendingTaskCount(for: .off), 0)
    }

    func testSignOutZeroesMenuBarPendingCountAndStopsTheLoop() throws {
        try keychain.save(key: Constants.Keychain.refreshTokenKey, string: "token")
        let state = makeState(authService: GoogleAuthService(keychain: keychain))
        state.taskLists = [TaskList(id: "l1", title: "Work", selfLink: nil, updated: nil)]
        state.selectedListId = "l1"
        state.tasks = [makeTask(id: "open")]
        state.menuBarCounterMode = .openTasks
        XCTAssertEqual(state.menuBarPendingCount, 1)
        XCTAssertTrue(state.isMenuBarCountRefreshLoopRunning)

        state.signOut()

        XCTAssertEqual(state.menuBarPendingCount, 0)
        XCTAssertFalse(state.isMenuBarCountRefreshLoopRunning)
        // The preference itself survives sign-out like the other preferences.
        XCTAssertEqual(state.menuBarCounterMode, .openTasks)
        state.menuBarCounterMode = .off
    }

    func testSignInFailureShowsErrorAndStopsLoading() async {
        let webAuthenticator = AppStateFailingWebAuthenticator(
            error: GoogleAuthError.tokenExchangeFailed("invalid_client: Unauthorized")
        )
        let authService = GoogleAuthService(keychain: keychain, webAuthenticator: webAuthenticator)
        let state = makeState(authService: authService)

        state.signIn()

        await waitUntil {
            state.errorMessage != nil && !state.isLoading
        }

        XCTAssertFalse(state.isSignedIn)
        XCTAssertFalse(state.isLoading)
        XCTAssertTrue(state.errorMessage?.contains("invalid_client") == true)
    }

    func testChangingDueDateNotificationsPersistsPreferenceAndRemovesNotificationsWhenDisabled() async {
        let authService = GoogleAuthService(keychain: keychain)
        let notificationService = TestDueDateNotificationService()
        let state = makeState(
            authService: authService,
            dueDateNotificationService: notificationService
        )

        state.dueDateNotificationsEnabled = false
        await waitUntil {
            await notificationService.removeAllCallCount == 1
        }

        XCTAssertEqual(
            userDefaults.object(forKey: Constants.UserDefaults.dueDateNotificationsEnabledKey) as? Bool,
            false
        )
        let removeAllCallCount = await notificationService.removeAllCallCount
        XCTAssertEqual(removeAllCallCount, 1)
    }

    // MARK: - Version Display

    func testVersionDisplayIncludesBuildCommit() {
        let state = AppState(
            authService: GoogleAuthService(keychain: keychain),
            userDefaults: userDefaults,
            dueDateNotificationService: dueDateNotificationService,
            currentAppVersion: "1.3.0",
            currentBuildCommit: "a1b2c3d"
        )

        XCTAssertEqual(state.currentBuildCommit, "a1b2c3d")
        XCTAssertEqual(state.currentAppVersionDisplay, "1.3.0 (a1b2c3d)")
        XCTAssertEqual(state.currentAppVersion, "1.3.0")
    }

    func testVersionDisplayTrimsWhitespaceFromBuildCommit() {
        let state = AppState(
            authService: GoogleAuthService(keychain: keychain),
            userDefaults: userDefaults,
            dueDateNotificationService: dueDateNotificationService,
            currentAppVersion: "1.3.0",
            currentBuildCommit: " a1b2c3d\n"
        )

        XCTAssertEqual(state.currentAppVersionDisplay, "1.3.0 (a1b2c3d)")
    }

    func testVersionDisplayFallsBackToDevWhenBuildCommitMissing() {
        for commit in [nil, "", "   "] as [String?] {
            let state = AppState(
                authService: GoogleAuthService(keychain: keychain),
                userDefaults: userDefaults,
                dueDateNotificationService: dueDateNotificationService,
                currentAppVersion: "1.3.0",
                currentBuildCommit: commit
            )

            XCTAssertNil(state.currentBuildCommit)
            XCTAssertEqual(state.currentAppVersionDisplay, "1.3.0 (dev)")
        }
    }

    // MARK: - selectedList

    func testSelectedListReturnsNilWhenNoListSelected() {
        let authService = GoogleAuthService(keychain: keychain)
        let state = makeState(authService: authService)
        XCTAssertNil(state.selectedList)
    }

    func testSelectedListReturnsMatchingList() {
        let authService = GoogleAuthService(keychain: keychain)
        let state = makeState(authService: authService)

        state.taskLists = [
            TaskList(id: "list1", title: "Work", selfLink: nil, updated: nil),
            TaskList(id: "list2", title: "Personal", selfLink: nil, updated: nil),
        ]
        state.selectedListId = "list2"

        XCTAssertEqual(state.selectedList?.id, "list2")
        XCTAssertEqual(state.selectedList?.title, "Personal")
    }

    func testSelectedListReturnsNilForNonexistentId() {
        let authService = GoogleAuthService(keychain: keychain)
        let state = makeState(authService: authService)

        state.taskLists = [
            TaskList(id: "list1", title: "Work", selfLink: nil, updated: nil),
        ]
        state.selectedListId = "nonexistent"

        XCTAssertNil(state.selectedList)
    }

    // MARK: - Task Ordering

    func testRootTasksUseGooglePositionOrder() {
        let authService = GoogleAuthService(keychain: keychain)
        let state = makeState(authService: authService)
        state.tasks = [
            makeTask(id: "third", position: "00000003"),
            makeTask(id: "first", position: "00000001"),
            makeTask(id: "child", parent: "first", position: "00000000"),
            makeTask(id: "second", position: "00000002"),
        ]

        XCTAssertEqual(state.rootTasks.map(\.id), ["first", "second", "third"])
    }

    func testSubtasksUseGooglePositionOrder() {
        let authService = GoogleAuthService(keychain: keychain)
        let state = makeState(authService: authService)
        state.tasks = [
            makeTask(id: "parent", position: "00000000"),
            makeTask(id: "child-2", parent: "parent", position: "00000002"),
            makeTask(id: "child-1", parent: "parent", position: "00000001"),
        ]

        XCTAssertEqual(state.subtasks(of: "parent").map(\.id), ["child-1", "child-2"])
    }

    func testGooglePositionOrderingFallsBackToExistingOrderWhenPositionIsMissing() {
        let tasks = [
            makeTask(id: "first"),
            makeTask(id: "second"),
        ]

        XCTAssertEqual(tasksSortedByGooglePosition(tasks).map(\.id), ["first", "second"])
    }

    // MARK: - Due Date Ordering

    func testTasksSortedByDueDatePutsDatedBeforeUndatedAscending() {
        let tasks = [
            makeTask(id: "none", position: "00000000"),
            makeTask(id: "later", position: "00000001", dueInDays: 14),
            makeTask(id: "overdue", position: "00000002", dueInDays: -7),
            makeTask(id: "today", position: "00000003", dueInDays: 0),
        ]

        XCTAssertEqual(tasksSortedByDueDate(tasks).map(\.id), ["overdue", "today", "later", "none"])
    }

    func testTasksSortedByDueDateBreaksTiesByGooglePosition() {
        let tasks = [
            makeTask(id: "same-2", position: "00000002", dueInDays: 3),
            makeTask(id: "same-1", position: "00000001", dueInDays: 3),
            makeTask(id: "undated-4", position: "00000004"),
            makeTask(id: "undated-3", position: "00000003"),
        ]

        XCTAssertEqual(
            tasksSortedByDueDate(tasks).map(\.id),
            ["same-1", "same-2", "undated-3", "undated-4"]
        )
    }

    func testTasksSortedByDueDateFallsBackToInputOrderWhenPositionsMissing() {
        let tasks = [
            makeTask(id: "first"),
            makeTask(id: "second"),
            makeTask(id: "dated", dueInDays: 1),
        ]

        XCTAssertEqual(tasksSortedByDueDate(tasks).map(\.id), ["dated", "first", "second"])
    }

    func testTasksSortedByDueDateTreatsMalformedDueAsUndated() {
        var broken = makeTask(id: "broken", position: "00000000")
        broken.due = "not-a-date"
        let tasks = [broken, makeTask(id: "dated", position: "00000001", dueInDays: 2)]

        XCTAssertEqual(tasksSortedByDueDate(tasks).map(\.id), ["dated", "broken"])
    }

    func testRootTasksFollowSortOrderPreference() {
        let state = makeState(authService: GoogleAuthService(keychain: keychain))
        state.tasks = [
            makeTask(id: "later", position: "00000000", dueInDays: 5),
            makeTask(id: "child", parent: "later", position: "00000000", dueInDays: -3),
            makeTask(id: "none", position: "00000001"),
            makeTask(id: "overdue", position: "00000002", dueInDays: -1),
            makeTask(id: "done", status: .completed, position: "00000003", dueInDays: -9),
        ]

        state.taskSortOrder = .myOrder
        XCTAssertEqual(state.rootTasks.map(\.id), ["later", "none", "overdue", "done"])

        state.taskSortOrder = .dueDate
        XCTAssertEqual(
            state.rootTasks.map(\.id),
            ["done", "overdue", "later", "none"],
            "completed roots stay in rootTasks; the view filters them"
        )
    }

    func testSubtasksKeepGoogleOrderWhileSortedByDueDate() {
        let state = makeState(authService: GoogleAuthService(keychain: keychain))
        state.tasks = [
            makeTask(id: "parent", position: "00000000"),
            makeTask(id: "child-late", parent: "parent", position: "00000000", dueInDays: 5),
            makeTask(id: "child-early", parent: "parent", position: "00000001", dueInDays: -1),
        ]
        state.taskSortOrder = .dueDate

        XCTAssertEqual(state.subtasks(of: "parent").map(\.id), ["child-late", "child-early"])
    }

    // MARK: - Reversed Sorts

    /// Reverse order only flips roots: under every sort, subtasks (also while
    /// searching) keep Google's sibling order under their parent. The children
    /// are seeded so that any date sort, either way round, would reorder them.
    func testSubtasksKeepGoogleOrderUnderEveryReversedSort() {
        let state = makeState(authService: GoogleAuthService(keychain: keychain))
        state.tasks = [
            makeTask(id: "parent", title: "Parent", position: "00000000", dueInDays: 1, updatedHoursAgo: 1),
            makeTask(id: "other", title: "Other", position: "00000001", dueInDays: 2, updatedHoursAgo: 2),
            makeTask(id: "child-a", title: "Child", parent: "parent", position: "00000000", dueInDays: 5, updatedHoursAgo: 30),
            makeTask(id: "child-b", title: "Child", parent: "parent", position: "00000001", dueInDays: -1, updatedHoursAgo: 3),
            makeTask(id: "child-c", title: "Child", parent: "parent", position: "00000002", dueInDays: 2, updatedHoursAgo: 10),
        ]
        state.isTaskSortReversed = true

        for order in TaskSortOrder.allCases {
            state.taskSortOrder = order
            XCTAssertEqual(
                state.subtasks(of: "parent").map(\.id),
                ["child-a", "child-b", "child-c"],
                "subtasks keep Google order under reversed \(order)"
            )
            state.searchText = "Child"
            XCTAssertEqual(
                state.searchFilteredSubtasks(of: "parent").map(\.id),
                ["child-a", "child-b", "child-c"],
                "search results keep Google order for subtasks under reversed \(order)"
            )
            state.searchText = ""
        }
        // The roots, by contrast, did flip.
        state.taskSortOrder = .myOrder
        XCTAssertEqual(state.rootTasks.map(\.id), ["other", "parent"])
    }

    func testReversedMyOrderRunsBottomToTop() {
        let tasks = [
            makeTask(id: "second", position: "00000001"),
            makeTask(id: "first", position: "00000000"),
            makeTask(id: "third", position: "00000002"),
        ]

        XCTAssertEqual(tasksSorted(tasks, by: .myOrder, reversed: true).map(\.id), ["third", "second", "first"])
    }

    func testReversedDueDatePutsLatestFirstAndKeepsUndatedLast() {
        let tasks = [
            makeTask(id: "none", position: "00000000"),
            makeTask(id: "later", position: "00000001", dueInDays: 14),
            makeTask(id: "overdue", position: "00000002", dueInDays: -7),
            makeTask(id: "today", position: "00000003", dueInDays: 0),
            makeTask(id: "none-2", position: "00000004"),
        ]

        XCTAssertEqual(
            tasksSorted(tasks, by: .dueDate, reversed: true).map(\.id),
            ["later", "today", "overdue", "none", "none-2"]
        )
    }

    func testReversedDueDateKeepsGooglePositionForSameDay() {
        let tasks = [
            makeTask(id: "same-2", position: "00000002", dueInDays: 3),
            makeTask(id: "same-1", position: "00000001", dueInDays: 3),
            makeTask(id: "earlier", position: "00000000", dueInDays: 1),
        ]

        XCTAssertEqual(tasksSortedByDueDate(tasks, reversed: true).map(\.id), ["same-1", "same-2", "earlier"])
    }

    // MARK: - Last Modified Ordering

    func testTasksSortedByLastModifiedPutsMostRecentFirstAndMissingLast() {
        let tasks = [
            makeTask(id: "never", position: "00000000"),
            makeTask(id: "week", position: "00000001", updatedHoursAgo: 168),
            makeTask(id: "now", position: "00000002", updatedHoursAgo: 0.1),
            makeTask(id: "day", position: "00000003", updatedHoursAgo: 24),
        ]

        XCTAssertEqual(tasksSortedByLastModified(tasks).map(\.id), ["now", "day", "week", "never"])
        XCTAssertEqual(tasksSorted(tasks, by: .lastModified).map(\.id), ["now", "day", "week", "never"])
    }

    func testReversedLastModifiedPutsOldestFirstAndKeepsMissingLast() {
        let tasks = [
            makeTask(id: "never", position: "00000000"),
            makeTask(id: "week", position: "00000001", updatedHoursAgo: 168),
            makeTask(id: "now", position: "00000002", updatedHoursAgo: 0.1),
            makeTask(id: "day", position: "00000003", updatedHoursAgo: 24),
        ]

        XCTAssertEqual(tasksSorted(tasks, by: .lastModified, reversed: true).map(\.id), ["week", "day", "now", "never"])
    }

    func testTasksSortedByLastModifiedBreaksTiesByGooglePosition() {
        let stamp = DateFormatting.formatRFC3339Timestamp(Date(timeIntervalSince1970: 1_800_000_000))
        func task(_ id: String, _ position: String) -> TaskItem {
            TaskItem(
                id: id, title: id, notes: nil, status: .needsAction, due: nil,
                selfLink: nil, parent: nil, position: position, updated: stamp
            )
        }
        let tasks = [task("b", "00000002"), task("a", "00000001")]

        XCTAssertEqual(tasksSortedByLastModified(tasks).map(\.id), ["a", "b"])
        XCTAssertEqual(tasksSortedByLastModified(tasks, reversed: true).map(\.id), ["a", "b"])
    }

    func testTasksSortedByLastModifiedAcceptsTimestampsWithoutFractionalSeconds() {
        func task(_ id: String, _ updated: String) -> TaskItem {
            TaskItem(
                id: id, title: id, notes: nil, status: .needsAction, due: nil,
                selfLink: nil, parent: nil, position: nil, updated: updated
            )
        }
        let tasks = [
            task("older", "2026-03-01T10:00:00Z"),
            task("broken", "not-a-date"),
            task("newer", "2026-03-02T10:00:00.000Z"),
        ]

        XCTAssertEqual(tasksSortedByLastModified(tasks).map(\.id), ["newer", "older", "broken"])
    }

    func testRootTasksFollowSortReversal() {
        let state = makeState(authService: GoogleAuthService(keychain: keychain))
        state.tasks = [
            makeTask(id: "a", position: "00000000", updatedHoursAgo: 5),
            makeTask(id: "child", parent: "a", position: "00000000", updatedHoursAgo: 0.1),
            makeTask(id: "b", position: "00000001", updatedHoursAgo: 1),
            makeTask(id: "c", position: "00000002", updatedHoursAgo: 10),
        ]

        state.taskSortOrder = .lastModified
        XCTAssertEqual(state.rootTasks.map(\.id), ["b", "a", "c"])

        state.isTaskSortReversed = true
        XCTAssertEqual(state.rootTasks.map(\.id), ["c", "a", "b"])
        XCTAssertEqual(state.subtasks(of: "a").map(\.id), ["child"])

        state.taskSortOrder = .myOrder
        XCTAssertEqual(state.rootTasks.map(\.id), ["c", "b", "a"])
    }

    // MARK: - Reorder After Move

    private func rootOrder(_ tasks: [TaskItem]) -> [String] {
        tasksSortedByGooglePosition(tasks.filter { $0.parent == nil }).map(\.id)
    }

    private func subtaskOrder(_ tasks: [TaskItem], of parentID: String) -> [String] {
        tasksSortedByGooglePosition(tasks.filter { $0.parent == parentID }).map(\.id)
    }

    func testReorderAfterMovePlacesRootTaskAfterPreviousSibling() throws {
        let tasks = [
            makeTask(id: "first", position: "00000001"),
            makeTask(id: "second", position: "00000002"),
            makeTask(id: "third", position: "00000003"),
        ]

        let reordered = try XCTUnwrap(tasksReorderedAfterMove(
            tasks, movedTaskID: "third", newParentID: nil, previousTaskID: "first"
        ))

        XCTAssertEqual(rootOrder(reordered), ["first", "third", "second"])
    }

    func testReorderAfterMoveWithNilPreviousMovesTaskFirst() throws {
        let tasks = [
            makeTask(id: "first", position: "00000001"),
            makeTask(id: "second", position: "00000002"),
        ]

        let reordered = try XCTUnwrap(tasksReorderedAfterMove(
            tasks, movedTaskID: "second", newParentID: nil, previousTaskID: nil
        ))

        XCTAssertEqual(rootOrder(reordered), ["second", "first"])
    }

    func testReorderAfterMoveReordersSubtasksWithinParent() throws {
        let tasks = [
            makeTask(id: "parent", position: "00000001"),
            makeTask(id: "child-1", parent: "parent", position: "00000001"),
            makeTask(id: "child-2", parent: "parent", position: "00000002"),
            makeTask(id: "child-3", parent: "parent", position: "00000003"),
        ]

        let reordered = try XCTUnwrap(tasksReorderedAfterMove(
            tasks, movedTaskID: "child-1", newParentID: "parent", previousTaskID: "child-2"
        ))

        XCTAssertEqual(subtaskOrder(reordered, of: "parent"), ["child-2", "child-1", "child-3"])
        XCTAssertEqual(rootOrder(reordered), ["parent"])
    }

    func testReorderAfterMoveReparentsTaskAndKeepsSourceOrder() throws {
        let tasks = [
            makeTask(id: "parent-a", position: "00000001"),
            makeTask(id: "a-1", parent: "parent-a", position: "00000001"),
            makeTask(id: "a-2", parent: "parent-a", position: "00000002"),
            makeTask(id: "a-3", parent: "parent-a", position: "00000003"),
            makeTask(id: "parent-b", position: "00000002"),
            makeTask(id: "b-1", parent: "parent-b", position: "00000001"),
        ]

        let reordered = try XCTUnwrap(tasksReorderedAfterMove(
            tasks, movedTaskID: "a-2", newParentID: "parent-b", previousTaskID: "b-1"
        ))

        XCTAssertEqual(subtaskOrder(reordered, of: "parent-a"), ["a-1", "a-3"])
        XCTAssertEqual(subtaskOrder(reordered, of: "parent-b"), ["b-1", "a-2"])
        XCTAssertEqual(reordered.first { $0.id == "a-2" }?.parent, "parent-b")
    }

    func testReorderAfterMovePromotesSubtaskToRoot() throws {
        let tasks = [
            makeTask(id: "parent", position: "00000001"),
            makeTask(id: "child", parent: "parent", position: "00000001"),
            makeTask(id: "standalone", position: "00000002"),
        ]

        let reordered = try XCTUnwrap(tasksReorderedAfterMove(
            tasks, movedTaskID: "child", newParentID: nil, previousTaskID: "parent"
        ))

        XCTAssertEqual(rootOrder(reordered), ["parent", "child", "standalone"])
        XCTAssertNil(reordered.first { $0.id == "child" }?.parent)
    }

    func testReorderAfterMoveRejectsMoveIntoOwnSubtree() {
        let tasks = [
            makeTask(id: "parent", position: "00000001"),
            makeTask(id: "child", parent: "parent", position: "00000001"),
        ]

        XCTAssertNil(tasksReorderedAfterMove(
            tasks, movedTaskID: "parent", newParentID: "child", previousTaskID: nil
        ))
        XCTAssertNil(tasksReorderedAfterMove(
            tasks, movedTaskID: "parent", newParentID: "parent", previousTaskID: nil
        ))
    }

    func testReorderAfterMoveRejectsPreviousThatIsNotADestinationSibling() {
        let tasks = [
            makeTask(id: "parent", position: "00000001"),
            makeTask(id: "child", parent: "parent", position: "00000001"),
            makeTask(id: "standalone", position: "00000002"),
        ]

        // "child" is not a top-level task, so it cannot anchor a root move.
        XCTAssertNil(tasksReorderedAfterMove(
            tasks, movedTaskID: "standalone", newParentID: nil, previousTaskID: "child"
        ))
        XCTAssertNil(tasksReorderedAfterMove(
            tasks, movedTaskID: "standalone", newParentID: nil, previousTaskID: "standalone"
        ))
        XCTAssertNil(tasksReorderedAfterMove(
            tasks, movedTaskID: "missing", newParentID: nil, previousTaskID: nil
        ))
    }

    // MARK: - Created Task Placement

    /// The Tasks API inserts a task that names a parent and no `previous`
    /// as the first child and renumbers the siblings, so the position it
    /// hands back for the new task ties with the stale one still held for
    /// the former first child. Position order alone would put the new task
    /// second; the placement helper must not.
    func testCreatedSubtaskLandsFirstEvenWhenItsPositionTiesWithAStaleSibling() {
        let tasks = [
            makeTask(id: "parent", position: "00000000000000000000"),
            makeTask(id: "child-a", parent: "parent", position: "00000000000000000000"),
            makeTask(id: "child-b", parent: "parent", position: "00000000000000000001"),
            makeTask(id: "other", position: "00000000000000000001"),
        ]
        let created = makeTask(id: "new", parent: "parent", position: "00000000000000000000")

        let updated = tasksWithCreatedTask(created, in: tasks)

        XCTAssertEqual(subtaskOrder(updated, of: "parent"), ["new", "child-a", "child-b"])
        XCTAssertEqual(rootOrder(updated), ["parent", "other"])
        // The array stays grouped by parent; only positions carry the order.
        XCTAssertEqual(updated.map(\.id), ["parent", "child-a", "child-b", "new", "other"])
    }

    func testCreatedSubtaskLandsFirstEvenWhenItsPositionSortsAfterStaleSiblings() {
        let tasks = [
            makeTask(id: "parent", position: "00000000000000000000"),
            makeTask(id: "child-a", parent: "parent", position: "00000000000000000000"),
        ]
        let created = makeTask(id: "new", parent: "parent", position: "00000000000000000009")

        XCTAssertEqual(subtaskOrder(tasksWithCreatedTask(created, in: tasks), of: "parent"), ["new", "child-a"])
    }

    func testCreatedSubtasksInARowStackNewestFirst() {
        var tasks = [
            makeTask(id: "parent", position: "00000000000000000000"),
            makeTask(id: "child-a", parent: "parent", position: "00000000000000000000"),
        ]

        tasks = tasksWithCreatedTask(makeTask(id: "new-1", parent: "parent", position: "00000000000000000000"), in: tasks)
        tasks = tasksWithCreatedTask(makeTask(id: "new-2", parent: "parent", position: "00000000000000000000"), in: tasks)

        XCTAssertEqual(subtaskOrder(tasks, of: "parent"), ["new-2", "new-1", "child-a"])
    }

    func testCreatedRootTaskLandsFirstAmongRootTasks() {
        let tasks = [
            makeTask(id: "first", position: "00000000000000000000"),
            makeTask(id: "child", parent: "first", position: "00000000000000000000"),
            makeTask(id: "second", position: "00000000000000000001"),
        ]
        let created = makeTask(id: "new", position: "00000000000000000000")

        let updated = tasksWithCreatedTask(created, in: tasks)

        XCTAssertEqual(rootOrder(updated), ["new", "first", "second"])
        XCTAssertEqual(subtaskOrder(updated, of: "first"), ["child"])
    }

    func testCreatedSubtaskWithMissingParentIsAppendedUnchanged() {
        let tasks = [makeTask(id: "first", position: "00000000000000000000")]
        let created = makeTask(id: "orphan", parent: "gone", position: "00000000000000000000")

        let updated = tasksWithCreatedTask(created, in: tasks)

        XCTAssertEqual(updated.map(\.id), ["first", "orphan"])
        XCTAssertEqual(updated.last?.parent, "gone")
        XCTAssertEqual(updated.first?.position, "00000000000000000000")
    }

    // MARK: - Sign Out

    func testSignOutResetsAllState() throws {
        try keychain.save(key: Constants.Keychain.refreshTokenKey, string: "token")
        try keychain.save(
            key: Constants.Keychain.accountProfileKey,
            data: JSONEncoder().encode(GoogleAccountProfile(email: "tan@example.com"))
        )
        let authService = GoogleAuthService(keychain: keychain)
        let state = makeState(authService: authService)

        state.taskLists = [
            TaskList(id: "list1", title: "Work", selfLink: nil, updated: nil),
        ]
        state.selectedListId = "list1"
        state.tasks = [
            TaskItem(id: "t1", title: "Task", notes: nil, status: .needsAction, due: nil, selfLink: nil, parent: nil, position: nil, updated: nil),
        ]

        state.signOut()

        XCTAssertFalse(state.isSignedIn)
        XCTAssertNil(state.googleAccountProfile)
        XCTAssertTrue(state.taskLists.isEmpty)
        XCTAssertTrue(state.tasks.isEmpty)
        XCTAssertNil(state.selectedListId)
    }

    func testDisconnectClearsCredentialsLocalTaskDataAndNotifications() async throws {
        try keychain.save(key: Constants.Keychain.accessTokenKey, string: "access-token")
        try keychain.save(key: Constants.Keychain.refreshTokenKey, string: "refresh-token")
        try keychain.save(
            key: Constants.Keychain.accountProfileKey,
            data: JSONEncoder().encode(GoogleAccountProfile(email: "tan@example.com"))
        )

        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }

        let authService = GoogleAuthService(keychain: keychain, session: MockURLProtocol.mockSession())
        let notificationService = TestDueDateNotificationService()
        let state = makeState(
            authService: authService,
            dueDateNotificationService: notificationService
        )

        state.taskLists = [
            TaskList(id: "list1", title: "Work", selfLink: nil, updated: nil),
        ]
        state.selectedListId = "list1"
        state.tasks = [
            TaskItem(id: "t1", title: "Task", notes: nil, status: .needsAction, due: nil, selfLink: nil, parent: nil, position: nil, updated: nil),
        ]
        state.hasCompletedInitialTaskLoad = true

        await state.disconnectGoogleAccount()
        await waitUntil {
            await notificationService.removeAllCallCount == 1
        }

        XCTAssertFalse(state.isSignedIn)
        XCTAssertNil(state.googleAccountProfile)
        XCTAssertTrue(state.taskLists.isEmpty)
        XCTAssertTrue(state.tasks.isEmpty)
        XCTAssertNil(state.selectedListId)
        XCTAssertFalse(state.hasCompletedInitialTaskLoad)
        XCTAssertNil(try keychain.readString(key: Constants.Keychain.accessTokenKey))
        XCTAssertNil(try keychain.readString(key: Constants.Keychain.refreshTokenKey))
        XCTAssertNil(try keychain.read(key: Constants.Keychain.accountProfileKey))

        let revokeRequest = try XCTUnwrap(MockURLProtocol.requestLog.last)
        XCTAssertEqual(revokeRequest.url?.absoluteString, Constants.googleRevocationURL)
        XCTAssertNil(state.errorMessage)
    }

    func testDisconnectShowsErrorWhenGoogleRevocationFails() async throws {
        try keychain.save(key: Constants.Keychain.refreshTokenKey, string: "refresh-token")

        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }

        let authService = GoogleAuthService(keychain: keychain, session: MockURLProtocol.mockSession())
        let state = makeState(authService: authService)

        await state.disconnectGoogleAccount()

        // Local sign-out proceeds, but the user must learn the Google-side
        // grant may still be active.
        XCTAssertFalse(state.isSignedIn)
        XCTAssertEqual(
            state.errorMessage,
            "Signed out, but Google revocation failed. Review access at myaccount.google.com/permissions."
        )
    }

    // MARK: - addTask guard

    func testAddTaskWithNoSelectedListDoesNothing() async {
        let authService = GoogleAuthService(keychain: keychain)
        let state = makeState(authService: authService)
        state.selectedListId = nil

        await state.addTask(title: "New Task")

        XCTAssertTrue(state.tasks.isEmpty)
    }

    private func waitUntil(_ condition: @MainActor @escaping () -> Bool) async {
        for _ in 0..<50 {
            if condition() { return }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func waitUntil(_ condition: @escaping () async -> Bool) async {
        for _ in 0..<50 {
            if await condition() { return }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}

@MainActor
private final class AppStateFailingWebAuthenticator: WebAuthenticating {
    private let error: Error

    init(error: Error) {
        self.error = error
    }

    func authenticate(
        url: URL,
        callbackScheme: String,
        presentationContextProvider: any ASWebAuthenticationPresentationContextProviding
    ) async throws -> URL {
        throw error
    }
}
