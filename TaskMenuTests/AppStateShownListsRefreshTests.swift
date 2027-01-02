import XCTest
@testable import TaskMenu

/// The quiet refresh of the lists on screen, every minute while the popover is open.
@MainActor
final class AppStateShownListsRefreshTests: OfflineEditTestCase {
    /// Signed in, with list1 on screen.
    private func makeLoadedState() async -> AppState {
        let state = makeState()
        await state.loadTaskLists()
        return state
    }

    private func fetches(during work: @MainActor () async -> Void) async -> [String] {
        let before = await api.fetches.count
        await work()
        return await Array(api.fetches.dropFirst(before))
    }

    func testShowsAChangeMadeElsewhereAndAsksOnlyForTheListOnScreen() async {
        let state = await makeLoadedState()
        await api.editElsewhere("t2", in: "list1", title: "Call Sam back")
        await api.deleteElsewhere("t3", in: "list1")

        let asked = await fetches { await state.refreshShownQuietly() }

        XCTAssertEqual(asked, ["list1"])
        XCTAssertEqual(liveTask("t2", in: state)?.title, "Call Sam back")
        XCTAssertNil(liveTask("t3", in: state))
        XCTAssertFalse(state.isLoading)
    }

    func testTwoListsOnScreenAreBothCheckedAndTheSameListOnce() async {
        let state = await makeLoadedState()
        state.sideBySideListsEnabled = true
        // Turning it on loads the second list; a refresh skips its turn during a load.
        await waitUntil { !state.secondaryPane.tasks.isEmpty && !state.isLoading }
        await state.selectList("list2", in: state.secondaryPane)
        await api.editElsewhere("w1", in: "list2", title: "Send report")

        let both = await fetches { await state.refreshShownQuietly() }
        XCTAssertEqual(both, ["list1", "list2"])
        XCTAssertEqual(state.secondaryPane.tasks.map(\.title), ["Send report"])

        await state.selectList("list1", in: state.secondaryPane)
        let once = await fetches { await state.refreshShownQuietly() }
        XCTAssertEqual(once, ["list1"])
    }

    func testAFailureShowsNothingAndKeepsTheSignIn() async {
        let state = await makeLoadedState()
        let shown = state.tasks
        for error in [APIError.unauthorized, .serverError(429, nil), .serverError(404, nil)] {
            await api.failFetches(with: error)
            await state.refreshShownQuietly()
            XCTAssertEqual(state.tasks, shown)
            XCTAssertNil(state.errorMessage)
            XCTAssertTrue(state.isSignedIn)
            XCTAssertFalse(state.isOffline)
        }
    }

    func testAnUnchangedListIsNotSavedOrPublishedAgain() async {
        let publisher = RecordingTaskWidgetSnapshotPublisher()
        widgetPublisher = publisher
        let state = await makeLoadedState()
        publisher.reset()

        await state.refreshShownQuietly()
        XCTAssertTrue(publisher.calls.isEmpty)

        await api.editElsewhere("t2", in: "list1", title: "Call Sam back")
        await state.refreshShownQuietly()
        XCTAssertEqual(publisher.lastPublishedTasksByListID["list1"]?.first { $0.id == "t2" }?.title, "Call Sam back")
    }

    func testAsksNothingWithEditsWaiting() async throws {
        let state = await makeOfflineState()
        await state.toggleTask(try XCTUnwrap(liveTask("t2", in: state)))
        await api.setOffline(false)
        await api.pause(beforeWrite: 1)
        monitor.send(true)
        await waitUntil { [api] in await api!.isPaused }
        let waiting = await fetches { await state.refreshShownQuietly() }
        XCTAssertEqual(waiting, [])
        XCTAssertEqual(liveTask("t2", in: state)?.isCompleted, true)
        await api.resume()
        await state.waitForPendingEditSync()
    }

    func testAnEditMadeDuringTheRefreshWins() async throws {
        let state = await makeLoadedState()
        let task = try XCTUnwrap(liveTask("t2", in: state))
        await api.pauseFetch(ofList: "list1")
        let refresh = Task { await state.refreshShownQuietly() }
        await waitUntil { [api] in await api!.isPaused }

        await state.toggleTask(task)
        await api.resume()
        await refresh.value

        XCTAssertEqual(liveTask("t2", in: state)?.isCompleted, true)
    }

