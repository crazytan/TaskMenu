import AppKit
import XCTest
@testable import TaskMenu

/// Settings rebuilds its whole page on every change. A change made while the
/// page is scrolled down must keep the scroll position instead of jumping back
/// to the top; reopening Settings starts at the top.
@MainActor
final class SettingsScrollPositionTests: XCTestCase {
    private var userDefaults: UserDefaults!
    private var suiteName: String!

    override func setUp() async throws {
        suiteName = "dev.crazytan.TaskMenu.tests.settingsscroll.\(UUID().uuidString)"
        userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        userDefaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        userDefaults.removePersistentDomain(forName: suiteName)
        userDefaults = nil
        suiteName = nil
    }

    func testChangingASettingKeepsTheScrollPosition() async throws {
        let (controller, contentView) = try makeShortSettingsWindow()
        defer { controller.window?.close() }

        let scrolledOffset = try scrollDown(in: contentView)

        // A change re-renders the page (as flipping a switch does).
        appState.reduceTransparency.toggle()
        for _ in 0..<20 { await Task.yield() }

        let rerendered = try XCTUnwrap(pageScrollView(in: contentView))
        XCTAssertEqual(rerendered.contentView.bounds.origin.y, scrolledOffset, accuracy: 0.5)
    }

    func testReopeningSettingsStartsAtTheTop() async throws {
        let (controller, contentView) = try makeShortSettingsWindow()
        defer { controller.window?.close() }

        _ = try scrollDown(in: contentView)
        controller.showSettings()
        controller.window?.orderOut(nil)

        let reopened = try XCTUnwrap(pageScrollView(in: contentView))
        XCTAssertEqual(reopened.contentView.bounds.origin.y, 0, accuracy: 0.5)
    }

    // MARK: - Helpers

    private var appState: AppState!

    /// A Settings window shorter than its page, so the page scrolls.
    private func makeShortSettingsWindow() throws -> (SettingsWindowController, NSView) {
        appState = AppState(
            authService: GoogleAuthService(keychain: InMemoryKeychainService()),
            userDefaults: userDefaults,
            dueDateNotificationService: TestDueDateNotificationService()
        )
        let controller = SettingsWindowController(appState: appState)
        let window = try XCTUnwrap(controller.window)
        let contentViewController = try XCTUnwrap(window.contentViewController)
        contentViewController.loadViewIfNeeded()
        window.contentMinSize = NSSize(width: 1, height: 1)
        window.setContentSize(NSSize(width: window.frame.width, height: 240))
        contentViewController.view.layoutSubtreeIfNeeded()
        return (controller, contentViewController.view)
    }

    private func scrollDown(in contentView: NSView) throws -> CGFloat {
        let scrollView = try XCTUnwrap(pageScrollView(in: contentView))
        let documentHeight = try XCTUnwrap(scrollView.documentView).frame.height
        let maxOffset = documentHeight - scrollView.contentView.bounds.height
        XCTAssertGreaterThan(maxOffset, 100, "The page should be taller than the window")
        let offset = min(120, maxOffset)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: offset))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        XCTAssertEqual(scrollView.contentView.bounds.origin.y, offset, accuracy: 0.5)
        return offset
    }

    /// The outermost scroll view: the page itself, a direct subview of the
    /// Settings root view.
    private func pageScrollView(in contentView: NSView) -> NSScrollView? {
        contentView.subviews.compactMap { $0 as? NSScrollView }.first
    }
}
