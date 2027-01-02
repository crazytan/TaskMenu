import XCTest
@testable import TaskMenu

/// `AppState` with several Google accounts: what is loaded and sent for each,
/// and that one account's trouble leaves the others alone.
@MainActor
final class AppStateAccountsTests: SeveralAccountsTestCase {
    // MARK: - Loading

    func testListsAreGroupedByAccountInTheAccountsOrder() async {
        let state = await makeLoadedState()

        XCTAssertEqual(state.accounts.map(\.email), ["first@example.com", "second@example.com"])
        XCTAssertEqual(state.accounts.map(\.isDefault), [true, false])
        XCTAssertTrue(state.hasSeveralAccounts)
        XCTAssertEqual(state.taskLists.map(\.id), ["list1", "list2", "list3", "list4"])
        XCTAssertEqual(state.taskLists.map(\.accountID), ["111", "111", "222", "222"])
        XCTAssertNil(state.errorMessage)
    }

    func testEditsGoToTheAccountOfTheirList() async throws {
        let state = await makeLoadedState()

        await state.selectList("list3")
        await state.addTask(title: "Book room")
        let first = await api.writes
        let second = await secondAPI.writes

        XCTAssertEqual(first, [])
        XCTAssertEqual(second, ["create list3 Book room"])
    }

    func testAnUnreachableAccountKeepsItsListsAndIsNamed() async {
        let state = await makeLoadedState()
        await secondAPI.setOffline(true)

        await state.loadTaskLists()

        XCTAssertEqual(state.taskLists.map(\.id), ["list1", "list2", "list3", "list4"])
        XCTAssertTrue(state.errorMessage?.contains("second@example.com") == true)
        XCTAssertFalse(state.accounts.contains(where: \.needsSignIn))
    }

    func testWithoutAProviderThereIsNothingToAdd() async {
        let state = makeState()
        await state.loadTaskLists()

        XCTAssertFalse(state.canAddAccount)
        XCTAssertFalse(state.hasSeveralAccounts)
    }

    // MARK: - List picker counts

    func testPickerCountsAskEachAccountOnlyForItsOwnLists() async {
        let state = await makeLoadedState()

        await state.refreshPickerCounts()

        let counts = state.taskLists.map { state.openTaskCount(ofListID: $0.id) }
        XCTAssertFalse(counts.contains(nil))
        XCTAssertEqual(state.openTaskCount(ofListID: "list3"), 2)
        XCTAssertEqual(state.openTaskCount(ofListID: "list4"), 1)
        let first = await api.fetches
        let second = await secondAPI.fetches
        XCTAssertEqual(Set(first), ["list1", "list2"])
        XCTAssertEqual(second, ["list3", "list4"])
    }

    func testOneAccountsTroubleLeavesTheOtherAccountsCounts() async {
        let state = await makeLoadedState()
        await secondAPI.setRefusesSignIn(true)

        await state.refreshPickerCounts()

        XCTAssertNotNil(state.openTaskCount(ofListID: "list2"))
        XCTAssertNil(state.openTaskCount(ofListID: "list3"))
        XCTAssertTrue(state.isSignedIn)
        XCTAssertNil(state.errorMessage)
    }

    func testNoAccountIsAskedForTheListsOfOneRemovedMeanwhile() async {
        let state = await makeLoadedState()
        await api.pauseFetch(ofList: "list2")
        let counting = Task { await state.refreshPickerCounts() }
        await waitUntil { [api] in await api?.isPaused == true }

        await state.removeAccount("222")
        await api.resume()
        await counting.value

        let first = await api.fetches
        XCTAssertEqual(Set(first), ["list1", "list2"])
        XCTAssertNil(state.openTaskCount(ofListID: "list3"))
    }

    // MARK: - Reminders for every list

    private func makeRemindingState() async -> (AppState, TestDueDateNotificationService) {
        let service = TestDueDateNotificationService()
        let state = makeAccountsState(notifications: service)
        state.remindsAboutEveryList = true
        await state.loadTaskLists()
        await waitUntil { await Set(service.syncCalls.map(\.list.id)).count == 4 }
        return (state, service)
    }

    func testRemindersCoverEveryAccountsLists() async {
        let (state, service) = await makeRemindingState()
        defer { state.dueDateNotificationsEnabled = false }

        let calls = await service.syncCalls
        XCTAssertEqual(Set(calls.map(\.list.id)), ["list1", "list2", "list3", "list4"])
        XCTAssertEqual(calls.last { $0.list.id == "list3" }?.tasks.map(\.id), ["p1", "p2"])
        let first = await api.fetches
        let second = await secondAPI.fetches
        XCTAssertEqual(Set(first), ["list1", "list2"])
        XCTAssertEqual(Set(second), ["list3", "list4"])
    }

