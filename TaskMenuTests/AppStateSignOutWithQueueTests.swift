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
        XCTAssertEqual(
            state.errorMessage,
            "Not signed out: 1 change conflicts with an edit made elsewhere. Review it first."
        )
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
        XCTAssertEqual(
            state.errorMessage,
            "Not signed out: 1 change conflicts with an edit made elsewhere. Review it first."
        )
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
}
