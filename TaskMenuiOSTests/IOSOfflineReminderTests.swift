import SwiftUI
import XCTest
@testable import TaskMenu

/// Opening on saved tasks, reminders for every list, and the refresh in the
/// background. The lists are "list1" (on screen) and "list2".
@MainActor
final class IOSOfflineReminderTests: OfflineEditTestCase {
    private let reminders = TestDueDateNotificationService()
    private let clock = TestClock()

    /// One launch; the next one finds the same saved tasks.
    private func launch() -> AppState {
        let state = makeState(notifications: reminders, currentDate: { [clock] in clock.now })
        AppStateFactory.loadEveryList(in: state)
        return state
    }

    private func loadedState() async -> AppState {
        let state = launch()
        await state.loadTaskLists()
        // The lists off screen come in the background.
        await waitUntil { await self.remindedLists().contains("list2") && !state.isMenuBarCountSweepInFlight }
        await state.waitForTaskCacheSave()
        return state
    }

    private func remindedLists(after count: Int = 0) async -> Set<String> {
        Set(await reminders.syncCalls.dropFirst(count).map(\.list.id))
    }

    // MARK: - Saved tasks

    func testOpensOnTheSavedTasksOfEveryListWhenOffline() async {
        _ = await loadedState()
        await api.setOffline(true)

        let state = launch()
        XCTAssertEqual(state.taskLists.map(\.id), ["list1", "list2"])
        XCTAssertEqual(state.tasks.count, 4)
        await state.loadTaskLists()
        XCTAssertEqual(state.statusNote?.kind, .offline, "a lost connection is not an error")
        await state.selectList("list2")
        XCTAssertEqual(state.tasks.map(\.id), ["w1"])
        XCTAssertEqual(state.statusNote?.kind, .offline)
    }

    func testSaysHowOldTheSavedTasksAreWhenOpenedOffline() async {
        // Behind the real time, as when the run began a while ago.
        clock.now -= 90
        clock.now -= 5 * 60
        _ = await loadedState()
        await api.setOffline(true)
        clock.now += 5 * 60

        let state = launch()
        await state.loadTaskLists()
        XCTAssertEqual(state.statusNote?.text, "Offline. Updated 5 min ago.")
    }

    func testAnotherErrorStillShows() async {
        let state = await loadedState()
        state.errorMessage = "No"
        XCTAssertEqual(state.statusNote, StatusNote(kind: .error, text: "No"))
    }

    func testANewTaskWaitsAsOneChange() async {
        let state = await loadedState()
        await api.setOffline(true)
        monitor.send(false)
        // Queued as the new task and its move to the end.
        state.saveNewTask(title: "Offline", listID: "list1", isLast: true)
        XCTAssertEqual(state.statusNote?.text, "Offline. 1 change will be sent later.")
    }

    // MARK: - Reminders

    func testListsOffScreenGetReminders() async {
        _ = await loadedState()
        let lists = await remindedLists()
        XCTAssertEqual(lists, ["list1", "list2"])
    }

    func testAListDeletedElsewhereLosesItsReminders() async throws {
        let state = await loadedState()
        try await api.deleteTaskList(listId: "list2")
        await state.loadTaskLists()
        await waitUntil { await !self.reminders.removedAllForListIDs.isEmpty }
        let removed = await reminders.removedAllForListIDs
        XCTAssertEqual(Set(removed), ["list2"])
    }

    func testAReminderTapFindsItsTask() {
        let requests = OpenRequests()
        requests.open(identifier: "something.else")
        XCTAssertNil(requests.target)
        requests.open(identifier: DueDateNotificationService.identifier(forTaskID: "t", listID: "l"))
        let target = OpenRequests.Target(selection: .list("l"), taskID: "t")
        XCTAssertEqual(requests.take(isHeld: false), target)
        XCTAssertNil(requests.take(isHeld: false), "only once")
    }