    func testSigningOutDuringTheRefreshBringsNothingBack() async {
        let state = await makeLoadedState()
        await api.pauseFetch(ofList: "list1")
        let refresh = Task { await state.refreshShownQuietly() }
        await waitUntil { [api] in await api!.isPaused }

        state.signOut()
        await api.resume()
        await refresh.value

        XCTAssertTrue(state.tasks.isEmpty)
    }

    /// The count sweep also writes the list on screen: whichever fetch
    /// started last must land last.
    func testTheCountSweepWaitsForARunningRefresh() async {
        let state = await makeLoadedState()
        await api.pauseFetch(ofList: "list1")
        let refresh = Task { await state.refreshShownQuietly() }
        await waitUntil { [api] in await api!.isPaused }

        let asked = await fetches {
            state.menuBarCounterMode = .openTasks
            try? await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(asked, [])

        await api.resume()
        await refresh.value
        await waitUntil { [api] in await api!.fetches.last == "list2" }
        let last = await api.fetches.last
        XCTAssertEqual(last, "list2")
        state.menuBarCounterMode = .off
    }

    func testRefreshesOnlyWhileOnScreen() async {
        let state = await makeLoadedState()
        let screen = Screen()
        let hidden = await fetches {
            state.keepShownTasksFresh(every: .milliseconds(20)) { screen.isOnScreen }
            try? await Task.sleep(for: .milliseconds(120))
        }
        XCTAssertEqual(hidden, [])

        screen.isOnScreen = true
        await api.editElsewhere("t2", in: "list1", title: "Call Sam back")
        await waitUntil { state.tasks.contains { $0.title == "Call Sam back" } }
        XCTAssertEqual(liveTask("t2", in: state)?.title, "Call Sam back")

        screen.isOnScreen = false
        // One already on its way may still answer.
        try? await Task.sleep(for: .milliseconds(60))
        let stopped = await fetches { try? await Task.sleep(for: .milliseconds(120)) }
        XCTAssertEqual(stopped, [])
    }
}

/// The same refresh with two accounts signed in.
@MainActor
final class AppStateShownListsRefreshAccountsTests: SeveralAccountsTestCase {
    func testOnlyTheAccountOfTheListOnScreenIsAsked() async {
        let state = await makeLoadedState()
        await state.selectList("list3")
        await secondAPI.editElsewhere("p1", in: "list3", title: "Draft the plan")
        let firstBefore = await api.fetches
        let secondBefore = await secondAPI.fetches

        await state.refreshShownQuietly()

        let first = await api.fetches
        let second = await secondAPI.fetches
        XCTAssertEqual(first, firstBefore)
        XCTAssertEqual(second, secondBefore + ["list3"])
        XCTAssertEqual(state.tasks.map(\.title), ["Draft the plan", "Review plan"])
    }

    func testARefusedSignInShowsNothingAndTheOtherAccountIsStillChecked() async {
        let state = await makeLoadedState()
        await state.selectList("list3")
        state.sideBySideListsEnabled = true
        await waitUntil { !state.secondaryPane.tasks.isEmpty && !state.isLoading }
        await state.selectList("list1", in: state.secondaryPane)
        let shown = state.tasks
        XCTAssertFalse(shown.isEmpty)
        await secondAPI.setRefusesSignIn(true)
        await api.editElsewhere("t2", in: "list1", title: "Call Sam back")
        let secondBefore = await secondAPI.fetches

        await state.refreshShownQuietly()

        let second = await secondAPI.fetches
        XCTAssertEqual(second, secondBefore + ["list3"], "the refused account was asked")
        XCTAssertNil(state.errorMessage)
        XCTAssertTrue(state.isSignedIn)
        XCTAssertEqual(state.accounts.map(\.needsSignIn), [false, false], "the next normal refresh says so")
        XCTAssertEqual(state.tasks, shown)
        XCTAssertEqual(state.secondaryPane.tasks.first { $0.id == "t2" }?.title, "Call Sam back")
    }
}

@MainActor
private final class Screen {
    var isOnScreen = false
}
