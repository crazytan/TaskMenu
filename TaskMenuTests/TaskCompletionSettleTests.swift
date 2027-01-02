import AppKit
import XCTest
@testable import TaskMenu

/// A click on a circle in the list: it changes at once and is sent at once,
/// the row keeps its place for a moment, and a second click meanwhile undoes
/// it.
@MainActor
final class TaskCompletionSettleTests: OfflineEditTestCase {
    private var windows: [NSWindow] = []
    /// Long enough that the hold never ends by itself during a test.
    private let held: TimeInterval = 60

    override func tearDown() async throws {
        windows.forEach { $0.orderOut(nil) }
        windows = []
        try await super.tearDown()
    }

    /// list1 (t1 with its subtask t1a, t2, t3) on screen.
    private func makeList(settleDelay: TimeInterval) async throws -> (state: AppState, view: NSView) {
        let state = makeState()
        await state.loadTaskLists()
        let list = TaskListAppKitViewController(
            appState: state, pane: state.primaryPane, onOpenSettings: {}, onRequestClose: {}
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 500), styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = list
        window.setContentSize(NSSize(width: 340, height: 500))
        windows.append(window)
        window.layoutIfNeeded()
        let content = try XCTUnwrap(descendants(TaskListContentView.self, in: list.view).first)
        content.settleDelay = settleDelay
        XCTAssertEqual(circles(in: list.view), openRows)
        return (state, list.view)
    }

    private let openRows = ["-Buy milk", "-Whole milk", "-Call Sam", "-Book flights"]

