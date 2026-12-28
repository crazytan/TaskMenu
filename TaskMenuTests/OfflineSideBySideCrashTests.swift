import AppKit
import XCTest
@testable import TaskMenu

/// Found on a real account and reproduced in the testing window: with edits
/// queued offline, turning on two lists side by side crashed TaskMenu. The
/// rebuild for two panes cleared the popover's stack, then asked it to remove
/// the queue strip again; NSStackView raises on that, and the process dies.
@MainActor
final class OfflineSideBySideCrashTests: OfflineEditTestCase {
    func testTurningOnSideBySideWithQueuedEditsDoesNotCrash() async throws {
        let state = await makeOfflineState()
        var task = try XCTUnwrap(liveTask("t3", in: state))
        task.title = "Book flights to Lisbon"
        await state.updateTask(task)
        XCTAssertEqual(state.pendingEditCount, 1)

        let popover = TaskPopoverViewController(appState: state, onRequestClose: {})
        let window = NSWindow(contentViewController: popover)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }

        let toggle = try XCTUnwrap(findToggle(in: popover.view))
        toggle.performClick(nil)
        for _ in 0..<50 {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 2_000_000)
        }

        XCTAssertTrue(state.sideBySideListsEnabled)
        XCTAssertEqual(popover.children.compactMap { $0 as? TaskListAppKitViewController }.count, 2)
    }

    private func findToggle(in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.accessibilityLabel() == "Two lists side by side" {
            return button
        }
        for subview in view.subviews {
            if let found = findToggle(in: subview) { return found }
        }
        return nil
    }
}
