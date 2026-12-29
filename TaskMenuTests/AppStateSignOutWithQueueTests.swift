import XCTest
@testable import TaskMenu

/// Signing out while changes wait: "Sync and Sign Out" sends them first and
/// can be cancelled; an expired or revoked session keeps them on disk for
/// the same account's next sign-in instead of deleting them.
@MainActor
final class AppStateSignOutWithQueueTests: OfflineEditTestCase {
    private func saveProfile(_ email: String) {
        try? keychain.save(
            key: Constants.Keychain.accountProfileKey,
            data: (try? JSONEncoder().encode(GoogleAccountProfile(email: email))) ?? Data()
        )
    }

    private func queueTwoEdits(in state: AppState) async throws {
        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))
        var renamed = try XCTUnwrap(liveTask("t1", in: state))
        renamed.title = "Buy oat milk"
        await state.updateTask(renamed)
        XCTAssertEqual(state.pendingEditCount, 2)
    }

    // MARK: Sync and Sign Out

    func testSyncAndSignOutSendsTheQueueThenSignsOut() async throws {
        let state = await makeOfflineState()
        try await queueTwoEdits(in: state)
        // Google is reachable again, but the path monitor has not said so:
        // the sign-out itself must start the sync.
        await api.setOffline(false)

        await state.signOutAfterSync()
        await state.waitForPendingEditSync()

        let writes = await api.writes
        XCTAssertEqual(writes, ["update t2 Call Sam completed", "update t1 Buy oat milk"])
        XCTAssertFalse(state.isSignedIn)
        XCTAssertNil(state.pendingSignOut)
        XCTAssertNil(editStore.snapshot)
    }

    func testOfflineTheSignOutWaitsForTheConnection() async throws {
        let state = await makeOfflineState()
        try await queueTwoEdits(in: state)

        await state.signOutAfterSync()
        await state.waitForPendingEditSync()

        XCTAssertTrue(state.isSignedIn)
        XCTAssertEqual(state.pendingSignOut, .signOut)
        XCTAssertEqual(state.pendingEditCount, 2)

        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes.count, 2)
        XCTAssertFalse(state.isSignedIn)
        XCTAssertNil(state.pendingSignOut)
    }

    func testAPendingSignOutCanBeCancelled() async throws {
        let state = await makeOfflineState()
        try await queueTwoEdits(in: state)
        await state.signOutAfterSync()

        state.cancelPendingSignOut()
        await goOnline(state)

        XCTAssertTrue(state.isSignedIn)
        XCTAssertNil(state.pendingSignOut)
        XCTAssertEqual(state.pendingEditCount, 0, "the sync itself still runs")
    }

    func testConflictsLeftAfterTheSyncStopTheSignOut() async throws {
        let state = await makeOfflineState()
        try await queueTwoEdits(in: state)
        await api.editElsewhere("t1", in: "list1", title: "Buy soy milk")
        await state.signOutAfterSync()

        await goOnline(state)

        XCTAssertTrue(state.isSignedIn)
        XCTAssertNil(state.pendingSignOut)
        XCTAssertEqual(state.pendingEditConflicts.count, 1)
        XCTAssertEqual(state.errorMessage, "Not signed out: review conflicts first.")
    }

    func testWithNothingUnsyncedItSignsOutAtOnce() async {
        let state = makeState()
        await state.loadTaskLists()

        await state.signOutAfterSync()

        XCTAssertFalse(state.isSignedIn)
        XCTAssertNil(state.pendingSignOut)
    }

    func testWithOnlyConflictsItDoesNotSignOut() async throws {
        let state = await makeOfflineState()
        var renamed = try XCTUnwrap(liveTask("t1", in: state))
        renamed.title = "Buy oat milk"
        await state.updateTask(renamed)
        await api.editElsewhere("t1", in: "list1", title: "Buy soy milk")
        await goOnline(state)
        XCTAssertEqual(state.pendingEditConflicts.count, 1)

        await state.signOutAfterSync()

        XCTAssertTrue(state.isSignedIn)
        XCTAssertNil(state.pendingSignOut)
        XCTAssertEqual(state.errorMessage, "Not signed out: review conflicts first.")
    }

    func testSyncAndDisconnectDisconnectsOnceSynced() async throws {
        let state = await makeOfflineState()
        try await queueTwoEdits(in: state)

        await state.signOutAfterSync(disconnecting: true)
        XCTAssertEqual(state.pendingSignOut, .disconnect)
        await goOnline(state)
        await waitUntil { await MainActor.run { !state.isSignedIn } }

        XCTAssertFalse(state.isSignedIn)
        let writes = await api.writes
        XCTAssertEqual(writes.count, 2)
    }

    // MARK: Expired session

    func testAnExpiredSessionDuringTheSyncKeepsTheQueueOnDisk() async throws {
        saveProfile("me@example.com")
        let state = await makeOfflineState()
        try await queueTwoEdits(in: state)
        await api.failWrite(startingWith: "update t2", with: APIError.unauthorized)

        await goOnline(state)

        XCTAssertFalse(state.isSignedIn)
        XCTAssertEqual(state.errorMessage, "Session expired. Please sign in again.")
        XCTAssertEqual(editStore.snapshot?.queue.count, 2)
        XCTAssertEqual(editStore.snapshot?.accountEmail, "me@example.com")
    }

    func testTheKeptQueueSyncsWhenTheSameAccountSignsInAgain() async throws {
        saveProfile("me@example.com")
        let state = await makeOfflineState()
        try await queueTwoEdits(in: state)
        await api.failWrite(startingWith: "update t2", with: APIError.unauthorized)
        await goOnline(state)
        XCTAssertFalse(state.isSignedIn)

        await state.completeSignIn(profile: GoogleAccountProfile(email: "me@example.com"))
        await state.waitForPendingEditSync()

        XCTAssertTrue(state.isSignedIn)
        XCTAssertEqual(state.pendingEditCount, 0)
        let writes = await api.writes
        XCTAssertEqual(writes, ["update t2 Call Sam completed", "update t1 Buy oat milk"])
        XCTAssertNil(editStore.snapshot)
    }

    func testTheKeptQueueIsDroppedWhenAnotherAccountSignsInAnyway() async throws {
        saveProfile("me@example.com")
        let state = await makeOfflineState()
        try await queueTwoEdits(in: state)
        await api.failWrite(startingWith: "update t2", with: APIError.unauthorized)
        await goOnline(state)

        await state.completeSignIn(profile: GoogleAccountProfile(email: "someone.else@example.com"))
        await state.resolveOtherAccountEdits(deleting: true)?.value
        await state.waitForPendingEditSync()

        XCTAssertTrue(state.isSignedIn)
        XCTAssertEqual(state.taskLists.map(\.id), ["list1", "list2"], "the sign-in went on")
        XCTAssertNil(state.otherAccountEdits)
        XCTAssertEqual(state.pendingEditCount, 0)
        let writes = await api.writes
        XCTAssertEqual(writes, [])
        XCTAssertNil(editStore.snapshot)
    }

    func testAnExpiredSessionKeepsConflictsToo() async throws {
        saveProfile("me@example.com")
        let state = await makeOfflineState()
        var renamed = try XCTUnwrap(liveTask("t1", in: state))
        renamed.title = "Buy oat milk"
        await state.updateTask(renamed)
        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))
        await api.editElsewhere("t1", in: "list1", title: "Buy soy milk")
        await api.failWrite(startingWith: "update t2", with: APIError.unauthorized)

        await goOnline(state)

        XCTAssertFalse(state.isSignedIn)
        XCTAssertEqual(editStore.snapshot?.conflicts.count, 1)
        XCTAssertEqual(editStore.snapshot?.queue.count, 1)
    }

    func testSigningOutYourselfStillDeletesTheQueue() async throws {
        saveProfile("me@example.com")
        let state = await makeOfflineState()
        try await queueTwoEdits(in: state)

        state.signOut()

        XCTAssertNil(editStore.snapshot)
    }

    // MARK: - #40 review

    private let me = GoogleAccountProfile(email: "me@example.com")

    /// Two edits queued, then the session expires on the first of them.
    private func expireWithTwoEdits(savedAs email: String? = "me@example.com") async throws -> AppState {
        if let email { saveProfile(email) }
        let state = await makeOfflineState()
        try await queueTwoEdits(in: state)
        await api.failWrite(startingWith: "update t2", with: APIError.unauthorized)
        await goOnline(state)
        XCTAssertFalse(state.isSignedIn)
        return state
    }

    private let bothWrites = ["update t2 Call Sam completed", "update t1 Buy oat milk"]

    func testVisitingTheDemoKeepsTheEditsOfAnExpiredSession() async throws {
        let state = try await expireWithTwoEdits()

        state.enterDemoMode()
        state.exitDemoMode()
        XCTAssertEqual(editStore.snapshot?.queue.count, 2)

        await state.completeSignIn(profile: me)
        await state.waitForPendingEditSync()
        let writes = await api.writes
        XCTAssertEqual(writes, bothWrites)
    }

    func testKeptEditsSurviveASignInWhoseProfileRequestFails() async throws {
        let state = try await expireWithTwoEdits()

        await state.completeSignIn(profile: nil)
        await state.waitForPendingEditSync()

        let writes = await api.writes
        XCTAssertEqual(writes, bothWrites, "the same lists: the same account")
        XCTAssertEqual(state.pendingEditCount, 0)
    }

    func testKeptEditsOfAnUnknownAccountAreRecognizedByItsLists() async throws {
        let state = try await expireWithTwoEdits(savedAs: nil)
        XCTAssertNil(editStore.snapshot?.accountEmail)

        await state.completeSignIn(profile: me)
        await state.waitForPendingEditSync()

        let writes = await api.writes
        XCTAssertEqual(writes, bothWrites)
    }

    func testUndecidedEditsAreNeitherSentNorOverwritten() async throws {
        let state = try await expireWithTwoEdits()
        let mine = await (api.serverLists(), api.serverTasks(in: "list1"))

        // Another account, whose profile could not be loaded.
        await api.switchAccount(
            taskLists: [Self.list("other1", "Theirs")],
            tasksByListID: ["other1": [Self.task("o1", "Water plants")]]
        )
        await state.completeSignIn(profile: nil)
        await api.setOffline(true)
        monitor.send(false)
        await state.toggleTask(try XCTUnwrap(liveTask("o1", in: state)))
        await goOnline(state)
        var writes = await api.writes
        XCTAssertEqual(writes, ["update o1 Water plants completed"])
        state.signOut()

        // Back to the first account: its edits are still there.
        await api.switchAccount(taskLists: mine.0, tasksByListID: ["list1": mine.1])
        signIn()
        await state.completeSignIn(profile: me)
        await state.waitForPendingEditSync()
        writes = await api.writes
        XCTAssertEqual(writes, ["update o1 Water plants completed"] + bothWrites)
    }

    func testUndecidedEditsAreDroppedOnceTheProfileShowsAnotherAccount() async throws {
        let state = try await expireWithTwoEdits()
        let mine = await (api.serverLists(), api.serverTasks(in: "list1"))
        await api.switchAccount(taskLists: [Self.list("other1", "Theirs")], tasksByListID: ["other1": []])
        await state.completeSignIn(profile: nil)
        await state.completeSignIn(profile: GoogleAccountProfile(email: "someone.else@example.com"))
        XCTAssertEqual(state.otherAccountEdits?.count, 2)
        XCTAssertEqual(editStore.snapshot?.kept?.first?.queue.count, 2, "not before the user says so")
        state.resolveOtherAccountEdits(deleting: true)
        XCTAssertNil(state.otherAccountEdits)

        await api.switchAccount(taskLists: mine.0, tasksByListID: ["list1": mine.1])
        await state.completeSignIn(profile: me)
        await state.waitForPendingEditSync()

        let writes = await api.writes
        XCTAssertEqual(writes, [])
    }

    /// Opening Settings asks Google which account this is, which can be the
    /// request that finds the session revoked.
    func testARejectedProfileRequestKeepsTheOwnerOfUnsentEdits() async throws {
        saveProfile("me@example.com")
        try keychain.save(key: Constants.Keychain.expirationKey, string: "0")
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"error":"invalid_grant"}"#.utf8))
        }
        let state = await makeOfflineState()
        try await queueTwoEdits(in: state)

        await state.refreshGoogleAccountProfileIfNeeded()
        XCTAssertEqual(state.googleAccountProfile?.email, "me@example.com")
        await api.failWrite(startingWith: "update t2", with: APIError.unauthorized)
        await goOnline(state)

        XCTAssertFalse(state.isSignedIn)
        XCTAssertEqual(editStore.snapshot?.accountEmail, "me@example.com")
        await state.completeSignIn(profile: GoogleAccountProfile(email: "someone.else@example.com"))
        XCTAssertEqual(state.otherAccountEdits?.count, 2)
    }

    // MARK: Another account signs in while edits wait

    private let someoneElse = GoogleAccountProfile(email: "someone.else@example.com")

    func testAnotherAccountsSignInWaitsForAnAnswer() async throws {
        let state = try await expireWithTwoEdits()
        let saved = editStore.snapshot

        await state.completeSignIn(profile: someoneElse)

        XCTAssertFalse(state.isSignedIn)
        XCTAssertEqual(
            state.otherAccountEdits,
            OtherAccountEdits(count: 2, ownerEmail: "me@example.com", currentEmail: "someone.else@example.com")
        )
        XCTAssertEqual(editStore.snapshot, saved)
        state.enterDemoMode()
        XCTAssertFalse(state.isDemoMode, "the question comes first")
    }

    func testCancellingAnotherAccountsSignInKeepsTheEdits() async throws {
        let state = try await expireWithTwoEdits()
        let saved = editStore.snapshot
        await state.completeSignIn(profile: someoneElse)

        state.resolveOtherAccountEdits(deleting: false)

        XCTAssertFalse(state.isSignedIn)
        XCTAssertNil(state.otherAccountEdits)
        XCTAssertFalse(makeState().isSignedIn, "signed out on this Mac")
        XCTAssertEqual(editStore.snapshot, saved)

        signIn()
        await state.completeSignIn(profile: me)
        await state.waitForPendingEditSync()
        let writes = await api.writes
        XCTAssertEqual(writes, bothWrites)
    }

    func testConflictsCountAsUnsentEditsToo() async throws {
        saveProfile("me@example.com")
        let state = await makeOfflineState()
        try await queueTwoEdits(in: state)
        var renamed = try XCTUnwrap(liveTask("t3", in: state))
        renamed.title = "Book trains"
        await state.updateTask(renamed)
        await api.editElsewhere("t2", in: "list1", title: "Call Samir")
        await api.failWrite(startingWith: "update t1", with: APIError.unauthorized)
        await goOnline(state)
        XCTAssertEqual(editStore.snapshot?.conflicts.count, 1)

        await state.completeSignIn(profile: someoneElse)

        XCTAssertEqual(state.otherAccountEdits?.count, 3)
    }

    func testNoQuestionWithoutUnsentEditsOrForTheSameAccount() async throws {
        let empty = makeState()
        empty.signOut()
        await empty.completeSignIn(profile: someoneElse)
        XCTAssertTrue(empty.isSignedIn)
        XCTAssertNil(empty.otherAccountEdits)
        empty.signOut()

        signIn()
        let state = try await expireWithTwoEdits()
        await state.completeSignIn(profile: GoogleAccountProfile(email: "Me@Example.com"))
        XCTAssertTrue(state.isSignedIn)
        XCTAssertNil(state.otherAccountEdits)
    }

    /// The new account's tokens are saved by then, so the app opens signed in
    /// to it: it must ask again, and neither send nor delete the edits.
    func testQuittingWhileTheQuestionIsOpenKeepsTheEdits() async throws {
        let first = try await expireWithTwoEdits()
        await first.completeSignIn(profile: someoneElse)
        first.prepareForTermination()
        signIn()
        saveProfile("someone.else@example.com")

        let relaunched = makeState()
        await relaunched.loadTaskLists()
        await relaunched.waitForPendingEditSync()

        XCTAssertEqual(relaunched.otherAccountEdits?.count, 2)
        XCTAssertEqual(relaunched.pendingEditCount, 0)
        var writes = await api.writes
        XCTAssertEqual(writes, [])

        relaunched.resolveOtherAccountEdits(deleting: false)
        XCTAssertFalse(relaunched.isSignedIn)
        signIn()
        await relaunched.completeSignIn(profile: me)
        await relaunched.waitForPendingEditSync()
        writes = await api.writes
        XCTAssertEqual(writes, bothWrites)
    }

    /// Known only later: cancelling keeps both accounts' edits.
    func testCancellingOnceTheAccountIsKnownDeletesNothing() async throws {
        _ = try await expireWithTwoEdits()
        await api.switchAccount(
            taskLists: [Self.list("other1", "Theirs")],
            tasksByListID: ["other1": [Self.task("o1", "Water plants")]]
        )
        signIn()
        let state = makeState()
        await state.loadTaskLists()
        XCTAssertNil(state.otherAccountEdits, "can't be told yet")
        await api.setOffline(true)
        monitor.send(false)
        await state.toggleTask(try XCTUnwrap(liveTask("o1", in: state)))
        XCTAssertNil(state.otherAccountEdits)
        serveProfile("someone.else@example.com")
        await state.refreshGoogleAccountProfileIfNeeded()
        XCTAssertEqual(state.otherAccountEdits?.count, 2)
        XCTAssertEqual(state.pendingEditCount, 1, "its own edits go on")

        state.resolveOtherAccountEdits(deleting: false)

        XCTAssertFalse(state.isSignedIn)
        XCTAssertEqual(editStore.snapshot?.accountEmail, "someone.else@example.com")
        XCTAssertEqual(editStore.snapshot?.queue.count, 1)
        XCTAssertEqual(editStore.snapshot?.kept?.map(\.accountEmail), ["me@example.com"])
        XCTAssertEqual(editStore.snapshot?.kept?.first?.queue.count, 2)
    }

    /// Google answers the next profile request with `email`.
    private func serveProfile(_ email: String) {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"email":"\#(email)","email_verified":true,"sub":"1"}"#.utf8))
        }
    }

    func testSigningOutWithTheQuestionOpenKeepsTheOtherAccountsEdits() async throws {
        _ = try await expireWithTwoEdits()
        signIn()
        saveProfile("someone.else@example.com")
        let state = makeState()
        XCTAssertEqual(state.otherAccountEdits?.count, 2)

        state.signOut()

        XCTAssertNil(state.otherAccountEdits)
        XCTAssertEqual(editStore.snapshot?.kept?.first?.queue.count, 2)
    }

    func testASignedOutLaunchKeepsTheEditsForTheirAccount() async throws {
        _ = try await expireWithTwoEdits()

        let relaunched = makeState()
        XCTAssertFalse(relaunched.isSignedIn)
        XCTAssertEqual(relaunched.pendingEditCount, 0)
        await relaunched.completeSignIn(profile: me)
        await relaunched.waitForPendingEditSync()

        let writes = await api.writes
        XCTAssertEqual(writes, bothWrites)
    }

    func testSigningBackInIsNotStuckLoadingWhenTheSyncStops() async throws {
        for error in [APIError.serverError(503, nil), .networkError(URLError(.timedOut))] {
            try await tearDown()
            try await setUp()
            let state = try await expireWithTwoEdits()
            await api.failWrite(startingWith: "update t2", with: error)

            await state.completeSignIn(profile: me)
            await state.waitForPendingEditSync()

            XCTAssertEqual(state.pendingEditCount, 2)
            XCTAssertFalse(state.isShowingInitialTaskLoad, "\(error)")
            XCTAssertNotNil(state.pendingEditStatusMessage)
        }
    }

    func testASignOutStoppedByAConflictShowsGooglesCopy() async throws {
        let state = await makeOfflineState()
        try await queueTwoEdits(in: state)
        await api.editElsewhere("t1", in: "list1", title: "Buy soy milk")
        await state.signOutAfterSync()
        await goOnline(state)
        XCTAssertEqual(state.errorMessage, "Not signed out: review conflicts first.")
        XCTAssertEqual(liveTask("t1", in: state)?.title, "Buy soy milk")

        let conflict = try XCTUnwrap(state.pendingEditConflicts.first)
        await state.resolveConflict(conflict.id, keepingMine: false)
        XCTAssertNil(state.errorMessage, "nothing left to review")
        await state.toggleTask(try XCTUnwrap(liveTask("t1", in: state)))

        let server = await api.serverTasks(in: "list1").first { $0.id == "t1" }
        XCTAssertEqual(server?.title, "Buy soy milk")
        XCTAssertEqual(server?.isCompleted, true)
    }

    func testNothingCanBeEditedWhileAccessIsBeingRevoked() async throws {
        let answer = DispatchSemaphore(value: 0)
        MockURLProtocol.requestHandler = { request in
            answer.wait()
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data())
        }
        defer { MockURLProtocol.reset() }
        let state = await makeOfflineState()
        try await queueTwoEdits(in: state)
        await state.signOutAfterSync(disconnecting: true)
        await api.setOffline(false)
        monitor.send(true)
        await waitUntil { !MockURLProtocol.requestLog.isEmpty }

        XCTAssertTrue(state.isDisconnecting)
        await state.toggleTask(try XCTUnwrap(liveTask("t3", in: state)))
        let added = await state.addTask(title: "Too late")
        XCTAssertNil(added)
        XCTAssertEqual(liveTask("t3", in: state)?.isCompleted, false, "not shown as done, since it can't be saved")
        XCTAssertEqual(state.pendingEditCount, 0)

        answer.signal()
        await waitUntil { await MainActor.run { !state.isSignedIn } }
        XCTAssertFalse(state.isSignedIn)
        XCTAssertFalse(state.isDisconnecting)
    }

    // MARK: Moves not sent yet, and temporary errors

    /// Moves t3, whose request is held before it reaches Google, then t2,
    /// still in its burst of Move commands.
    private func makeTwoUnsentMoves(in state: AppState) async throws {
        state.moveCommandSyncDelay = .seconds(60)
        await api.pause(beforeWrite: 1)
        await state.moveTask(try XCTUnwrap(liveTask("t3", in: state)), by: .top)
        await state.moveTask(try XCTUnwrap(liveTask("t2", in: state)), by: .top)
        await waitUntil { [api] in await api!.isPaused }
    }

    func testAnExpiredSessionKeepsMovesNotSentYet() async throws {
        saveProfile("me@example.com")
        let state = makeState()
        await state.loadTaskLists()
        await api.failWrite(startingWith: "move t3", with: APIError.unauthorized)
        try await makeTwoUnsentMoves(in: state)

        await api.resume()
        await waitUntil { await MainActor.run { !state.isSignedIn } }

        XCTAssertEqual(editStore.snapshot?.queue.edits.map(\.taskID), ["t3", "t2"])
        await state.completeSignIn(profile: me)
        await state.waitForPendingEditSync()
        let writes = await api.writes
        XCTAssertEqual(writes, ["move t3", "move t2"])
    }

    func testSigningOutCountsAndSendsMovesNotSentYet() async throws {
        let state = makeState()
        await state.loadTaskLists()
        try await makeTwoUnsentMoves(in: state)

        XCTAssertTrue(state.requiresSignOutConfirmation)
        XCTAssertEqual(state.unsyncedChangeCount, 2)

        let signOut = Task { await state.signOutAfterSync() }
        await api.resume()
        await signOut.value
        await state.waitForPendingEditSync()
        let writes = await api.writes
        XCTAssertEqual(writes, ["move t3", "move t2"])
        XCTAssertFalse(state.isSignedIn)
    }

    func testAMoveMadeDuringTheLastRequestIsSentBeforeSigningOut() async throws {
        let state = await makeOfflineState()
        try await queueTwoEdits(in: state)
        await state.signOutAfterSync()
        await api.pause(beforeWrite: 2)
        await api.setOffline(false)
        monitor.send(true)
        await waitUntil { [api] in await api!.isPaused }

        state.moveCommandSyncDelay = .seconds(60)
        await state.moveTask(try XCTUnwrap(liveTask("t3", in: state)), by: .top)
        await api.resume()
        await state.waitForPendingEditSync()

        let writes = await api.writes
        XCTAssertEqual(writes, bothWrites + ["move t3"])
        XCTAssertFalse(state.isSignedIn)
    }

    func testATemporaryErrorCallsTheSignOutOffAndSaysSo() async throws {
        let state = await makeOfflineState()
        try await queueTwoEdits(in: state)
        await api.setOffline(false)
        await api.failWrite(startingWith: "update t2", with: APIError.serverError(503, nil))

        await state.signOutAfterSync()
        await state.waitForPendingEditSync()

        XCTAssertNil(state.pendingSignOut)
        XCTAssertEqual(state.errorMessage, "Not signed out: Google can’t save changes now.")
        await state.syncPendingEdits()
        XCTAssertTrue(state.isSignedIn, "a later sync doesn't sign out by surprise")
        XCTAssertEqual(state.pendingEditCount, 0)
        XCTAssertNil(state.errorMessage)
    }

    // MARK: - Changes sent directly when the session expires

    private func onlineState() async -> AppState {
        saveProfile("me@example.com")
        let state = makeState()
        await state.loadTaskLists()
        await state.selectList("list2")
        await state.selectList("list1")
        return state
    }

    private func signInAgain(_ state: AppState) async {
        signIn()
        await state.completeSignIn(profile: me)
        await state.waitForPendingEditSync()
    }

    private struct DirectEdit {
        let write: String
        let make: @MainActor (AppState, AppStateSignOutWithQueueTests) async throws -> Void
        /// Whether Google has it, once.
        let isSaved: @MainActor (ServerTasksAPI) async -> Bool
    }

    /// Every kind of edit that goes straight to Google while online.
    private var directEdits: [DirectEdit] {
        [
            DirectEdit(write: "create list1 Water plants") { state, _ in
                _ = await state.addTask(title: "Water plants")
            } isSaved: { api in
                await api.serverTasks(in: "list1").filter { $0.title == "Water plants" }.count == 1
            },
            DirectEdit(write: "create list1 Oat milk under t1") { state, _ in
                _ = await state.addSubtask(title: "Oat milk", parentId: "t1")
            } isSaved: { api in
                await api.serverTasks(in: "list1").filter { $0.title == "Oat milk" }.map(\.parent) == ["t1"]
            },
            DirectEdit(write: "update t1 Buy milk completed") { state, test in
                await state.toggleTask(try XCTUnwrap(test.liveTask("t1", in: state)))
            } isSaved: { api in
                await api.serverTasks(in: "list1").filter { ["t1", "t1a"].contains($0.id) }.allSatisfy(\.isCompleted)
            },
            DirectEdit(write: "update t2 Call Sam back") { state, test in
                var task = try XCTUnwrap(test.liveTask("t2", in: state))
                task.title = "Call Sam back"
                await state.updateTask(task)
            } isSaved: { api in
                await api.serverTasks(in: "list1").first { $0.id == "t2" }?.title == "Call Sam back"
            },
            DirectEdit(write: "delete t2") { state, test in
                await state.deleteTask(try XCTUnwrap(test.liveTask("t2", in: state)))
            } isSaved: { api in
                await !api.serverTasks(in: "list1").contains { $0.id == "t2" }
            },
            DirectEdit(write: "move t1 to list2") { state, test in
                await state.moveTask(try XCTUnwrap(test.liveTask("t1", in: state)), toList: "list2")
            } isSaved: { api in
                await api.serverTasks(in: "list2").filter { ["t1", "t1a"].contains($0.id) }.count == 2
            },
            DirectEdit(write: "createList Groceries") { state, _ in
                _ = await state.createTaskList(title: "Groceries")
            } isSaved: { api in
                await api.serverLists().filter { $0.title == "Groceries" }.count == 1
            },
        ]
    }

    func testAnEditRefusedForAnExpiredSessionIsSentAfterSigningInAgain() async throws {
        for edit in directEdits {
            try await tearDown()
            try await setUp()
            let state = await onlineState()
            await api.failWrite(startingWith: edit.write, with: APIError.unauthorized)
            try await edit.make(state, self)
            XCTAssertFalse(state.isSignedIn, edit.write)
            let isAttempted = editStore.snapshot?.queue.edits.contains { $0.sendAttempted == true }
            XCTAssertEqual(isAttempted, false, "\(edit.write): refused, so Google does not have it")

            await signInAgain(state)

            let isSaved = await edit.isSaved(api)
            XCTAssertTrue(isSaved, edit.write)
            XCTAssertEqual(state.pendingEditCount, 0, edit.write)
            XCTAssertEqual(state.pendingEditConflicts, [], edit.write)
        }
    }

    /// The session ends, by another request, while an edit has no answer.
    /// Google got the edit in one round, and did not in the other.
    func testAnEditUnansweredWhenTheSessionEndsIsSavedOnce() async throws {
        for (edit, reachesGoogle) in directEdits.flatMap({ [($0, true), ($0, false)] }) {
            try await tearDown()
            try await setUp()
            let name = "\(edit.write), reaches Google: \(reachesGoogle)"
            let state = await onlineState()
            await api.pause(beforeWrite: 1)
            let making = Task { try await edit.make(state, self) }
            await waitUntil { [api] in await api!.isPaused }
            await api.failWrite(startingWith: "update t3", with: APIError.unauthorized)
            await state.toggleTask(try XCTUnwrap(liveTask("t3", in: state)))
            XCTAssertFalse(state.isSignedIn, name)

            if !reachesGoogle { await api.setOffline(true) }
            await api.resume()
            try await making.value
            await api.setOffline(false)
            await signInAgain(state)

            let isSaved = await edit.isSaved(api)
            XCTAssertTrue(isSaved, name)
            let t3 = await api.serverTasks(in: "list1").first { $0.id == "t3" }
            XCTAssertEqual(t3?.isCompleted, true, name)
            XCTAssertEqual(state.pendingEditCount, 0, name)
            XCTAssertEqual(state.pendingEditConflicts, [], name)
        }
    }

    /// The answer comes when the user is signed in again: the edit was
    /// already queued when the session ended.
    func testAnAnswerFromTheLastSessionChangesNothingInTheNext() async throws {
        let state = await onlineState()
        await api.loseReply(startingWith: "create list1 Water plants", hanging: true)
        let adding = Task { await state.addTask(title: "Water plants") }
        await waitUntil { [api] in await api!.isPaused }
        await api.failWrite(startingWith: "update t3", with: APIError.unauthorized)
        await state.toggleTask(try XCTUnwrap(liveTask("t3", in: state)))
        await signInAgain(state)

        await api.resume()
        let late = await adding.value
        await state.waitForPendingEditSync()

        XCTAssertNil(late)
        XCTAssertFalse(state.isOffline)
        let server = await api.serverTasks(in: "list1")
        XCTAssertEqual(server.filter { $0.title == "Water plants" }.count, 1)
        XCTAssertEqual(state.tasks.filter { $0.title == "Water plants" }.count, 1)
    }

    func testASubtaskRefusedForAnExpiredSessionIsCompletedAfterSigningInAgain() async throws {
        let state = await onlineState()
        await api.failWrite(startingWith: "update t1a", with: APIError.unauthorized)
        await state.toggleTask(try XCTUnwrap(liveTask("t1", in: state)))
        XCTAssertFalse(state.isSignedIn)
        XCTAssertEqual(editStore.snapshot?.queue.edits.map(\.taskID), ["t1a"], "t1 was saved")

        await signInAgain(state)

        let server = await api.serverTasks(in: "list1").filter { ["t1", "t1a"].contains($0.id) }
        XCTAssertEqual(server.map(\.isCompleted), [true, true])
        XCTAssertEqual(state.pendingEditConflicts, [])
    }

    // MARK: - Signing out with requests in flight

    func testARequestInFlightCountsAndIsWaitedForBeforeSigningOut() async throws {
        for isLost in [false, true] {
            try await tearDown()
            try await setUp()
            let state = await onlineState()
            await api.pause(beforeWrite: 1)
            let updating = Task { await state.toggleTask(try XCTUnwrap(self.liveTask("t2", in: state))) }
            await waitUntil { [api] in await api!.isPaused }

            XCTAssertTrue(state.requiresSignOutConfirmation)
            XCTAssertEqual(state.unsyncedChangeCount, 1)
            let signOut = Task { await state.signOutAfterSync() }
            await waitUntil { await MainActor.run { state.pendingSignOut != nil } }
            XCTAssertTrue(state.isSignedIn)
            XCTAssertEqual(state.pendingEditStatusMessage, "Waiting for Google to save your changes…")

            if isLost {
                await api.failWrite(
                    startingWith: "update t2",
                    with: APIError.networkError(URLError(.networkConnectionLost))
                )
            }
            await api.resume()
            try await updating.value
            await signOut.value
            await state.waitForPendingEditSync()

            let server = await api.serverTasks(in: "list1").first { $0.id == "t2" }
            XCTAssertEqual(server?.isCompleted, true, "lost first: \(isLost)")
            XCTAssertFalse(state.isSignedIn)
        }
    }

    func testAnEditRefusedWhileASignOutWaitsCallsItOff() async throws {
        let state = await onlineState()
        await api.pause(beforeWrite: 1)
        let updating = Task { await state.toggleTask(try XCTUnwrap(self.liveTask("t2", in: state))) }
        await waitUntil { [api] in await api!.isPaused }
        let signOut = Task { await state.signOutAfterSync() }
        await waitUntil { await MainActor.run { state.pendingSignOut != nil } }

        await api.failWrite(startingWith: "update t2", with: APIError.serverError(400, "Bad request"))
        await api.resume()
        try await updating.value
        await signOut.value

        XCTAssertTrue(state.isSignedIn)
        XCTAssertNil(state.pendingSignOut)
        XCTAssertEqual(state.errorMessage, "Server error 400: Bad request")
    }

    /// While the access is being revoked, a refused move ends no session of
    /// its own; waiting for the moves must still end.
    func testAMoveRefusedWhileAccessIsBeingRevokedIsNotWaitedForForever() async throws {
        let answer = DispatchSemaphore(value: 0)
        MockURLProtocol.requestHandler = { request in
            answer.wait()
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data())
        }
        defer { MockURLProtocol.reset() }
        let state = await onlineState()
        await api.pause(beforeWrite: 1)
        let moving = Task { await state.moveTask(try XCTUnwrap(self.liveTask("t3", in: state)), toParent: nil, after: nil) }
        await waitUntil { [api] in await api!.isPaused }
        let disconnecting = Task { await state.disconnectGoogleAccount() }
        await waitUntil { !MockURLProtocol.requestLog.isEmpty }
        XCTAssertTrue(state.isDisconnecting)
        await api.failWrite(startingWith: "move t3", with: APIError.unauthorized)

        await api.resume()
        try await moving.value
        await state.flushPendingMoves()

        XCTAssertTrue(state.isDisconnecting)
        answer.signal()
        await disconnecting.value
        XCTAssertFalse(state.isSignedIn)
    }

    // MARK: - A waiting sign-out whose last change is taken back

    func testTakingBackTheLastChangeFinishesTheWaitingSignOut() async throws {
        let state = await makeOfflineState()
        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))
        await state.signOutAfterSync()
        await state.waitForPendingEditSync()
        XCTAssertEqual(state.pendingSignOut, .signOut)

        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))
        await waitUntil { await MainActor.run { !state.isSignedIn } }

        XCTAssertFalse(state.isSignedIn)
        XCTAssertNil(state.pendingSignOut)
        let writes = await api.writes
        XCTAssertEqual(writes, [])
    }

    func testTakingBackTheLastChangeAfterCancellingStaysSignedIn() async throws {
        let state = await makeOfflineState()
        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))
        await state.signOutAfterSync()
        await state.waitForPendingEditSync()
        state.cancelPendingSignOut()

        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))
        await goOnline(state)

        XCTAssertTrue(state.isSignedIn)
    }

    // MARK: - A relaunch that does not know the account

    func testEditsSavedForAnotherAccountAreNotSentWhenTheRelaunchKnowsNoEmail() async throws {
        saveProfile("me@example.com")
        let first = await makeOfflineState()
        await first.toggleTask(try XCTUnwrap(liveTask("t2", in: first)))
        _ = await first.createTaskList(title: "Groceries")
        let mine = await (api.serverLists(), api.serverTasks(in: "list1"))
        try? keychain.deleteAll()
        signIn()
        cacheStore = InMemoryTaskCacheStore()
        monitor = FakeNetworkMonitor()
        await api.switchAccount(taskLists: [Self.list("other1", "Theirs")], tasksByListID: ["other1": []])
        await api.setOffline(false)

        let relaunched = makeState()
        await relaunched.loadTaskLists()
        await relaunched.waitForPendingEditSync()

        XCTAssertNil(relaunched.googleAccountProfile)
        var writes = await api.writes
        XCTAssertEqual(writes, [])
        XCTAssertEqual(relaunched.pendingEditConflicts, [], "not shown to someone else")

        // Their own account still gets them.
        relaunched.signOut()
        await api.switchAccount(taskLists: mine.0, tasksByListID: ["list1": mine.1])
        await signInAgain(relaunched)
        writes = await api.writes
        XCTAssertEqual(writes, ["update t2 Call Sam completed", "createList Groceries"])
    }

    /// Launched offline with no saved lists to tell the account by.
    func testEditsOfAnUnconfirmedAccountAreSentOnceTheConnectionReturns() async throws {
        let first = await makeOfflineState()
        try await queueTwoEdits(in: first)
        saveProfile("me@example.com")
        cacheStore = InMemoryTaskCacheStore()

        let relaunched = makeState()
        XCTAssertEqual(relaunched.pendingEditCount, 0)
        await goOnline(relaunched)
        await waitUntil { [api] in await api!.writes.count == 2 }
        await relaunched.waitForPendingEditSync()

        let writes = await api.writes
        XCTAssertEqual(writes, bothWrites)
    }

    func testAnOfflineRelaunchWithoutAnEmailShowsAndSendsItsQueue() async throws {
        let first = await makeOfflineState()
        try await queueTwoEdits(in: first)
        await waitUntil { [cacheStore] in cacheStore!.snapshot?.tasksByListID["list1"]?.contains { $0.isCompleted } == true }

        let relaunched = makeState()
        XCTAssertEqual(relaunched.pendingEditCount, 2)
        XCTAssertEqual(relaunched.pendingEditStatusMessage, "Offline. 2 changes will sync when you're back online.")
        await goOnline(relaunched)

        let writes = await api.writes
        XCTAssertEqual(writes, bothWrites)
    }
}