    func testRemovingAnAccountDropsOnlyItsReminders() async {
        let (state, service) = await makeRemindingState()
        defer { state.dueDateNotificationsEnabled = false }
        let callsBefore = await service.syncCalls.count

        await state.removeAccount("222")
        await waitUntil { await service.removedAllForListIDs.count == 2 }
        await state.addTask(title: "New")

        let removed = await service.removedAllForListIDs
        XCTAssertEqual(Set(removed), ["list3", "list4"])
        let removeAll = await service.removeAllCallCount
        XCTAssertEqual(removeAll, 0)
        let later = await service.syncCalls.dropFirst(callsBefore).map(\.list.id)
        XCTAssertFalse(later.isEmpty)
        XCTAssertTrue(Set(later).isSubset(of: ["list1", "list2"]), "\(later)")
    }

    func testAnExpiredAccountDropsOnlyItsReminders() async {
        let (state, service) = await makeRemindingState()
        defer { state.dueDateNotificationsEnabled = false }

        await expireSecondAccount(state)
        await waitUntil { await service.removedAllForListIDs.count == 2 }

        let removed = await service.removedAllForListIDs
        XCTAssertEqual(Set(removed), ["list3", "list4"])
        let removeAll = await service.removeAllCallCount
        XCTAssertEqual(removeAll, 0)
    }

    /// Not a list deleted elsewhere: its account just didn't answer.
    func testAnUnreachableAccountKeepsItsReminders() async {
        let (state, service) = await makeRemindingState()
        defer { state.dueDateNotificationsEnabled = false }
        await secondAPI.setOffline(true)

        await state.loadTaskLists()
        await waitUntil { !state.isMenuBarCountSweepInFlight }

        let removed = await service.removedAllForListIDs
        XCTAssertEqual(removed, [])
    }

    /// An editor left for a clicked reminder saves to the list it was opened
    /// from, whose account may have been removed meanwhile.
    func testASaveToAnAccountThatLeftGoesToNoOther() async throws {
        let state = await makeLoadedState()
        await state.selectList("list3")
        let opened = try XCTUnwrap(state.tasks.first)
        await state.removeAccount("222")

        var edited = opened
        edited.title = "Changed"
        let outcome = await state.updateTask(edited, openedAs: opened, openedInListID: "list3")

        XCTAssertEqual(outcome, .failed)
        let first = await api.writes
        XCTAssertEqual(first, [])
        XCTAssertEqual(state.pendingEditCount, 0)
        XCTAssertEqual(state.errorMessage, "Changes to “Changed” weren’t saved: its list is no longer here.")
    }

    func testAReminderOfAnAccountThatLeftOpensNoTask() async {
        final class Presenter: ReminderTaskPresenting {
            var events: [String] = []
            func presentForReminder() { events.append("present") }
            func openTask(_ taskID: String, inList listID: String) async { events.append("open \(taskID) in \(listID)") }
        }
        let state = await makeLoadedState()
        let presenter = Presenter()
        func click(_ taskID: String, _ listID: String) async {
            await ReminderClickRouter.route(
                identifier: DueDateNotificationService.identifier(forTaskID: taskID, listID: listID),
                activate: {},
                appState: state,
                presenter: presenter
            )
        }

        await click("p1", "list3")
        XCTAssertEqual(presenter.events, ["present", "open p1 in list3"])
        presenter.events = []
        await state.removeAccount("222")
        await click("p1", "list3")
        XCTAssertEqual(presenter.events, ["present"])
    }

    // MARK: - One account's sign-in expires

    func testARefusedSignInHidesOnlyThatAccountsLists() async throws {
        let state = await makeLoadedState()
        await state.selectList("list3")

        await expireSecondAccount(state)

        XCTAssertTrue(state.isSignedIn)
        XCTAssertEqual(state.taskLists.map(\.id), ["list1", "list2"])
        XCTAssertEqual(state.accounts.map(\.needsSignIn), [false, true])
        XCTAssertEqual(state.selectedListId, "list1")
        XCTAssertTrue(state.errorMessage?.contains("second@example.com") == true)
        XCTAssertNil(try keychain.read(key: "refresh_token.222"))
        XCTAssertEqual(try keychain.readString(key: "refresh_token"), "first-refresh")
        XCTAssertEqual(try provider.accountList().accounts.count, 2, "it stays listed")
    }

