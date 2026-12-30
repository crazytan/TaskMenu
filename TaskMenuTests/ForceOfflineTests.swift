#if DEBUG
import AppKit
import XCTest
@testable import TaskMenu

/// Debug builds' "Force Offline" switch: TaskMenu behaves as if the network
/// path were down while the Mac stays online, so offline mode can be tested on
/// a real account without turning off Wi-Fi.
@MainActor
final class ForceOfflineTests: OfflineEditTestCase {
    private func makeOnlineState() async -> AppState {
        let state = makeState()
        await state.loadTaskLists()
        return state
    }

    private func rename(_ id: String, to title: String, in state: AppState) async throws {
        var task = try XCTUnwrap(liveTask(id, in: state))
        task.title = title
        await state.updateTask(task)
    }

    func testForcingOfflineQueuesEditsWhileThePathIsUp() async throws {
        let state = await makeOnlineState()

        state.forcesOffline = true
        try await rename("t3", to: "Book flights to Lisbon", in: state)

        XCTAssertTrue(state.isOffline)
        XCTAssertEqual(state.pendingEditCount, 1)
        let writes = await api.writes
        XCTAssertTrue(writes.isEmpty, "nothing reaches Google while forced offline")
    }

    func testARefreshWhileForcedOfflineDoesNotSendTheQueue() async throws {
        let state = await makeOnlineState()
        state.forcesOffline = true
        try await rename("t3", to: "Book flights to Lisbon", in: state)

        await state.loadTaskLists()
        await state.refreshTasks(in: state.primaryPane)

        XCTAssertEqual(state.pendingEditCount, 1)
        let writes = await api.writes
        XCTAssertTrue(writes.isEmpty)
    }

    func testTurningTheSwitchOffSendsTheQueue() async throws {
        let state = await makeOnlineState()
        state.forcesOffline = true
        try await rename("t3", to: "Book flights to Lisbon", in: state)

        state.forcesOffline = false
        await state.waitForPendingEditSync()

        XCTAssertFalse(state.isOffline)
        XCTAssertEqual(state.pendingEditCount, 0)
        let titles = await api.serverTasks(in: "list1").map(\.title)
        XCTAssertTrue(titles.contains("Book flights to Lisbon"))
    }

    func testTurningTheSwitchOffKeepsARealOutage() async throws {
        let state = await makeOfflineState()
        state.forcesOffline = true
        try await rename("t3", to: "Book flights to Lisbon", in: state)

        state.forcesOffline = false

        XCTAssertTrue(state.isOffline, "the system path is still down")
        XCTAssertEqual(state.pendingEditCount, 1)
    }

    func testTheSwitchIsNotRemembered() async {
        let state = await makeOnlineState()
        state.forcesOffline = true

        let relaunched = makeState()

        XCTAssertFalse(relaunched.forcesOffline)
    }

    // MARK: Settings

    func testSettingsHasTheSwitchExceptInTheDemo() async throws {
        let state = await makeOnlineState()
        let controller = SettingsWindowController(appState: state)
        defer { controller.window?.close() }
        controller.select(.general)
        let content = try XCTUnwrap(controller.window?.contentViewController?.view)
        let toggle = try XCTUnwrap(
            switches(in: content).first { $0.accessibilityLabel() == "Force Offline" }
        )
        XCTAssertEqual(toggle.state, .off)
        XCTAssertFalse(toggle.isHiddenOrHasHiddenAncestor)

        toggle.performClick(nil)
        XCTAssertTrue(state.forcesOffline)
        toggle.performClick(nil)
        XCTAssertFalse(state.forcesOffline)

        state.signOut()
        state.enterDemoMode()
        let deadline = ContinuousClock.now + .seconds(2)
        while !toggle.isHiddenOrHasHiddenAncestor, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(toggle.isHiddenOrHasHiddenAncestor, "the demo never talks to Google")
    }

    private func switches(in view: NSView) -> [SettingsSwitch] {
        ((view as? SettingsSwitch).map { [$0] } ?? []) + view.subviews.flatMap { switches(in: $0) }
    }
}
#endif
