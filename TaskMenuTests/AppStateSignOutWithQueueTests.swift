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

    func testTheKeptQueueIsDroppedWhenAnotherAccountSignsIn() async throws {
        saveProfile("me@example.com")
        let state = await makeOfflineState()
        try await queueTwoEdits(in: state)
        await api.failWrite(startingWith: "update t2", with: APIError.unauthorized)
        await goOnline(state)

        await state.completeSignIn(profile: GoogleAccountProfile(email: "someone.else@example.com"))
        await state.waitForPendingEditSync()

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

        await api.switchAccount(taskLists: mine.0, tasksByListID: ["list1": mine.1])
        await state.completeSignIn(profile: me)
        await state.waitForPendingEditSync()

        let writes = await api.writes
        XCTAssertEqual(writes, [])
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
}
