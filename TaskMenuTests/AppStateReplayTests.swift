import XCTest
@testable import TaskMenu

/// Sending the offline edit queue once the connection returns: order,
/// progress, temporary ids, conflicts with changes made elsewhere and how
/// the user settles them, errors part-way, crash safety, a single replay at
/// a time, and sign-out during a replay.
@MainActor
final class AppStateReplayTests: OfflineEditTestCase {
    private func completeOffline(_ id: String, in state: AppState) async throws {
        await state.toggleTask(try XCTUnwrap(liveTask(id, in: state)))
    }

    private func renameOffline(_ id: String, to title: String, in state: AppState) async throws {
        var task = try XCTUnwrap(liveTask(id, in: state))
        task.title = title
        await state.updateTask(task)
    }

    func testReturningOnlineReplaysInOrderThenReloadsFromGoogle() async throws {
        let state = await makeOfflineState()
        try await completeOffline("t2", in: state)
        await state.deleteTask(try XCTUnwrap(liveTask("t3", in: state)))
        try await renameOffline("t1", to: "Buy oat milk", in: state)

        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["update t2 Call Sam completed", "delete t3", "update t1 Buy oat milk"])
        XCTAssertEqual(state.pendingEditCount, 0)
        XCTAssertFalse(state.isOffline)
        XCTAssertNil(state.pendingEditStatusMessage)
        XCTAssertNil(state.pendingEditSyncProgress)
        XCTAssertEqual(editStore.snapshot?.queue.count ?? 0, 0)
        let serverTitles = await api.serverTasks(in: "list1").map(\.title)
        XCTAssertEqual(state.tasks.map(\.title), serverTitles)
    }

    func testProgressStepsThroughTheQueue() async throws {
        let state = await makeOfflineState()
        try await completeOffline("t2", in: state)
        try await completeOffline("t3", in: state)
        try await renameOffline("t1", to: "Buy oat milk", in: state)
        await api.pause(beforeWrite: 2)

        await api.setOffline(false)
        monitor.send(true)
        await waitUntil { [api] in await api!.isPaused }

        XCTAssertEqual(state.pendingEditSyncProgress, PendingEditSyncProgress(completed: 1, total: 3))
        XCTAssertEqual(state.pendingEditStatusMessage, "Syncing 2 of 3 changes…")
        XCTAssertEqual(editStore.snapshot?.queue.count, 2, "a confirmed edit leaves the saved queue at once")

        await api.resume()
        await state.waitForPendingEditSync()
        XCTAssertNil(state.pendingEditSyncProgress)
    }

    func testATaskCreatedOfflineIsMovedUsingItsRealID() async throws {
        let state = await makeOfflineState()
        let createdResult = await state.addTask(title: "Water plants")
        let created = try XCTUnwrap(createdResult)
        await state.moveTask(try XCTUnwrap(liveTask(created.id, in: state)), toParent: nil, after: "t1")

        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["create list1 Water plants", "move srv-1 after t1"])
        XCTAssertFalse(state.tasks.contains { PendingEditQueue.isTemporaryID($0.id) })
    }

    func testASubtaskOfAnOfflineTaskLandsUnderTheRealParent() async throws {
        let state = await makeOfflineState()
        let parentResult = await state.addTask(title: "Trip")
        let parent = try XCTUnwrap(parentResult)
        _ = await state.addSubtask(title: "Pack", parentId: parent.id)

        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["create list1 Trip", "create list1 Pack under srv-1"])
        XCTAssertEqual(state.subtasks(of: "srv-1").map(\.title), ["Pack"])
    }

    func testAListCreatedOfflineIsCreatedBeforeItsTasks() async throws {
        let state = await makeOfflineState()
        _ = await state.createTaskList(title: "Groceries")
        _ = await state.addTask(title: "Eggs")

        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["createList Groceries", "create srv-list-1 Eggs"])
        XCTAssertEqual(state.selectedListId, "srv-list-1")
        XCTAssertEqual(state.tasks.map(\.title), ["Eggs"])
    }

    func testATaskChangedElsewhereBecomesAConflictInsteadOfBeingOverwritten() async throws {
        let state = await makeOfflineState()
        try await renameOffline("t1", to: "Buy oat milk", in: state)
        try await completeOffline("t2", in: state)
        await api.editElsewhere("t1", in: "list1", title: "Buy soy milk")

        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["update t2 Call Sam completed"])
        XCTAssertEqual(state.pendingEditCount, 0)
        let conflict = try XCTUnwrap(state.pendingEditConflicts.first)
        XCTAssertEqual(state.pendingEditConflicts.count, 1)
        XCTAssertEqual(conflict.reason, .changedElsewhere)
        XCTAssertEqual(conflict.serverTask?.title, "Buy soy milk")
        XCTAssertEqual(conflict.title, "Buy oat milk")
        XCTAssertEqual(state.pendingEditStatusMessage, "1 change conflicts with an edit made elsewhere.")
        XCTAssertEqual(liveTask("t1", in: state)?.title, "Buy soy milk")
        XCTAssertEqual(editStore.snapshot?.conflicts.count, 1)
        XCTAssertTrue(state.requiresSignOutConfirmation)
    }

    func testKeepingMineSendsTheEditAnyway() async throws {
        let state = await makeOfflineState()
        try await renameOffline("t1", to: "Buy oat milk", in: state)
        await api.editElsewhere("t1", in: "list1", title: "Buy soy milk")
        await goOnline(state)
        let conflict = try XCTUnwrap(state.pendingEditConflicts.first)

        await state.resolveConflict(conflict.id, keepingMine: true)

        let writes = await api.writes
        XCTAssertEqual(writes, ["update t1 Buy oat milk"])
        XCTAssertEqual(state.pendingEditConflicts, [])
        XCTAssertEqual(liveTask("t1", in: state)?.title, "Buy oat milk")
        XCTAssertNil(state.pendingEditStatusMessage)
    }

    func testKeepingGooglesDiscardsTheEdit() async throws {
        let state = await makeOfflineState()
        try await renameOffline("t1", to: "Buy oat milk", in: state)
        await api.editElsewhere("t1", in: "list1", title: "Buy soy milk")
        await goOnline(state)
        let conflict = try XCTUnwrap(state.pendingEditConflicts.first)

        await state.resolveConflict(conflict.id, keepingMine: false)

        let writes = await api.writes
        XCTAssertEqual(writes, [])
        XCTAssertEqual(state.pendingEditConflicts, [])
        XCTAssertEqual(editStore.snapshot?.conflicts.count ?? 0, 0)
        XCTAssertEqual(liveTask("t1", in: state)?.title, "Buy soy milk")
    }

    func testKeepingMineForATaskDeletedElsewhereCreatesItAgain() async throws {
        let state = await makeOfflineState()
        try await renameOffline("t2", to: "Call Sam back", in: state)
        await api.deleteElsewhere("t2", in: "list1")
        await goOnline(state)
        let conflict = try XCTUnwrap(state.pendingEditConflicts.first)
        XCTAssertEqual(conflict.reason, .deletedElsewhere)

        await state.resolveConflict(conflict.id, keepingMine: true)

        let writes = await api.writes
        XCTAssertEqual(writes, ["create list1 Call Sam back"])
        XCTAssertTrue(state.tasks.contains { $0.title == "Call Sam back" })
    }

    func testADeleteOfATaskAlreadyDeletedElsewhereCountsAsDone() async throws {
        let state = await makeOfflineState()
        await state.deleteTask(try XCTUnwrap(liveTask("t2", in: state)))
        await api.deleteElsewhere("t2", in: "list1")

        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, [])
        XCTAssertEqual(state.pendingEditConflicts, [])
        XCTAssertEqual(state.pendingEditCount, 0)
    }

    func testAnEditFollowingItsOwnMoveIsNotAConflict() async throws {
        let state = await makeOfflineState()
        await state.moveTask(try XCTUnwrap(liveTask("t3", in: state)), toParent: nil, after: nil)
        try await renameOffline("t3", to: "Book flights to Lisbon", in: state)

        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["move t3", "update t3 Book flights to Lisbon"])
        XCTAssertEqual(state.pendingEditConflicts, [])
    }

    func testANetworkErrorPartWayStopsAndKeepsTheRest() async throws {
        let state = await makeOfflineState()
        try await completeOffline("t2", in: state)
        try await completeOffline("t3", in: state)
        try await renameOffline("t1", to: "Buy oat milk", in: state)
        await api.failWrite(startingWith: "update t3", with: APIError.networkError(URLError(.networkConnectionLost)))

        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["update t2 Call Sam completed"])
        XCTAssertEqual(state.pendingEditCount, 2)
        XCTAssertTrue(state.isOffline)
        XCTAssertEqual(state.pendingEditStatusMessage, "Offline. 2 changes will sync when you're back online.")
        XCTAssertEqual(liveTask("t3", in: state)?.isCompleted, true)
    }

    func testAnotherErrorDropsThatEditReportsItAndContinues() async throws {
        let state = await makeOfflineState()
        try await completeOffline("t2", in: state)
        try await completeOffline("t3", in: state)
        await api.failWrite(startingWith: "update t2", with: APIError.serverError(400, "Invalid value"))

        await goOnline(state)

        let writes = await api.writes
        XCTAssertEqual(writes, ["update t3 Book flights completed"])
        XCTAssertEqual(state.pendingEditCount, 0)
        let conflict = try XCTUnwrap(state.pendingEditConflicts.first)
        guard case .failed = conflict.reason else {
            return XCTFail("Expected a failed edit, got \(conflict.reason)")
        }
    }

    // Case 8 (#30 review): a temporary error at Google (5xx, 429) keeps the
    // edit and those after it queued, in order, for the next try.
    func testAServerErrorKeepsTheEditQueuedForALaterTry() async throws {
        let state = await makeOfflineState()
        try await completeOffline("t2", in: state)
        try await completeOffline("t3", in: state)
        await api.failWrite(startingWith: "update t2", with: APIError.serverError(503, "Backend error"))

        await goOnline(state)

        var writes = await api.writes
        XCTAssertEqual(writes, [])
        XCTAssertEqual(state.pendingEditCount, 2)
        XCTAssertEqual(state.pendingEditConflicts.count, 0)

        // The next refresh (opening the menu) tries again.
        await state.loadTaskLists()
        await state.waitForPendingEditSync()

        writes = await api.writes
        XCTAssertEqual(writes, ["update t2 Call Sam completed", "update t3 Book flights completed"])
        XCTAssertEqual(state.pendingEditCount, 0)
        XCTAssertEqual(state.pendingEditConflicts.count, 0)
    }

    func testRateLimitingKeepsTheEditQueuedForALaterTry() async throws {
        let state = await makeOfflineState()
        try await completeOffline("t2", in: state)
        await api.failWrite(startingWith: "update t2", with: APIError.serverError(429, "Rate Limit Exceeded"))

        await goOnline(state)

        XCTAssertEqual(state.pendingEditCount, 1)
        XCTAssertEqual(state.pendingEditConflicts.count, 0)

        await state.loadTaskLists()
        await state.waitForPendingEditSync()

        let writes = await api.writes
        XCTAssertEqual(writes, ["update t2 Call Sam completed"])
        XCTAssertEqual(state.pendingEditCount, 0)
    }

    func testOnlyOneReplayRunsAtATime() async throws {
        let state = await makeOfflineState()
        try await completeOffline("t2", in: state)
        try await completeOffline("t3", in: state)
        await api.setOffline(false)

        async let first: Void = state.syncPendingEdits()
        async let second: Void = state.syncPendingEdits()
        _ = await (first, second)
        await state.waitForPendingEditSync()

        let writes = await api.writes
        XCTAssertEqual(writes, ["update t2 Call Sam completed", "update t3 Book flights completed"])
    }

    func testOpeningThePopoverRetriesWhenThePathLooksFine() async throws {
        let state = makeState()
        await state.loadTaskLists()
        await api.setOffline(true)
        try await completeOffline("t2", in: state)
        XCTAssertEqual(state.pendingEditCount, 1)
        await api.setOffline(false)

        await state.refreshForMenuPresentation()
        await state.waitForPendingEditSync()

        let writes = await api.writes
        XCTAssertEqual(writes, ["update t2 Call Sam completed"])
        XCTAssertEqual(state.pendingEditCount, 0)
    }

    func testSigningOutDuringAReplayStopsIt() async throws {
        let state = await makeOfflineState()
        try await completeOffline("t2", in: state)
        try await completeOffline("t3", in: state)
        try await renameOffline("t1", to: "Buy oat milk", in: state)
        await api.pause(beforeWrite: 2)
        await api.setOffline(false)
        monitor.send(true)
        await waitUntil { [api] in await api!.isPaused }

        state.signOut()
        await api.resume()
        await state.waitForPendingEditSync()

        let writes = await api.writes
        XCTAssertEqual(
            writes,
            ["update t2 Call Sam completed", "update t3 Book flights completed"],
            "the request already in flight may land; nothing after it"
        )
        XCTAssertNil(editStore.snapshot)
        XCTAssertEqual(state.pendingEditCount, 0)
    }

    // MARK: - Second #30 review

    func testAUsageLimitSentAsA403KeepsTheEditQueued() async throws {
        let state = await makeOfflineState()
        try await completeOffline("t2", in: state)
        try await completeOffline("t3", in: state)
        await api.failWrite(startingWith: "update t2", with: APIError.serverError(403, """
        {"error": {"code": 403, "message": "Rate Limit Exceeded",
         "errors": [{"domain": "usageLimits", "reason": "rateLimitExceeded", "message": "Rate Limit Exceeded"}]}}
        """))

        await goOnline(state)

        XCTAssertEqual(state.pendingEditCount, 2)
        XCTAssertEqual(state.pendingEditConflicts.count, 0)
        await state.syncPendingEdits()
        let writes = await api.writes
        XCTAssertEqual(writes, ["update t2 Call Sam completed", "update t3 Book flights completed"])
    }

    func testAnother403StillGoesToReview() async throws {
        let state = await makeOfflineState()
        try await completeOffline("t2", in: state)
        await api.failWrite(startingWith: "update t2", with: APIError.serverError(403, """
        {"error": {"code": 403, "message": "Forbidden", "errors": [{"domain": "global", "reason": "forbidden"}]}}
        """))

        await goOnline(state)

        XCTAssertEqual(state.pendingEditCount, 0)
        XCTAssertEqual(state.pendingEditConflicts.count, 1)
    }

    func testAServerErrorIsShownUntilTheEditIsSent() async throws {
        let state = await makeOfflineState()
        try await completeOffline("t2", in: state)
        await api.failWrite(startingWith: "update t2", with: APIError.serverError(503, "Backend error"))

        await goOnline(state)
        XCTAssertNotNil(state.errorMessage, "the app says why lists stop refreshing")

        await state.syncPendingEdits()
        XCTAssertEqual(state.pendingEditCount, 0)
        XCTAssertNil(state.errorMessage)
    }

    func testAnEditGoogleKeepsFailingIsSetAsideSoTheRestIsSent() async throws {
        let clock = TestClock()
        let state = makeState(currentDate: { clock.now })
        await state.loadTaskLists()
        await api.setOffline(true)
        monitor.send(false)
        try await completeOffline("t2", in: state)
        try await completeOffline("t3", in: state)
        await api.setOffline(false)
        monitor.send(true)

        // Three tries within a minute change nothing: Google may be down.
        for _ in 1...3 {
            await api.failWrite(startingWith: "update t2", with: APIError.serverError(500, "Internal error"))
            await state.syncPendingEdits()
        }
        XCTAssertEqual(state.pendingEditCount, 2)

        clock.advance(by: 2 * 60 * 60)
        await api.failWrite(startingWith: "update t2", with: APIError.serverError(500, "Internal error"))
        await state.syncPendingEdits()

        let writes = await api.writes
        XCTAssertEqual(writes, ["update t3 Book flights completed"])
        XCTAssertEqual(state.pendingEditCount, 0)
        XCTAssertEqual(state.pendingEditConflicts.map(\.edit.taskID), ["t2"])
    }

    func testKeepingMineForACompletedTaskDeletedElsewhereCreatesItCompleted() async throws {
        let state = await makeOfflineState()
        try await completeOffline("t2", in: state)
        await api.deleteElsewhere("t2", in: "list1")
        await goOnline(state)
        let conflict = try XCTUnwrap(state.pendingEditConflicts.first)

        await state.resolveConflict(conflict.id, keepingMine: true)

        let server = await api.serverTasks(in: "list1").filter { $0.title == "Call Sam" }
        XCTAssertEqual(server.map(\.isCompleted), [true])
        XCTAssertEqual(state.pendingEditCount, 0)
        XCTAssertEqual(state.pendingEditConflicts, [])
    }

    func testKeepingMineTwiceAfterALostReplyCreatesTheTaskOnce() async throws {
        let state = await makeOfflineState()
        try await renameOffline("t2", to: "Call Sam back", in: state)
        await api.deleteElsewhere("t2", in: "list1")
        await goOnline(state)
        let conflict = try XCTUnwrap(state.pendingEditConflicts.first)
        await api.loseReply(startingWith: "create list1 Call Sam back")

        await state.resolveConflict(conflict.id, keepingMine: true)
        await state.resolveConflict(conflict.id, keepingMine: true)

        let server = await api.serverTasks(in: "list1").filter { $0.title == "Call Sam back" }
        XCTAssertEqual(server.map(\.id), ["srv-1"])
        XCTAssertEqual(state.pendingEditConflicts, [])
    }

    /// The task stays queued after the lost reply, so a refresh cannot hide
    /// from the retry that Google already has it.
    func testKeepingMineAfterALostReplyFinishesAtTheNextSync() async throws {
        let state = await makeOfflineState()
        try await completeOffline("t2", in: state)
        await api.deleteElsewhere("t2", in: "list1")
        await goOnline(state)
        let conflict = try XCTUnwrap(state.pendingEditConflicts.first)
        await api.loseReply(startingWith: "create list1 Call Sam")

        await state.resolveConflict(conflict.id, keepingMine: true)
        XCTAssertEqual(state.pendingEditCount, 1)
        XCTAssertTrue(state.tasks.contains { $0.title == "Call Sam" && $0.isCompleted })

        await state.refreshForMenuPresentation()

        let server = await api.serverTasks(in: "list1").filter { $0.title == "Call Sam" }
        XCTAssertEqual(server.map(\.id), ["srv-1"])
        XCTAssertEqual(server.map(\.isCompleted), [true])
        XCTAssertEqual(state.pendingEditCount, 0)
        XCTAssertEqual(state.pendingEditConflicts, [])
    }

    func testASubtaskIsNotSentWhenItsParentCouldNotBeCreatedAndCanBeRetried() async throws {
        let state = await makeOfflineState()
        let maybeParent = await state.addTask(title: "Trip")
        let parent = try XCTUnwrap(maybeParent)
        _ = await state.addSubtask(title: "Pack", parentId: parent.id)
        await api.failWrite(startingWith: "create list1 Trip", with: APIError.serverError(400, "Invalid value"))

        await goOnline(state)

        var writes = await api.writes
        XCTAssertEqual(writes, [])
        XCTAssertEqual(state.pendingEditConflicts.map(\.title), ["Trip", "Pack"])

        // Trying the parent again gives its subtask the real id to go under.
        for title in ["Trip", "Pack"] {
            let conflict = try XCTUnwrap(state.pendingEditConflicts.first { $0.title == title })
            await state.resolveConflict(conflict.id, keepingMine: true)
        }
        writes = await api.writes
        XCTAssertEqual(writes, ["create list1 Trip", "create list1 Pack under srv-1"])
        XCTAssertEqual(state.pendingEditConflicts, [])
    }

    // MARK: - A subtask moved out of a parent that is then deleted

    /// The parent is one Google has, then one created offline as well.
    func testANewSubtaskMovedOutOfItsParentSurvivesTheParentsDelete() async throws {
        for isNewParent in [false, true] {
            try await tearDown()
            try await setUp()
            let state = await makeOfflineState()
            var parentID = "t1"
            if isNewParent {
                let made = await state.addTask(title: "Trip")
                parentID = try XCTUnwrap(made).id
            }
            let made = await state.addSubtask(title: "Pack", parentId: parentID)
            await state.moveTask(try XCTUnwrap(made), toParent: nil, after: nil)
            await state.deleteTask(try XCTUnwrap(liveTask(parentID, in: state)))

            await goOnline(state)

            let server = await api.serverTasks(in: "list1")
            XCTAssertEqual(server.filter { $0.title == "Pack" }.map(\.parent), [nil], "new parent: \(isNewParent)")
            XCTAssertFalse(server.contains { $0.id == "t1" && !isNewParent || $0.title == "Trip" })
            XCTAssertEqual(state.tasks.filter { $0.title == "Pack" }.count, 1)
            XCTAssertEqual(state.pendingEditConflicts, [])
        }
    }

    // MARK: - Keep Mine sends only what you changed

    func testKeepingMineKeepsTheFieldsOnlyTheOtherDeviceChanged() async throws {
        let state = await makeOfflineState()
        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))
        await api.changeElsewhere("t2", in: "list1") { $0.notes = "Ask about Friday" }
        await goOnline(state)
        let conflict = try XCTUnwrap(state.pendingEditConflicts.first)
        // Changed once more before the answer.
        await api.changeElsewhere("t2", in: "list1") { $0.due = "2026-12-30T00:00:00.000Z" }

        await state.resolveConflict(conflict.id, keepingMine: true)

        let server = await api.serverTasks(in: "list1").first { $0.id == "t2" }
        XCTAssertEqual(server?.isCompleted, true)
        XCTAssertEqual(server?.notes, "Ask about Friday")
        XCTAssertEqual(server?.due, "2026-12-30T00:00:00.000Z")
        XCTAssertEqual(state.pendingEditConflicts, [])
    }

    func testKeepingMineOfATaskDeletedSinceTheConflictOffersToAddItAgain() async throws {
        let state = await makeOfflineState()
        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))
        await api.changeElsewhere("t2", in: "list1") { $0.notes = "Ask about Friday" }
        await goOnline(state)
        let conflict = try XCTUnwrap(state.pendingEditConflicts.first)
        await api.deleteElsewhere("t2", in: "list1")

        await state.resolveConflict(conflict.id, keepingMine: true)

        XCTAssertEqual(state.pendingEditConflicts.map(\.reason), [.deletedElsewhere])
        XCTAssertEqual(state.pendingEditConflicts.map(\.id), [conflict.id])
    }

    // MARK: Deadlines

    private let deadline = TaskDeadline(year: 2027, month: 1, day: 9)
    private let otherDeadline = TaskDeadline(year: 2027, month: 2, day: 1)

    private func task(_ id: String, in state: AppState) throws -> TaskItem {
        try XCTUnwrap(state.tasks.first { $0.id == id })
    }

    private func serverTask(_ id: String) async throws -> TaskItem {
        let tasks = await api.serverTasks(in: "list1")
        return try XCTUnwrap(tasks.first { $0.id == id })
    }

    func testDeadlineSetOfflineShowsAtOnceAndReachesGoogle() async throws {
        let state = await makeOfflineState()
        var edited = try task("t2", in: state)
        edited.deadline = deadline
        let outcome = await state.updateTask(edited, changesDeadline: true)

        XCTAssertEqual(outcome, .saved)
        XCTAssertEqual(try task("t2", in: state).deadline, deadline)
        XCTAssertEqual(state.pendingEditCount, 1)

        await goOnline(state)
        let saved = try await serverTask("t2")
        XCTAssertEqual(saved.deadline, deadline)
        XCTAssertEqual(state.pendingEditCount, 0)
        XCTAssertTrue(state.pendingEditConflicts.isEmpty)
    }

    func testDeadlineClearedOfflineIsClearedOnGoogle() async throws {
        await api.changeElsewhere("t2", in: "list1", updated: ServerTasksAPI.baseUpdated) {
            $0.deadline = TaskDeadline(year: 2027, month: 1, day: 9)
        }
        let state = await makeOfflineState()
        var edited = try task("t2", in: state)
        edited.deadline = nil
        await state.updateTask(edited, changesDeadline: true)
        await goOnline(state)

        let saved = try await serverTask("t2")
        XCTAssertNil(saved.deadline)
    }

    func testAnOfflineTitleChangeLeavesTheDeadlineAlone() async throws {
        await api.changeElsewhere("t2", in: "list1", updated: ServerTasksAPI.baseUpdated) {
            $0.deadline = TaskDeadline(year: 2027, month: 1, day: 9)
        }
        let state = await makeOfflineState()
        // An editor's older copy, from before the deadline was set.
        var edited = try task("t2", in: state)
        edited.title = "Call Sam back"
        edited.deadline = nil
        await state.updateTask(edited)
        XCTAssertEqual(try task("t2", in: state).deadline, deadline)
        await goOnline(state)

        let saved = try await serverTask("t2")
        XCTAssertEqual(saved.title, "Call Sam back")
        XCTAssertEqual(saved.deadline, deadline)
    }

    func testDeadlineOnATaskCreatedOfflineReachesGoogle() async throws {
        let state = await makeOfflineState()
        await state.addTask(title: "New")
        var created = try XCTUnwrap(state.tasks.first { $0.title == "New" })
        created.deadline = deadline
        await state.updateTask(created, changesDeadline: true)
        await goOnline(state)

        let tasks = await api.serverTasks(in: "list1").filter { $0.title == "New" }
        XCTAssertEqual(tasks.map(\.deadline), [deadline])
        XCTAssertEqual(state.pendingEditCount, 0)
    }

    func testDeadlineChangedElsewhereIsAskedAbout() async throws {
        let state = await makeOfflineState()
        var edited = try task("t2", in: state)
        edited.deadline = deadline
        await state.updateTask(edited, changesDeadline: true)
        await api.changeElsewhere("t2", in: "list1") { $0.deadline = TaskDeadline(year: 2027, month: 2, day: 1) }
        await goOnline(state)

        let conflict = try XCTUnwrap(state.pendingEditConflicts.first)
        XCTAssertEqual(conflict.reason, .changedElsewhere)
        XCTAssertEqual(conflict.changeDescription, "Deadline changed")
        var saved = try await serverTask("t2")
        XCTAssertEqual(saved.deadline, otherDeadline)

        await state.resolveConflict(conflict.id, keepingMine: true)
        saved = try await serverTask("t2")
        XCTAssertEqual(saved.deadline, deadline)
        XCTAssertTrue(state.pendingEditConflicts.isEmpty)
    }

    func testRefusedDeadlineKeepsTheOtherOfflineChanges() async throws {
        let state = await makeOfflineState()
        var edited = try task("t2", in: state)
        edited.title = "Call Sam back"
        edited.deadline = deadline
        await state.updateTask(edited, changesDeadline: true)
        await api.refuseDeadlines()
        await goOnline(state)

        let saved = try await serverTask("t2")
        XCTAssertEqual(saved.title, "Call Sam back")
        XCTAssertNil(saved.deadline)
        let conflict = try XCTUnwrap(state.pendingEditConflicts.first)
        XCTAssertEqual(state.pendingEditConflicts.count, 1)
        XCTAssertEqual(conflict.reason, .failed(message: "Repeating tasks can't have a deadline."))
        XCTAssertEqual(conflict.changeDescription, "Deadline changed", "Only the deadline is left")
    }

    func testKeepingMineWithARefusedDeadlineLeavesOnlyTheDeadline() async throws {
        let state = await makeOfflineState()
        var edited = try task("t2", in: state)
        edited.title = "Call Sam back"
        edited.deadline = deadline
        await state.updateTask(edited, changesDeadline: true)
        await api.changeElsewhere("t2", in: "list1") { $0.notes = "Ask about Friday" }
        await api.refuseDeadlines()
        await goOnline(state)
        let id = try XCTUnwrap(state.pendingEditConflicts.first?.id)
        await state.resolveConflict(id, keepingMine: true)

        let saved = try await serverTask("t2")
        XCTAssertEqual(saved.title, "Call Sam back")
        XCTAssertEqual(saved.notes, "Ask about Friday")
        XCTAssertEqual(state.pendingEditConflicts.map(\.changeDescription), ["Deadline changed"])
        XCTAssertEqual(state.errorMessage, "Repeating tasks can't have a deadline.")
    }

    func testDeadlineWhoseRequestLosesTheConnectionIsQueued() async throws {
        let state = makeState()
        await state.loadTaskLists()
        await api.setOffline(true)
        var edited = try task("t2", in: state)
        edited.deadline = deadline
        let outcome = await state.updateTask(edited, changesDeadline: true)

        XCTAssertEqual(outcome, .saved)
        XCTAssertEqual(try task("t2", in: state).deadline, deadline)
        monitor.send(false)
        await goOnline(state)
        let saved = try await serverTask("t2")
        XCTAssertEqual(saved.deadline, deadline)
    }


    // MARK: Another device changed the same tasks

    private func saveGooglesTasks() async {
        cacheStore.snapshot = TaskCacheSnapshot(
            accountEmail: nil,
            savedAt: Date().addingTimeInterval(-8 * 3600),
            taskLists: await api.serverLists(),
            tasksByListID: ["list1": await api.serverTasks(in: "list1")]
        )
    }

    /// Launch shows the saved copy; the user opens a task in the editor; the
    /// launch fetch lands with the phone's notes; the user renames and saves.
    func testEditorOpenedOnTheSavedCopyDoesNotWipeThePhonesNotes() async throws {
        await saveGooglesTasks()
        await api.changeElsewhere("t2", in: "list1") { $0.notes = "Number is 555-0100" }
        let state = makeState()
        XCTAssertNotNil(state.savedTasksDate)

        let done = expectation(description: "editor closed")
        let editor = TaskDetailAppKitViewController(appState: state, task: try XCTUnwrap(liveTask("t2", in: state))) {
            done.fulfill()
        }
        _ = editor.view
        await state.bootstrapSignedInState()
        XCTAssertEqual(liveTask("t2", in: state)?.notes, "Number is 555-0100", "precondition: the fetch landed")

        editor.titleField.stringValue = "Call Sam today"
        editor.saveTask()
        await fulfillment(of: [done], timeout: 5)
        await state.syncPendingEdits()

        let server = await api.serverTasks(in: "list1").first { $0.id == "t2" }
        XCTAssertTrue(
            server?.notes == "Number is 555-0100" || !state.pendingEditConflicts.isEmpty,
            "the phone's notes were replaced by \(String(describing: server?.notes)) without a question"
        )
    }

    /// The same with an edit waiting: the editor is open while the queue
    /// syncs and the lists reload.
    func testEditorOpenDuringTheSyncDoesNotWipeThePhonesNotes() async throws {
        let state = await makeOfflineState()
        await state.toggleTask(try XCTUnwrap(liveTask("t3", in: state)))
        await api.changeElsewhere("t2", in: "list1") { $0.notes = "Number is 555-0100" }
        let done = expectation(description: "editor closed")
        let editor = TaskDetailAppKitViewController(appState: state, task: try XCTUnwrap(liveTask("t2", in: state))) {
            done.fulfill()
        }
        _ = editor.view
        await goOnline(state)

        editor.titleField.stringValue = "Call Sam today"
        editor.saveTask()
        await fulfillment(of: [done], timeout: 5)
        await state.syncPendingEdits()

        let server = await api.serverTasks(in: "list1").first { $0.id == "t2" }
        XCTAssertTrue(
            server?.notes == "Number is 555-0100" || !state.pendingEditConflicts.isEmpty,
            "the phone's notes were replaced by \(String(describing: server?.notes)) without a question"
        )
    }

    /// App left running offline; back online with nothing queued; a click
    /// before the first fetch.
    func testAClickAfterAnOfflineSpellDoesNotWipeThePhonesNotes() async throws {
        let state = await makeOfflineState()
        await api.changeElsewhere("t2", in: "list1") { $0.notes = "Number is 555-0100" }
        await goOnline(state)

        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))
        await state.syncPendingEdits()

        let server = await api.serverTasks(in: "list1").first { $0.id == "t2" }
        XCTAssertTrue(
            server?.notes == "Number is 555-0100" || !state.pendingEditConflicts.isEmpty,
            "the phone's notes were replaced by \(String(describing: server?.notes)) without a question"
        )
    }

    /// Deleting a parent offline takes a subtask the phone added since.
    func testDeletingAParentAsksWhenThePhoneAddedASubtask() async throws {
        let state = await makeOfflineState()
        _ = try await addOnPhone("Oat milk, 2 litres", under: "t1")
        await state.deleteTask(try XCTUnwrap(liveTask("t1", in: state)))
        await goOnline(state)

        let left = await api.serverTasks(in: "list1").map(\.title)
        XCTAssertTrue(
            left.contains("Oat milk, 2 litres") || !state.pendingEditConflicts.isEmpty,
            "the phone's new subtask was deleted without a question; Google has \(left)"
        )
    }

    /// Deleting a parent offline takes a subtask the phone changed since.
    func testDeletingAParentAsksWhenThePhoneChangedItsSubtask() async throws {
        let state = await makeOfflineState()
        await api.editElsewhere("t1a", in: "list1", title: "Whole milk for the party, ask Ana first")
        await state.deleteTask(try XCTUnwrap(liveTask("t1", in: state)))
        await goOnline(state)

        let left = await api.serverTasks(in: "list1").map(\.id)
        XCTAssertTrue(
            left.contains("t1a") || !state.pendingEditConflicts.isEmpty,
            "the subtask the phone changed was deleted without a question; Google has \(left)"
        )
    }

    private func addOnPhone(_ title: String, under parent: String?) async throws -> TaskItem {
        await api.setOffline(false)
        let task = try await api.createTask(listId: "list1", title: title, notes: nil, due: nil, parentId: parent)
        await api.setOffline(true)
        return task
    }

    private func moveOnPhone(_ taskID: String) async throws {
        await api.setOffline(false)
        _ = try await api.moveTask(listId: "list1", taskId: taskID, parentId: nil, previousTaskId: nil, destinationListId: "list2")
        await api.setOffline(true)
    }

    private func copies(titled titles: Set<String>) async -> [String] {
        let all = await api.serverTasks(in: "list1") + api.serverTasks(in: "list2")
        return all.filter { titles.contains($0.title) }.map { "\($0.id) \($0.title)" }
    }

    func testKeepingMineOfATaskThePhoneMovedDoesNotDuplicateIt() async throws {
        let state = await makeOfflineState()
        var task = try XCTUnwrap(liveTask("t2", in: state))
        task.title = "Call Sam today"
        await state.updateTask(task)
        try await moveOnPhone("t2")
        await goOnline(state)
        for conflict in state.pendingEditConflicts {
            await state.resolveConflict(conflict.id, keepingMine: true)
        }

        let found = await copies(titled: ["Call Sam", "Call Sam today"])
        XCTAssertEqual(found.count, 1, "one task became \(found)")
    }

    func testDeletingATaskThePhoneMovedIsNotSilentlyDropped() async throws {
        let state = await makeOfflineState()
        await state.deleteTask(try XCTUnwrap(liveTask("t2", in: state)))
        try await moveOnPhone("t2")
        await goOnline(state)

        let found = await copies(titled: ["Call Sam"])
        XCTAssertTrue(found.isEmpty || !state.pendingEditConflicts.isEmpty, "the delete vanished; Google still has \(found)")
    }

    /// Google keeps `updated` when a task is nested (measured, see
    /// `ServerTasksAPI.setStampsMoves`), so the replay sees no change.
    func testReorderingATaskThePhoneNestedAsksFirst() async throws {
        let state = await makeOfflineState()
        await api.setOffline(false)
        _ = try await api.moveTask(listId: "list1", taskId: "t3", parentId: "t1", previousTaskId: nil, destinationListId: nil)
        await api.setOffline(true)
        await state.moveTask(try XCTUnwrap(liveTask("t3", in: state)), toParent: nil, after: "t1")
        await goOnline(state)

        let parent = await api.serverTasks(in: "list1").first { $0.id == "t3" }?.parent
        XCTAssertTrue(parent == "t1" || !state.pendingEditConflicts.isEmpty, "the phone's nesting was undone without a question")
    }


    /// An existing task dragged under a new one, which is then deleted: both
    /// leave the screen.
    func testDeletingANewParentAlsoDeletesTheTaskDraggedUnderIt() async throws {
        let state = await makeOfflineState()
        let added = await state.addTask(title: "Calls")
        let parent = try XCTUnwrap(added)
        await state.moveTask(try XCTUnwrap(liveTask("t2", in: state)), toParent: parent.id, after: nil)
        await state.deleteTask(try XCTUnwrap(liveTask(parent.id, in: state)))
        XCTAssertNil(liveTask("t2", in: state), "gone from the screen")
        await goOnline(state)
        await state.refreshForMenuPresentation()

        XCTAssertNil(liveTask("t2", in: state), "back on screen at the next refresh, without a word")
    }

    func testAnEditInAListThePhoneDeletedCanBeKept() async throws {
        let state = await makeOfflineState()
        await state.selectList("list1")
        var task = try XCTUnwrap(liveTask("t2", in: state))
        task.notes = "Long notes typed on the train"
        await state.updateTask(task)
        await api.setOffline(false)
        try await api.deleteTaskList(listId: "list1")
        await goOnline(state)
        for _ in 0..<3 {
            guard let conflict = state.pendingEditConflicts.first else { break }
            await state.resolveConflict(conflict.id, keepingMine: true)
        }

        let kept = await api.serverTasks(in: "list2").contains { $0.notes == "Long notes typed on the train" }
        XCTAssertTrue(kept, "Keep Mine never works; left: \(state.pendingEditConflicts.map(\.reason))")
    }

    /// The phone and an open editor changed the same field: nobody's text goes
    /// without a question.
    func testEditorAsksWhenThePhoneChangedTheSameField() async throws {
        let state = makeState()
        await state.loadTaskLists()
        let opened = try XCTUnwrap(liveTask("t2", in: state))
        await api.changeElsewhere("t2", in: "list1") {
            $0.title = "Call Samir"
            $0.notes = "Number is 555-0100"
        }
        await state.refreshTasks()
        var edited = opened
        edited.title = "Call Sam today"
        await state.updateTask(edited, openedAs: opened)
        await state.waitForPendingEditSync()

        XCTAssertEqual(state.pendingEditConflicts.map(\.reason), [.changedElsewhere])
        var server = await api.serverTasks(in: "list1").first { $0.id == "t2" }
        XCTAssertEqual(server?.title, "Call Samir")

        await state.resolveConflict(try XCTUnwrap(state.pendingEditConflicts.first?.id), keepingMine: true)
        server = await api.serverTasks(in: "list1").first { $0.id == "t2" }
        XCTAssertEqual(server?.title, "Call Sam today")
        XCTAssertEqual(server?.notes, "Number is 555-0100")
    }

    /// The phone moved the task and changed it too: asked, and Keep Mine
    /// changes the one task in its new list.
    func testKeepingMineOfATaskThePhoneMovedAndChanged() async throws {
        let state = await makeOfflineState()
        var task = try XCTUnwrap(liveTask("t2", in: state))
        task.title = "Call Sam today"
        await state.updateTask(task)
        try await moveOnPhone("t2")
        await api.changeElsewhere("t2", in: "list2") { $0.notes = "Number is 555-0100" }
        await goOnline(state)

        let conflict = try XCTUnwrap(state.pendingEditConflicts.first)
        XCTAssertEqual(conflict.reason, .changedElsewhere)
        await state.resolveConflict(conflict.id, keepingMine: true)
        let moved = await api.serverTasks(in: "list2").filter { $0.id == "t2" }
        XCTAssertEqual(moved.map(\.title), ["Call Sam today"])
        XCTAssertEqual(moved.map(\.notes), ["Number is 555-0100"])
        XCTAssertTrue(state.pendingEditConflicts.isEmpty)
    }

    /// Every later edit follows the task to its new list too.
    func testAllEditsOfATaskThePhoneMovedFollowIt() async throws {
        let state = await makeOfflineState()
        var task = try XCTUnwrap(liveTask("t2", in: state))
        task.title = "Call Sam today"
        await state.updateTask(task)
        await state.moveTask(try XCTUnwrap(liveTask("t2", in: state)), toParent: nil, after: nil)
        await state.deleteTask(try XCTUnwrap(liveTask("t1", in: state)))
        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))
        try await moveOnPhone("t2")
        await goOnline(state)

        let moved = await api.serverTasks(in: "list2").filter { $0.id == "t2" }
        XCTAssertEqual(moved.map(\.title), ["Call Sam today"])
        XCTAssertEqual(moved.map(\.isCompleted), [true])
        let left = await api.serverTasks(in: "list1").map(\.id)
        XCTAssertEqual(left, ["t3"])
    }

    // MARK: Edits that must not get stuck

    private func tryAgain(_ state: AppState, times: Int = 3) async {
        for _ in 0..<times {
            guard let conflict = state.pendingEditConflicts.first else { return }
            await state.resolveConflict(conflict.id, keepingMine: true)
            await state.waitForPendingEditSync()
        }
    }

    private func allTitles() async -> [String] {
        var titles: [String] = []
        for list in await api.serverLists() { titles += await api.serverTasks(in: list.id).map(\.title) }
        return titles
    }

    /// The fake accepts any parent; Google refuses one that is gone, so make
    /// it refuse every such create.
    func testASubtaskWhoseParentThePhoneDeletedCanBeSaved() async throws {
        let state = await makeOfflineState()
        _ = await state.addSubtask(title: "Ask about Friday", parentId: "t2")
        await api.deleteElsewhere("t2", in: "list1")
        let refusal = APIError.serverError(404, "Not Found")
        await api.failWrite(startingWith: "create list1 Ask about Friday under t2", with: refusal)
        await goOnline(state)
        XCTAssertEqual(state.pendingEditConflicts.count, 1)
        for _ in 0..<3 {
            guard let conflict = state.pendingEditConflicts.first else { break }
            await api.failWrite(startingWith: "create list1 Ask about Friday under t2", with: refusal)
            await state.resolveConflict(conflict.id, keepingMine: true)
        }

        let titles = await allTitles()
        XCTAssertTrue(titles.contains("Ask about Friday"), "Try Again never works; left: \(state.pendingEditConflicts.map(\.reason))")
    }

    func testATaskAddedToAListThePhoneDeletedCanBeSaved() async throws {
        let state = await makeOfflineState()
        await state.selectList("list2")
        _ = await state.addTask(title: "Send invoice")
        try await deleteListOnPhone("list2")
        await goOnline(state)
        XCTAssertEqual(state.pendingEditConflicts.count, 1)
        await tryAgain(state)

        let titles = await allTitles()
        XCTAssertTrue(titles.contains("Send invoice"), "Try Again never works; left: \(state.pendingEditConflicts.map(\.reason))")
    }

    private func deleteListOnPhone(_ id: String) async throws {
        await api.setOffline(false)
        try await api.deleteTaskList(listId: id)
        await api.setOffline(true)
    }

    // MARK: Temporary ids left in a list that is not on screen

    /// Created offline in list1, moved to list2, synced.
    private func syncedAfterCreateAndMove() async throws -> AppState {
        let state = makeState()
        await state.loadTaskLists()
        await state.selectList("list2")
        await state.selectList("list1")
        await api.setOffline(true)
        monitor.send(false)
        let added = await state.addTask(title: "Water plants")
        await state.moveTask(try XCTUnwrap(added), toList: "list2")
        await goOnline(state)
        let server = await api.serverTasks(in: "list2").map(\.title)
        XCTAssertTrue(server.contains("Water plants"), "precondition: synced")
        XCTAssertEqual(state.pendingEditCount, 0)
        return state
    }

    func testCompletingItInTheOtherListOfflineShowsAtOnce() async throws {
        let state = try await syncedAfterCreateAndMove()
        await api.setOffline(true)
        monitor.send(false)
        await state.selectList("list2")
        await state.toggleTask(try XCTUnwrap(state.tasks.first { $0.title == "Water plants" }))

        XCTAssertEqual(state.tasks.first { $0.title == "Water plants" }?.isCompleted, true, "the completion does not show")
    }

    func testDeletingItInTheOtherListOfflineShowsAtOnce() async throws {
        let state = try await syncedAfterCreateAndMove()
        await api.setOffline(true)
        monitor.send(false)
        await state.selectList("list2")
        await state.deleteTask(try XCTUnwrap(state.tasks.first { $0.title == "Water plants" }))

        XCTAssertFalse(state.tasks.contains { $0.title == "Water plants" }, "the deleted task stays on screen")
    }

    func testEditingItAfterAnOfflineRelaunchReachesGoogle() async throws {
        _ = try await syncedAfterCreateAndMove()
        try? await Task.sleep(for: .milliseconds(100))
        await api.setOffline(true)
        monitor.send(false)

        let second = makeState()
        await second.selectList("list2")
        var task = try XCTUnwrap(second.tasks.first { $0.title == "Water plants" })
        task.notes = "Twice a week"
        await second.updateTask(task)
        await goOnline(second)
        await tryAgain(second)

        let server = await api.serverTasks(in: "list2").first { $0.title == "Water plants" }
        XCTAssertEqual(server?.notes, "Twice a week", "left: \(second.pendingEditConflicts.map(\.reason))")
    }
}

/// A clock the test moves by hand.
private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_800_000_000)

    var now: Date { lock.withLock { date } }

    func advance(by seconds: TimeInterval) {
        lock.withLock { date += seconds }
    }
}