    func testSigningInAgainClearsTheMessageThatAskedForIt() async {
        let state = await makeLoadedState()
        await expireSecondAccount(state)
        XCTAssertNotNil(state.errorMessage)
        await secondAPI.setRefusesSignIn(false)
        provider.signInResult = .success(Self.signInAnswer("222", "second@example.com"))

        await state.addAccount(signingInAgainTo: "222")

        XCTAssertNil(state.errorMessage)
        XCTAssertEqual(state.taskLists.map(\.id), ["list1", "list2", "list3", "list4"])
    }

    func testRemovingAnExpiredAccountClearsItsMessageAndNoOther() async {
        let state = await makeLoadedState()
        await expireSecondAccount(state)

        await state.removeAccount("222")

        XCTAssertNil(state.errorMessage)

        let other = await makeLoadedState()
        other.errorMessage = "Something else"
        provider.signInResult = .success(Self.signInAnswer("111", "first@example.com"))
        await other.addAccount(signingInAgainTo: "111")
        XCTAssertEqual(other.errorMessage, "Something else")
    }

    func testTheFirstSlotsAccountCanExpireOnItsOwn() async throws {
        let state = await makeLoadedState()
        await api.setRefusesSignIn(true)

        await state.loadTaskLists()

        XCTAssertTrue(state.isSignedIn)
        XCTAssertEqual(state.taskLists.map(\.id), ["list3", "list4"])
        XCTAssertEqual(state.googleAccountProfile?.email, "second@example.com")
        XCTAssertNil(try keychain.read(key: "refresh_token"))
        XCTAssertEqual(try keychain.readString(key: "refresh_token.222"), "second-refresh")

        // And the app still opens signed in.
        let relaunched = makeAccountsState()
        XCTAssertTrue(relaunched.isSignedIn)
        XCTAssertEqual(relaunched.accounts.map(\.needsSignIn), [true, false])
    }

    func testTheLastAccountToExpireSignsOut() async throws {
        let state = await makeLoadedState()
        await expireSecondAccount(state)
        await api.setRefusesSignIn(true)

        await state.loadTaskLists()

        XCTAssertFalse(state.isSignedIn)
        XCTAssertTrue(state.taskLists.isEmpty)
        XCTAssertEqual(try provider.accountList().accounts.count, 2, "both stay listed")
    }

    func testUnsentEditsWaitForThatAccountsNextSignIn() async throws {
        let state = await makeLoadedState()
        await state.selectList("list3")
        await secondAPI.setOffline(true)
        await api.setOffline(true)
        monitor.send(false)
        await state.addTask(title: "Written offline")
        await secondAPI.setOffline(false)
        await api.setOffline(false)
        await secondAPI.setRefusesSignIn(true)
        monitor.send(true)
        await state.waitForPendingEditSync()
        await waitUntil { state.accounts.contains(where: \.needsSignIn) }

        XCTAssertTrue(state.isSignedIn)
        XCTAssertEqual(state.pendingEditCount, 0)
        let kept = (editStore.snapshot?.kept ?? []) + [editStore.snapshot].compactMap { $0 }
        XCTAssertEqual(kept.first { $0.accountEmail == "second@example.com" }?.queue.count, 1)

        await secondAPI.setRefusesSignIn(false)
        provider.signInResult = .success(Self.signInAnswer("222", "second@example.com"))
        await state.addAccount(signingInAgainTo: "222")
        await state.waitForPendingEditSync()

        XCTAssertEqual(provider.signInEmails, ["second@example.com"])
        XCTAssertEqual(state.accounts.map(\.needsSignIn), [false, false])
        await waitUntil { await self.secondAPI.writes == ["create list3 Written offline"] }
        let writes = await secondAPI.writes
        XCTAssertEqual(writes, ["create list3 Written offline"])
    }

    // MARK: - Adding

    func testAddingAnAccountShowsItsLists() async throws {
        let state = await makeLoadedState()
        provider.signInResult = .success(Self.signInAnswer("333", "third@example.com"))

        await state.addAccount()

        XCTAssertEqual(state.accounts.map(\.id), ["111", "222", "333"])
        XCTAssertEqual(state.taskLists.last?.id, "list5")
        XCTAssertEqual(state.taskLists.last?.accountID, "333")
        XCTAssertEqual(try keychain.readString(key: "refresh_token.333"), "333-new-refresh")
        XCTAssertFalse(state.isAddingAccount)
        XCTAssertNil(state.accountErrorMessage)
    }