    private func descendants<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.flatMap { subview in
            [subview].compactMap { $0 as? T } + descendants(type, in: subview)
        }
    }

    /// The task rows' circles from top to bottom: "+" ticked, "-" open.
    private func circles(in view: NSView) -> [String] {
        guard let outline = descendants(NSOutlineView.self, in: view).first else { return [] }
        return (0..<outline.numberOfRows).compactMap { row in
            guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) else { return nil }
            return descendants(NSButton.self, in: cell).compactMap { button -> String? in
                guard let label = button.toolTip, label.hasPrefix("Mark ") else { return nil }
                return label.hasSuffix(" incomplete")
                    ? "+" + label.dropFirst(5).dropLast(11)
                    : "-" + label.dropFirst(5).dropLast(9)
            }.first
        }
    }

    private func click(_ title: String, in view: NSView) throws {
        let labels = ["Mark \(title) complete", "Mark \(title) incomplete"]
        let button = descendants(NSButton.self, in: view).first { labels.contains($0.toolTip ?? "") }
        try XCTUnwrap(button, title).performClick(nil)
    }

    private func isCompletedAtGoogle(_ id: String) async -> Bool? {
        await api.serverTasks(in: "list1").first { $0.id == id }?.isCompleted
    }

    /// Lets observed changes reach the list, which may hold them back.
    private func letRendersRun() async {
        try? await Task.sleep(for: .milliseconds(100))
    }

    func testAClickTicksAndIsSentAtOnceWhileTheRowStays() async throws {
        let (state, view) = try await makeList(settleDelay: held)

        try click("Call Sam", in: view)
        XCTAssertEqual(circles(in: view), ["-Buy milk", "-Whole milk", "+Call Sam", "-Book flights"])

        await waitUntil { await self.isCompletedAtGoogle("t2") == true }
        let sent = await isCompletedAtGoogle("t2")
        XCTAssertEqual(sent, true)
        XCTAssertEqual(liveTask("t2", in: state)?.isCompleted, true)
        await letRendersRun()
        XCTAssertEqual(circles(in: view), ["-Buy milk", "-Whole milk", "+Call Sam", "-Book flights"])
    }

    func testTheRowLeavesAfterThePause() async throws {
        let (_, view) = try await makeList(settleDelay: 0.05)

        try click("Call Sam", in: view)

        let remaining = ["-Buy milk", "-Whole milk", "-Book flights"]
        await waitUntil { self.circles(in: view) == remaining }
        XCTAssertEqual(circles(in: view), remaining, "now in the closed Completed section")
    }

    func testAParentTicksItsSubtasksAndASecondClickUndoesAll() async throws {
        let (state, view) = try await makeList(settleDelay: held)

        try click("Buy milk", in: view)
        XCTAssertEqual(circles(in: view), ["+Buy milk", "+Whole milk", "-Call Sam", "-Book flights"])
        await waitUntil { await self.isCompletedAtGoogle("t1a") == true }

        try click("Buy milk", in: view)
        XCTAssertEqual(circles(in: view), openRows)
        await waitUntil { await self.api.writes.count == 4 }
        for id in ["t1", "t1a"] {
            let atGoogle = await isCompletedAtGoogle(id)
            XCTAssertEqual(atGoogle, false, id)
            XCTAssertEqual(liveTask(id, in: state)?.isCompleted, false, id)
        }
    }

    /// The second click comes before Google has answered the first.
    func testUndoingWhileTheChangeIsStillBeingSent() async throws {
        let (state, view) = try await makeList(settleDelay: held)
        await api.pause(beforeWrite: 1)
        try click("Buy milk", in: view)
        await waitUntil { await self.api.isPaused }

        try click("Buy milk", in: view)
        XCTAssertEqual(circles(in: view), openRows)
        await letRendersRun()
        await api.resume()

        await waitUntil {
            let writes = await self.api.writes
            return writes.last == "update t1a Whole milk" || writes.count >= 4
        }
        await state.waitForPendingEditSync()
        for id in ["t1", "t1a"] {
            let atGoogle = await isCompletedAtGoogle(id)
            XCTAssertEqual(atGoogle, false, id)
            XCTAssertEqual(liveTask(id, in: state)?.isCompleted, false, id)
        }
    }

    func testUndoingAParentLeavesASubtaskTickedBeforeIt() async throws {
        let (state, view) = try await makeList(settleDelay: held)
        try click("Whole milk", in: view)
        try click("Buy milk", in: view)
        try click("Buy milk", in: view)

        XCTAssertEqual(circles(in: view), ["-Buy milk", "+Whole milk", "-Call Sam", "-Book flights"])
        await waitUntil { await self.api.writes.count >= 3 }
        await letRendersRun()
        XCTAssertEqual(liveTask("t1", in: state)?.isCompleted, false)
        XCTAssertEqual(liveTask("t1a", in: state)?.isCompleted, true)
    }

    func testReopeningACompletedTaskAlsoWaits() async throws {
        await api.completeElsewhere("t3", in: "list1")
        let state = makeState()
        await state.loadTaskLists()
        let content = TaskListContentView(frame: NSRect(x: 0, y: 0, width: 340, height: 500))
        let window = NSWindow(contentRect: content.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        windows.append(window)
        content.settleDelay = held
        var asked: [String] = []
        content.onSetCompleted = { asked.append("\($0.id) \($1)") }
        content.render(appState: state, showCompleted: true, expandedCompletedSubtaskParentIDs: [])
        window.layoutIfNeeded()

        try click("Book flights", in: content)
        XCTAssertEqual(circles(in: content).last, "-Book flights")
        try click("Book flights", in: content)
        XCTAssertEqual(circles(in: content).last, "+Book flights")
        XCTAssertEqual(asked, ["t3 false", "t3 true"])
    }

    func testASearchDoesNotWait() async throws {
        let (state, view) = try await makeList(settleDelay: held)
        try click("Call Sam", in: view)

        state.primaryPane.searchText = "flights"
        await waitUntil { self.circles(in: view) == ["-Book flights"] }
        XCTAssertEqual(circles(in: view), ["-Book flights"])
    }

    func testARefusedChangeOpensTheCircleAgain() async throws {
        let (state, view) = try await makeList(settleDelay: 0.2)
        await api.failWrite(startingWith: "update t2", with: APIError.serverError(400, nil))

        try click("Call Sam", in: view)
        XCTAssertEqual(circles(in: view)[2], "+Call Sam")

        await waitUntil { self.circles(in: view) == self.openRows }
        XCTAssertEqual(circles(in: view), openRows)
        XCTAssertEqual(liveTask("t2", in: state)?.isCompleted, false)
    }

    /// The row of a task deleted during the pause is still on screen.
    func testAClickOnATaskDeletedMeanwhileSendsNothing() async throws {
        let (state, view) = try await makeList(settleDelay: held)
        try click("Call Sam", in: view)
        await waitUntil { await self.isCompletedAtGoogle("t2") == true }
        await state.deleteTask(try XCTUnwrap(liveTask("t3", in: state)))
        let before = await api.writes

        try click("Book flights", in: view)
        await letRendersRun()

        let after = await api.writes
        XCTAssertEqual(after, before)
        XCTAssertNil(state.errorMessage)
    }

    /// The circle still shows the tick when Google has already refused it: a
    /// second click asks for an open task, and must not complete it.
    func testUndoingARefusedChangeDoesNotCompleteTheTask() async throws {
        let (state, view) = try await makeList(settleDelay: held)
        await api.failWrite(startingWith: "update t2", with: APIError.serverError(400, nil))
        try click("Call Sam", in: view)
        await waitUntil { state.errorMessage != nil }
        XCTAssertEqual(liveTask("t2", in: state)?.isCompleted, false)

        try click("Call Sam", in: view)
        await letRendersRun()
        let writes = await api.writes
        XCTAssertEqual(writes, [])
        XCTAssertEqual(liveTask("t2", in: state)?.isCompleted, false)
        XCTAssertEqual(circles(in: view), openRows)
    }
}