    /// The reminder's task opens in the same moment as the open one closes.
    /// The details must not keep the draft of the one before.
    func testAReminderTappedWhileATaskIsOpenShowsItsOwnTask() async throws {
        let state = await loadedState()
        let (first, second) = (state.tasks[0], try XCTUnwrap(state.tasks(in: "list2").first))
        let model = OpenDetails()
        model.taskID = first.id
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: DetailsHost(state: state, model: model))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }

        await waitUntil { self.shownTitle(in: window) != nil }
        XCTAssertEqual(shownTitle(in: window), first.title)
        await waitUntil { window.rootViewController?.presentedViewController?.isBeingPresented == false }

        model.nextTaskID = second.id
        model.taskID = nil
        await waitUntil { self.shownTitle(in: window) == second.title }
        XCTAssertEqual(shownTitle(in: window), second.title)
    }

    /// The title field of the details on screen.
    private func shownTitle(in window: UIWindow) -> String? {
        func field(in view: UIView) -> String? {
            if let text = (view as? UITextView)?.text ?? (view as? UITextField)?.text { return text }
            return view.subviews.lazy.compactMap(field).first
        }
        return window.rootViewController?.presentedViewController.flatMap { field(in: $0.view) }
    }

    func testATaskCreatedOfflineGetsAReminderAtOnce() async throws {
        let state = await loadedState()
        await api.setOffline(true)
        monitor.send(false)
        var created: TaskItem?
        state.saveNewTask(title: "Offline", due: Date(), listID: "list1") { created = $0 }
        let temporaryID = try XCTUnwrap(created?.id)
        await waitUntil {
            await self.reminders.syncCalls.last { $0.list.id == "list1" }?.tasks.contains { $0.id == temporaryID } == true
        }
        let reminded = await reminders.syncCalls.last { $0.list.id == "list1" }?.tasks.map(\.id) ?? []
        XCTAssertTrue(reminded.contains(temporaryID))

        await goOnline(state)
        await waitUntil { await self.reminders.replacedIDs[temporaryID] != nil }
        let replaced = await reminders.replacedIDs[temporaryID]
        XCTAssertNotNil(replaced)
        XCTAssertEqual(replaced, state.adoptedTaskIDs[temporaryID])
    }

    // MARK: - Background refresh

    func testABackgroundLaunchFetchesNewTasksAndTheirReminders() async throws {
        _ = await loadedState()
        let before = await reminders.syncCalls.count
        _ = try await api.createTask(
            listId: "list2", title: "New", notes: nil, due: DateFormatting.formatGoogleTaskDueDate(Date()), parentId: nil
        )

        let state = launch()
        await state.refreshInBackground()

        XCTAssertEqual(state.tasks(in: "list2").map(\.title), ["New", "Write report"])
        let calls = await reminders.syncCalls.dropFirst(before)
        XCTAssertEqual(calls.last { $0.list.id == "list2" }?.tasks.map(\.title), ["New", "Write report"])
        // Saved too, for a launch without a connection.
        XCTAssertEqual(launch().tasks(in: "list2").map(\.title), ["New", "Write report"])
    }

    /// iOS can end a refresh at any list; the ones before have their reminders.
    func testAnInterruptedBackgroundRefreshKeepsWhatItLoaded() async {
        _ = await loadedState()
        let before = await reminders.syncCalls.count
        await api.pauseFetch(ofList: "list2")
        let state = launch()
        let refresh = Task { await state.refreshInBackground() }
        await waitUntil { await self.reminders.syncCalls.count > before }
        await waitUntil { await self.api.isPaused }
        let lists = await remindedLists(after: before)
        XCTAssertEqual(lists, ["list1"])
        await api.resume()
        await refresh.value
    }

    /// Only the next refresh on screen may sign out or show an error.
    func testAFailedBackgroundRefreshChangesNothing() async {
        _ = await loadedState()
        await api.setRefusesSignIn(true)
        let state = launch()
        await state.refreshInBackground()
        XCTAssertTrue(state.isSignedIn)
        XCTAssertNil(state.errorMessage)
        XCTAssertEqual(state.tasks.count, 4)
        let removals = await reminders.removeAllCallCount
        XCTAssertEqual(removals, 0)
    }

    func testBackgroundRefreshSendsWaitingEdits() async {
        let state = await loadedState()
        await api.setOffline(true)
        await state.addTask(title: "Offline")
        XCTAssertEqual(state.pendingEditCount, 1)
        await api.setOffline(false)
        await state.refreshInBackground()
        XCTAssertEqual(state.pendingEditCount, 0)
    }

    func testSendingWaitingEditsInTheBackgroundFetchesEachListOnce() async {
        let state = await loadedState()
        // Every list was fetched longer ago than a return to the app skips.
        clock.now += 6 * 60
        await api.setOffline(true)
        await state.addTask(title: "Offline")
        await api.setOffline(false)
        let before = await api.fetches.count
        await state.refreshInBackground()
        let fetched = await Array(api.fetches.dropFirst(before))
        XCTAssertEqual(state.pendingEditCount, 0)
        // Before a new task is sent, its list is asked for what Google has.
        XCTAssertEqual(fetched.first, "list1")
        XCTAssertEqual(fetched.dropFirst().sorted(), ["list1", "list2"])
    }

    func testASecondListWithoutRoomIsNotFetched() async {
        let state = await loadedState()
        state.hasRoomForSecondaryPane = false
        state.sideBySideListsEnabled = true
        await state.selectList("list2", in: state.secondaryPane)
        XCTAssertEqual(state.visiblePanes.map(\.id), [.primary])

        let before = await api.fetches.count
        await state.refreshTasks()
        let fetched = await Array(api.fetches.dropFirst(before))
        XCTAssertEqual(fetched, ["list1"])

        state.hasRoomForSecondaryPane = true
        XCTAssertEqual(state.visiblePanes.map(\.id), [.primary, .secondary])
        XCTAssertEqual(state.secondaryPane.tasks.map(\.id), ["w1"], "at once")
        await waitUntil { await self.api.fetches.dropFirst(before).contains("list2") }
    }

    /// iOS can launch the app after a restart, before the first unlock.
    func testALockedKeychainKeepsTheSavedTasks() async {
        _ = await loadedState()
        XCTAssertNotNil(cacheStore.snapshot)
        func launchSignedOut(accountListError: (any Error)?) -> AppState {
            AppState(
                authService: GoogleAuthService(keychain: InMemoryKeychainService(), legacyKeychain: nil),
                userDefaults: userDefaults,
                dueDateNotificationService: reminders,
                taskCacheStore: cacheStore,
                accountProvider: KeychainGoogleAccountProvider(keychain: UnreadableKeychain(error: accountListError))
            )
        }

        XCTAssertFalse(launchSignedOut(accountListError: KeychainError.readFailed(errSecInteractionNotAllowed)).isSignedIn)
        XCTAssertNotNil(cacheStore.snapshot)
        XCTAssertFalse(launchSignedOut(accountListError: nil).isSignedIn)
        XCTAssertNil(cacheStore.snapshot, "really signed out")
    }

    /// The refresh token was revoked, and iOS ended the app since.
    func testALostSignInIsFinishedOnTheNextLaunch() async throws {
        let keychain = InMemoryKeychainService()
        let list = GoogleAccountList(accounts: [GoogleAccount(id: "1", email: "you@example.com")], defaultAccountID: "1")
        try keychain.save(key: GoogleAccountStore.accountsKey, data: JSONEncoder().encode(list))
        let state = AppState(
            authService: GoogleAuthService(keychain: keychain, legacyKeychain: nil),
            api: api,
            userDefaults: userDefaults,
            dueDateNotificationService: reminders,
            accountProvider: KeychainGoogleAccountProvider(keychain: keychain)
        )
        XCTAssertFalse(state.isSignedIn)
        state.finishLostSignIn()
        XCTAssertEqual(state.errorMessage, "Session expired. Please sign in again.")
        await waitUntil { await self.reminders.removeAllCallCount > 0 }
        let removals = await reminders.removeAllCallCount
        XCTAssertEqual(removals, 1)
    }

    /// Signed out on purpose, or never signed in.
    func testWithoutALostSignInNothingIsSaid() {
        let keychain = InMemoryKeychainService()
        let state = AppState(
            authService: GoogleAuthService(keychain: keychain, legacyKeychain: nil),
            userDefaults: userDefaults,
            dueDateNotificationService: reminders,
            accountProvider: KeychainGoogleAccountProvider(keychain: keychain)
        )
        state.finishLostSignIn()
        XCTAssertNil(state.errorMessage)
    }

    /// iOS stops an app that is not done soon after its time is up.
    func testStopsWaitingWhenIOSCancels() async {
        let run = Task {
            await BackgroundRefresh.untilCancelled { try? await Task.sleep(for: .seconds(60)) }
        }
        let start = ContinuousClock.now
        try? await Task.sleep(for: .milliseconds(50))
        run.cancel()
        await run.value
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(10))
    }

    func testTheRefreshIsDeclaredInInfoPlist() {
        let declared = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String]
        XCTAssertEqual(declared, [BackgroundRefresh.identifier])
    }
}