    /// The first reminder sync lasts until the system's notification question
    /// is answered; Add Account must be ready for the next account before that.
    func testAddingAnAccountDoesNotWaitForTheNotificationQuestion() async {
        let service = TestDueDateNotificationService()
        await service.askQuestion()
        let state = makeAccountsState(notifications: service)
        provider.signInResult = .success(Self.signInAnswer("333", "third@example.com"))
        let loading = Task { await state.loadTaskLists() }
        await waitUntil { await service.isWaitingForAnswer }

        let adding = Task { await state.addAccount() }
        await waitUntil { !state.isAddingAccount && state.accounts.count == 3 }

        let isStillAsking = await service.isWaitingForAnswer
        XCTAssertTrue(isStillAsking)
        XCTAssertFalse(state.isAddingAccount)
        XCTAssertFalse(state.isLoading)
        XCTAssertEqual(state.accounts.map(\.id), ["111", "222", "333"])
        XCTAssertTrue(state.taskLists.contains { $0.id == "list5" })

        // The reminders follow once it is answered.
        await service.answerQuestion()
        await loading.value
        await adding.value
        await state.waitForNotificationWork()
        let syncCalls = await service.syncCalls
        XCTAssertFalse(syncCalls.isEmpty)
    }

    func testClosingGooglesPageChangesNothing() async {
        let state = await makeLoadedState()

        await state.addAccount()

        XCTAssertEqual(state.accounts.count, 2)
        XCTAssertNil(state.accountErrorMessage)
        XCTAssertFalse(state.isAddingAccount)
    }

    func testAFailedAddSaysWhy() async throws {
        let state = await makeLoadedState()
        provider.signInResult = .failure(GoogleAuthError.missingTasksPermission)

        await state.addAccount()

        XCTAssertTrue(try XCTUnwrap(state.accountErrorMessage).contains("tick the box"))
        XCTAssertEqual(state.accounts.count, 2)
        XCTAssertTrue(state.isSignedIn)
    }

    func testSigningOutWhileGooglesPageIsOpenStoresNothing() async throws {
        let state = await makeLoadedState()
        provider.signInResult = .success(Self.signInAnswer("333", "third@example.com"))
        provider.duringSignIn = { state.signOut() }

        await state.addAccount()

        XCTAssertFalse(state.isSignedIn)
        XCTAssertNil(try keychain.read(key: "refresh_token.333"))
        XCTAssertNil(try keychain.read(key: "accounts"))
    }

    // MARK: - Refused while Google is asked who the first account is

    /// As an older build leaves the first slot: signed in, with no id saved.
    private func forgetFirstAccountID() throws {
        try keychain.save(key: "account_profile", data: Data(#"{"email":"old@example.com"}"#.utf8))
    }

    private func refuseTokenRefresh() {
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            let response = try XCTUnwrap(
                HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil)
            )
            return (response, Data(#"{"error":"invalid_grant"}"#.utf8))
        }
    }

    private func makeStateWithAnUnsentEdit() async -> AppState {
        let state = await makeLoadedState()
        await api.setOffline(true)
        await secondAPI.setOffline(true)
        monitor.send(false)
        await state.selectList("list1")
        await state.addTask(title: "Written offline")
        XCTAssertEqual(state.pendingEditCount, 1)
        return state
    }

    func testAnUnidentifiedFirstAccountKeepsItsEditsWhenRefused() async throws {
        try forgetFirstAccountID()
        let state = await makeStateWithAnUnsentEdit()
        refuseTokenRefresh()

        await state.refreshGoogleAccountProfileIfNeeded()

        XCTAssertTrue(state.isSignedIn)
        XCTAssertEqual(state.taskLists.map(\.id), ["list3", "list4"])
        XCTAssertEqual(state.googleAccountProfile?.email, "second@example.com")
        XCTAssertEqual(state.pendingEditCount, 0)
        let kept = try XCTUnwrap(editStore.snapshot?.kept)
        XCTAssertEqual(kept.map(\.accountEmail), ["old@example.com"])
        XCTAssertEqual(kept.first?.queue.count, 1)
        XCTAssertEqual(try keychain.readString(key: "refresh_token.222"), "second-refresh")
    }

    /// The new account must not take over the refused one's place and edits.
    func testAddingAnAccountStopsWhenTheOnlyOneIsRefused() async throws {
        try forgetFirstAccountID()
        try keychain.delete(key: "accounts")
        provider.signInResult = .success(Self.signInAnswer("333", "third@example.com"))
        let state = await makeStateWithAnUnsentEdit()
        refuseTokenRefresh()

        await state.addAccount()

        XCTAssertFalse(state.isSignedIn)
        XCTAssertEqual(provider.signInEmails.count, 0, "Google's page does not open")
        XCTAssertNil(try keychain.read(key: "refresh_token"))
        XCTAssertEqual(editStore.snapshot?.accountEmail, "old@example.com")
        XCTAssertEqual(editStore.snapshot?.queue.count, 1)
    }

    /// The same when opening Settings found the refusal first.
    func testARefusalFoundEarlierAlsoStopsAddingAnAccount() async throws {
        try forgetFirstAccountID()
        try keychain.delete(key: "accounts")
        provider.signInResult = .success(Self.signInAnswer("333", "third@example.com"))
        let state = await makeStateWithAnUnsentEdit()
        refuseTokenRefresh()
        await state.refreshGoogleAccountProfileIfNeeded()
        XCTAssertEqual(state.googleAccountProfile?.email, "old@example.com")

        await state.addAccount()

        XCTAssertFalse(state.isSignedIn)
        XCTAssertEqual(provider.signInEmails.count, 0)
        XCTAssertEqual(editStore.snapshot?.accountEmail, "old@example.com")
    }

    // MARK: - Removing

    func testRemovingAnAccountLeavesTheOther() async throws {
        let state = await makeLoadedState()
        await state.selectList("list3")

        await state.removeAccount("222")

        XCTAssertTrue(state.isSignedIn)
        XCTAssertEqual(state.accounts.map(\.id), ["111"])
        XCTAssertEqual(state.taskLists.map(\.id), ["list1", "list2"])
        XCTAssertEqual(state.selectedListId, "list1")
        XCTAssertNil(try keychain.read(key: "refresh_token.222"))
        XCTAssertEqual(try keychain.readString(key: "refresh_token"), "first-refresh")
        XCTAssertNil(state.accountErrorMessage)
        XCTAssertEqual(MockURLProtocol.requestLog.last?.url?.host, "oauth2.googleapis.com")
    }

    func testRemovingTheFirstSlotsAccountLeavesTheOther() async throws {
        let state = await makeLoadedState()

        await state.removeAccount("111")

        XCTAssertTrue(state.isSignedIn)
        XCTAssertEqual(state.accounts.map(\.id), ["222"])
        XCTAssertEqual(state.accounts.map(\.isDefault), [true])
        XCTAssertEqual(state.taskLists.map(\.id), ["list3", "list4"])
        XCTAssertNil(try keychain.read(key: "refresh_token"))
        XCTAssertTrue(makeAccountsState().isSignedIn)
    }

    func testAnAccountThatCouldNotBeRemovedStays() async {
        let state = await makeLoadedState()
        provider.changeError = KeychainError.deleteFailed(-1)

        await state.removeAccount("222")

        XCTAssertEqual(state.accounts.count, 2)
        XCTAssertEqual(state.taskLists.count, 4)
        XCTAssertNotNil(state.accountErrorMessage)
    }

    func testRemovingCountsAndDropsOnlyThatAccountsUnsyncedChanges() async {
        let state = await makeLoadedState()
        await api.setOffline(true)
        await secondAPI.setOffline(true)
        monitor.send(false)
        await state.addTask(title: "For the first")
        await state.selectList("list3")
        await state.addTask(title: "For the second")

        XCTAssertEqual(state.unsyncedChangeCount(forAccount: "111"), 1)
        XCTAssertEqual(state.unsyncedChangeCount(forAccount: "222"), 1)

        await state.removeAccount("222")

        XCTAssertEqual(state.pendingEditCount, 1)
        XCTAssertEqual(state.unsyncedChangeCount(forAccount: "111"), 1)
    }

    // MARK: - Order and default

    func testReorderingAccountsReordersTheirLists() async throws {
        let state = await makeLoadedState()

        state.moveAccount("222", to: 0)

        XCTAssertEqual(state.accounts.map(\.id), ["222", "111"])
        XCTAssertEqual(state.accounts.map(\.isDefault), [false, true])
        XCTAssertEqual(state.taskLists.map(\.id), ["list3", "list4", "list1", "list2"])
        XCTAssertEqual(try provider.accountList().accounts.map(\.id), ["222", "111"])
    }

    func testTheWidgetGetsEveryAccountsLists() async throws {
        let publisher = RecordingTaskWidgetSnapshotPublisher()
        widgetPublisher = publisher
        let state = await makeLoadedState()
        func lastCatalog() -> [String]? {
            publisher.calls.compactMap { call -> [String]? in
                if case let .catalog(_, listIDs, _) = call { listIDs } else { nil }
            }.last
        }
        XCTAssertEqual(lastCatalog(), ["list1", "list2", "list3", "list4"])

        state.setDefaultAccount("222")
        XCTAssertEqual(publisher.accountKey, TaskWidgetAccountKey.make(email: "second@example.com"))

        state.moveAccount("222", to: 0)

        XCTAssertEqual(lastCatalog(), ["list3", "list4", "list1", "list2"])
    }

    // MARK: - Lists and moves

    func testANewListGoesToTheAccountChosen() async {
        let state = await makeLoadedState()

        let created = await state.createTaskList(title: "Ideas", accountID: "222")

        XCTAssertEqual(created?.accountID, "222")
        let writes = await secondAPI.writes
        XCTAssertEqual(writes, ["createList Ideas"])
        XCTAssertEqual(state.taskLists.last?.title, "Ideas")
    }

    func testAListCreatedOfflineReachesItsAccount() async {
        let state = await makeLoadedState()
        await api.setOffline(true)
        await secondAPI.setOffline(true)
        monitor.send(false)
        await state.createTaskList(title: "Ideas", accountID: "222")
        await secondAPI.setOffline(false)

        await goOnline(state)

        let first = await api.writes
        let second = await secondAPI.writes
        XCTAssertEqual(first, [])
        XCTAssertEqual(second, ["createList Ideas"])
    }

    func testTasksCanOnlyMoveWithinTheirAccount() async throws {
        let state = await makeLoadedState()
        func destinations(of taskID: String) -> [String] {
            guard let task = state.tasks.first(where: { $0.id == taskID }) else { return [] }
            return state.moveDestinationLists(for: task, in: state.primaryPane).map(\.id)
        }
        XCTAssertEqual(destinations(of: "t2"), ["list2"])

        await state.selectList("list3")

        XCTAssertEqual(destinations(of: "p1"), ["list4"])
    }

    func testSeveralTasksCannotMoveToAnotherAccount() async throws {
        let state = await makeLoadedState()
        let before = state.tasks

        await state.moveTasks(before, toList: "list3")
        await state.waitForPendingEditSync()

        XCTAssertEqual(state.tasks, before)
        let writes = await api.writes
        XCTAssertEqual(writes, [])
    }

    func testEachAccountsDefaultListCannotBeDeleted() async {
        let state = await makeLoadedState()

        XCTAssertFalse(state.canDeleteTaskList("list1"))
        XCTAssertTrue(state.canDeleteTaskList("list2"))
        XCTAssertFalse(state.canDeleteTaskList("list3"))
        XCTAssertTrue(state.canDeleteTaskList("list4"))
    }

    // MARK: - Saved copies

    func testRelaunchOfflineShowsBothAccountsSavedLists() async {
        let state = await makeLoadedState()
        await waitUntil { self.cacheStore.snapshot?.taskLists.count == 4 }
        _ = state

        let relaunched = makeAccountsState()

        XCTAssertEqual(relaunched.taskLists.map(\.id), ["list1", "list2", "list3", "list4"])
        XCTAssertEqual(relaunched.taskLists.map(\.accountID), ["111", "111", "222", "222"])
    }

    func testSavedListsOfARemovedAccountAreNotShown() async throws {
        _ = await makeLoadedState()
        await waitUntil { self.cacheStore.snapshot?.taskLists.count == 4 }
        try provider.removeAccount("222")

        XCTAssertEqual(makeAccountsState().taskLists.map(\.id), ["list1", "list2"])
    }

    func testEachAccountsQueueIsSavedUnderItsEmailAndRestored() async throws {
        let state = await makeLoadedState()
        await api.setOffline(true)
        await secondAPI.setOffline(true)
        monitor.send(false)
        await state.addTask(title: "For the first")
        await state.selectList("list3")
        await state.addTask(title: "For the second")

        let saved = try XCTUnwrap(editStore.snapshot)
        XCTAssertEqual(saved.accountEmail, "first@example.com")
        XCTAssertEqual(saved.queue.count, 1)
        XCTAssertEqual(saved.kept?.map(\.accountEmail), ["second@example.com"])
        XCTAssertEqual(saved.kept?.first?.queue.count, 1)

        let relaunched = makeAccountsState()
        XCTAssertEqual(relaunched.pendingEditCount, 2)
        XCTAssertNil(relaunched.otherAccountEdits)
    }

    // MARK: - Text still being typed as its account leaves

    /// Closing the row or screen saves it a moment too late.
    func testTextTypedInARemovedAccountsTaskIsNotSavedInAnother() async throws {
        let state = await makeLoadedState()
        await state.selectList("list3")
        let shown = try XCTUnwrap(liveTask("p1", in: state))
        var typed = shown
        typed.title = "Typed late"
        await state.removeAccount("222")

        state.saveEdit(before: shown, after: typed, listID: "list3")
        state.saveNewTask(title: "Subtask", parentID: shown.id, listID: "list3")
        await state.waitForPendingEditSync()

        let writes = await api.writes + secondAPI.writes
        XCTAssertEqual(writes, [])
        XCTAssertEqual(state.unsyncedChangeCount, 0)
        XCTAssertNil(state.cachedTasks(forListID: "list3"))
    }

    func testTextTypedAsASignInExpiresWaitsForThatAccount() async throws {
        let state = await makeLoadedState()
        await state.selectList("list3")
        let shown = try XCTUnwrap(liveTask("p1", in: state))
        var typed = shown
        typed.title = "Typed late"
        await expireSecondAccount(state)
        XCTAssertEqual(state.taskLists.map(\.id), ["list1", "list2"])

        state.saveEdit(before: shown, after: typed, listID: "list3")
        await state.waitForPendingEditSync()
        let toFirst = await api.writes
        XCTAssertEqual(toFirst, [])
        XCTAssertEqual(state.unsyncedChangeCount(forAccount: "222"), 1)

        await secondAPI.setRefusesSignIn(false)
        provider.signInResult = .success(Self.signInAnswer("222", "second@example.com"))
        await state.addAccount(signingInAgainTo: "222")
        await waitUntil { await !self.secondAPI.writes.isEmpty }
        await state.waitForPendingEditSync()
        let writes = await secondAPI.writes
        XCTAssertEqual(writes, ["update p1 Typed late"])
    }

    // MARK: - An account removed while its changes are sent

    private func apis(removing accountID: String) -> (removed: ServerTasksAPI, other: ServerTasksAPI) {
        accountID == "111" ? (api, secondAPI) : (secondAPI, api)
    }

    /// Offline, `change` edits the account to remove, then the other account
    /// gets a task, queued behind it.
    private func makeOfflineState(
        removing accountID: String,
        change: (AppState) async -> Void
    ) async -> AppState {
        let state = await makeLoadedState()
        await api.setOffline(true)
        await secondAPI.setOffline(true)
        monitor.send(false)
        await change(state)
        await state.selectList(accountID == "111" ? "list3" : "list1")
        await state.addTask(title: "Behind")
        // Choosing a list tried to send what waits.
        await state.waitForPendingEditSync()
        await api.setOffline(false)
        await secondAPI.setOffline(false)
        return state
    }

    /// Goes online, removes the account while the replay waits for the fetch
    /// that comes before the write, and checks that nothing of it is sent.
    private func removeDuringFetch(
        ofList listID: String?,
        account accountID: String,
        in state: AppState,
        line: UInt = #line
    ) async {
        let (removed, other) = apis(removing: accountID)
        await removed.pauseFetch(ofList: listID)
        monitor.send(false)
        monitor.send(true)
        await waitUntil { await removed.isPaused }
        let isPaused = await removed.isPaused
        XCTAssertTrue(isPaused, line: line)
        // The replay's own fetch: the lists load only after it.
        XCTAssertEqual(state.pendingEditSyncProgress, PendingEditSyncProgress(completed: 0, total: 2), line: line)

        await state.removeAccount(accountID)
        await removed.resume()
        await state.waitForPendingEditSync()

        let toRemoved = await removed.writes
        let toOther = await other.writes
        XCTAssertEqual(toRemoved, [], line: line)
        XCTAssertEqual(toOther, ["create \(accountID == "111" ? "list3" : "list1") Behind"], line: line)
        XCTAssertEqual(state.pendingEditCount, 0, line: line)
        XCTAssertTrue(state.pendingEditConflicts.isEmpty, line: line)
        XCTAssertNil(state.errorMessage, line: line)
        XCTAssertNil(state.accountErrorMessage, line: line)
        XCTAssertFalse(state.taskLists.contains { $0.title == "Ideas" }, line: line)
    }

    func testAListOfTheSecondAccountIsNotSentOnceItIsRemoved() async {
        let state = await makeOfflineState(removing: "222") {
            await $0.createTaskList(title: "Ideas", accountID: "222")
        }
        await removeDuringFetch(ofList: nil, account: "222", in: state)
    }

    func testAListOfTheFirstAccountIsNotSentOnceItIsRemoved() async {
        let state = await makeOfflineState(removing: "111") {
            await $0.createTaskList(title: "Ideas", accountID: "111")
        }
        await removeDuringFetch(ofList: nil, account: "111", in: state)
    }

    /// The first try got no answer, so the next one looks for the list before
    /// it creates it.
    private func checkRetriedListIsNotSent(removing accountID: String, line: UInt = #line) async {
        let state = await makeOfflineState(removing: accountID) {
            await $0.createTaskList(title: "Ideas", accountID: accountID)
        }
        await apis(removing: accountID).removed.failWrite(
            startingWith: "createList",
            with: APIError.networkError(URLError(.networkConnectionLost))
        )
        monitor.send(true)
        await state.waitForPendingEditSync()
        XCTAssertEqual(state.pendingEditCount, 2, line: line)

        await removeDuringFetch(ofList: nil, account: accountID, in: state, line: line)
    }

    func testARetriedListOfTheSecondAccountIsNotSentOnceItIsRemoved() async {
        await checkRetriedListIsNotSent(removing: "222")
    }

    func testARetriedListOfTheFirstAccountIsNotSentOnceItIsRemoved() async {
        await checkRetriedListIsNotSent(removing: "111")
    }

    func testATaskIsNotSentOnceItsAccountIsRemoved() async {
        let state = await makeOfflineState(removing: "222") {
            await $0.selectList("list3")
            await $0.addTask(title: "Book room")
        }
        await removeDuringFetch(ofList: "list3", account: "222", in: state)
    }

    func testKeepMineSendsNothingOnceItsAccountIsRemoved() async throws {
        let state = await makeLoadedState()
        await state.selectList("list3")
        await api.setOffline(true)
        await secondAPI.setOffline(true)
        monitor.send(false)
        var task = try XCTUnwrap(liveTask("p1", in: state))
        task.title = "Draft the plan"
        await state.updateTask(task)
        await secondAPI.editElsewhere("p1", in: "list3", title: "Draft a plan")
        await secondAPI.setOffline(false)
        await goOnline(state)
        let conflict = try XCTUnwrap(state.pendingEditConflicts.first)

        await secondAPI.pauseFetch(ofList: "list3")
        let keepingMine = Task { await state.resolveConflict(conflict.id, keepingMine: true) }
        await waitUntil { await self.secondAPI.isPaused }
        await state.removeAccount("222")
        await secondAPI.resume()
        await keepingMine.value

        let first = await api.writes
        let second = await secondAPI.writes
        XCTAssertEqual(first, [])
        XCTAssertEqual(second, [])
        XCTAssertTrue(state.pendingEditConflicts.isEmpty)
        XCTAssertNil(state.errorMessage)
    }

    /// The request was already on its way when the account was removed, and
    /// Google refuses it.
    private func checkRefusalAfterRemoval(of accountID: String, line: UInt = #line) async {
        let state = await makeOfflineState(removing: accountID) {
            await $0.createTaskList(title: "Ideas", accountID: accountID)
        }
        let (removed, other) = apis(removing: accountID)
        await removed.pause(beforeWrite: 1)
        monitor.send(true)
        await waitUntil { await removed.isPaused }
        let isPaused = await removed.isPaused
        XCTAssertTrue(isPaused, line: line)

        await state.removeAccount(accountID)
        await removed.setRefusesSignIn(true)
        await removed.resume()
        await state.waitForPendingEditSync()

        let toRemoved = await removed.writes
        let toOther = await other.writes
        XCTAssertEqual(toRemoved, [], line: line)
        XCTAssertEqual(toOther, ["create \(accountID == "111" ? "list3" : "list1") Behind"], line: line)
        XCTAssertTrue(state.isSignedIn, line: line)
        XCTAssertEqual(state.accounts.map(\.id), [accountID == "111" ? "222" : "111"], line: line)
        XCTAssertFalse(state.accounts.contains(where: \.needsSignIn), line: line)
        XCTAssertEqual(state.taskLists.map(\.id), accountID == "111" ? ["list3", "list4"] : ["list1", "list2"], line: line)
        XCTAssertEqual(state.pendingEditCount, 0, line: line)
        XCTAssertTrue(state.pendingEditConflicts.isEmpty, line: line)
        XCTAssertNil(state.errorMessage, line: line)
    }

    func testARefusalAfterTheSecondAccountIsRemovedLeavesTheFirst() async {
        await checkRefusalAfterRemoval(of: "222")
    }

    func testARefusalAfterTheFirstAccountIsRemovedLeavesTheSecond() async {
        await checkRefusalAfterRemoval(of: "111")
    }

    /// The New List field was open for an account that Settings then removed.
    private func checkNewListIsNotCreated(offline: Bool, line: UInt = #line) async {
        let state = await makeLoadedState()
        await state.removeAccount("222")
        if offline {
            await api.setOffline(true)
            monitor.send(false)
        }

        let list = await state.createTaskList(title: "Ideas", accountID: "222")

        let writes = await api.writes
        XCTAssertNil(list, line: line)
        XCTAssertEqual(writes, [], line: line)
        XCTAssertEqual(state.pendingEditCount, 0, line: line)
        XCTAssertEqual(state.taskLists.map(\.id), ["list1", "list2"], line: line)
        XCTAssertEqual(state.errorMessage, "List not created: its account is signed out.", line: line)
    }

    func testANewListForAnAccountThatLeftIsNotCreated() async {
        await checkNewListIsNotCreated(offline: false)
    }

    func testANewListForAnAccountThatLeftIsNotCreatedOffline() async {
        await checkNewListIsNotCreated(offline: true)
    }
}