private final class TestClock: @unchecked Sendable {
    var now = Date()
}

/// Holds nothing; reading throws `error`, if any.
private struct UnreadableKeychain: KeychainServiceProtocol {
    let error: (any Error)?

    func save(key: String, data: Data) throws {}
    func save(key: String, string: String) throws {}
    func read(key: String) throws -> Data? {
        if let error { throw error }
        return nil
    }
    func readString(key: String) throws -> String? {
        if let error { throw error }
        return nil
    }
    func delete(key: String) throws {}
    func deleteAll() throws {}
}

@MainActor
@Observable
private final class OpenDetails {
    var taskID: String?
    /// Opens as soon as the open one closes, as `MainView` does it.
    var nextTaskID: String?
}

private struct DetailsHost: View {
    let state: AppState
    @Bindable var model: OpenDetails
    let openTask = OpenTask()
    let picks = TaskPicks()

    var body: some View {
        TaskListScreen(
            state: state, pane: state.primaryPane, openTask: openTask, picks: picks,
            selectedTaskID: $model.taskID, wantsNewTask: .constant(false), revealedTaskID: .constant(nil)
        )
        .onChange(of: model.taskID) {
            guard model.taskID == nil, let next = model.nextTaskID else { return }
            model.nextTaskID = nil
            state.selectListWithoutRefresh("list2", in: state.primaryPane)
            model.taskID = next
            Task { await state.refreshTasks(in: state.primaryPane) }
        }
    }
}
