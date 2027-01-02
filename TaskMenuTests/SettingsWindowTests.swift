import AppKit
import XCTest
@testable import TaskMenu

/// The Settings window: its panes, standard window behavior, and rows that
/// stay in place while the state behind them changes.
@MainActor
final class SettingsWindowTests: XCTestCase {
    private var userDefaults: UserDefaults!
    private var suiteName: String!
    private var appState: AppState!
    private var controller: SettingsWindowController!

    override func setUp() async throws {
        suiteName = "dev.crazytan.TaskMenu.tests.settingswindow.\(UUID().uuidString)"
        userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        appState = makeState()
        controller = SettingsWindowController(appState: appState)
    }

    override func tearDown() async throws {
        controller.window?.close()
        controller = nil
        appState = nil
        userDefaults.removePersistentDomain(forName: suiteName)
        userDefaults = nil
        suiteName = nil
    }

    // MARK: - Window

    func testWindowFollowsTheSelectedPane() throws {
        let window = try XCTUnwrap(controller.window)
        XCTAssertEqual(controller.selectedPane, .general)

        for pane in SettingsPane.allCases {
            controller.select(pane)
            XCTAssertEqual(controller.selectedPane, pane)
            XCTAssertEqual(window.title, pane.title)
            XCTAssertNotNil(NSImage(systemSymbolName: pane.symbolName, accessibilityDescription: nil))

            // Every row fits: nothing is cut off below the window's edge.
            let content = try contentView()
            content.layoutSubtreeIfNeeded()
            for row in views(of: SettingsRowView.self, in: content) where !row.isHidden {
                let frame = row.convert(row.bounds, to: content)
                XCTAssertTrue(content.bounds.contains(frame), "\(pane.title): \(row.title) is cut off")
            }
        }
    }

    func testReopeningKeepsTheLastPane() {
        controller.select(.account)
        controller.window?.close()
        controller.prepareToShow()
        XCTAssertEqual(controller.selectedPane, .account)
    }

    func testWindowClosesButDoesNotMinimizeOrResize() throws {
        let window = try XCTUnwrap(controller.window)
        XCTAssertTrue(window.styleMask.contains(.closable))
        XCTAssertFalse(window.styleMask.contains(.miniaturizable))
        XCTAssertFalse(window.styleMask.contains(.resizable))
        XCTAssertEqual(window.toolbarStyle, .preference)
    }

    func testCloseShortcutReachesOnlySettings() throws {
        let menu = TaskMenuMainMenu.make(applicationName: "TaskMenu")
        let close = try XCTUnwrap(menu.item(withTitle: "File")?.submenu?.item(withTitle: "Close"))
        let action = try XCTUnwrap(close.action)
        XCTAssertNil(close.target)
        XCTAssertTrue(controller.responds(to: action))
        XCTAssertTrue(controller.window?.nextResponder === controller, "Close is found from any focused control")
        XCTAssertFalse(TaskPopoverViewController.instancesRespond(to: action))
        XCTAssertFalse(NSWindow.instancesRespond(to: action))
        XCTAssertFalse(TaskMenuAppDelegate.instancesRespond(to: action))
    }

    // MARK: - Settings

    /// Every switch reads its setting, writes it, and the value persists.
    func testEverySwitchDrivesItsStoredSetting() throws {
        let rows: [(SettingsPane, String, KeyPath<AppState, Bool>)] = [
            (.general, "Scheduled task notifications", \.dueDateNotificationsEnabled),
            (.general, "Keep open when opened with the shortcut", \.shortcutKeepsPopoverOpen),
            (.tasks, "Reduce transparency", \.reduceTransparency),
            (.tasks, "Show notes in the task list", \.notesPreviewEnabled),
            (.tasks, "Format notes as Markdown", \.markdownNotesEnabled)
        ]

        let appState = try XCTUnwrap(appState)
        for (pane, title, setting) in rows {
            controller.select(pane)
            let toggle = try control(SettingsSwitch.self, titled: title)
            let original = appState[keyPath: setting]
            XCTAssertEqual(toggle.state == .on, original, title)
            toggle.performClick(nil)
            XCTAssertEqual(appState[keyPath: setting], !original, title)
            XCTAssertEqual(makeState()[keyPath: setting], !original, "\(title) is not saved")
        }
    }

    func testMenuBarPopUpDrivesTheCounterMode() throws {
        let popUp = try control(SettingsPopUpButton.self, titled: "Show in menu bar")
        XCTAssertEqual(popUp.itemTitles, MenuBarCounterMode.allCases.map(\.title))
        popUp.selectItem(withTitle: MenuBarCounterMode.dueToday.title)
        XCTAssertTrue(popUp.sendAction(popUp.action, to: popUp.target))
        XCTAssertEqual(appState.menuBarCounterMode, .dueToday)
        XCTAssertEqual(makeState().menuBarCounterMode, .dueToday)
    }

    func testResetBringsBackThePopoverSizes() async throws {
        controller.select(.tasks)
        let button = try control(SettingsButton.self, titled: "Reset popover size")
        XCTAssertFalse(button.isEnabled)
        appState.setPopoverSize(CGSize(width: 500, height: 600), sideBySide: false)
        appState.setPopoverSize(CGSize(width: 900, height: 600), sideBySide: true)
        await waitUntil("there is a size to reset") { button.isEnabled }

        button.performClick(nil)
        await waitUntil("nothing is left to reset") { !button.isEnabled }
        for state in [try XCTUnwrap(appState), makeState()] {
            XCTAssertFalse(state.hasCustomPopoverSize)
            XCTAssertNil(state.popoverSize(sideBySide: false))
            XCTAssertNil(state.popoverSize(sideBySide: true))
        }
    }

    /// Rebuilding the rows on a change would drop keyboard focus and the
    /// VoiceOver cursor every time a setting is flipped.
    func testChangingASettingKeepsTheSameControls() async throws {
        controller.select(.tasks)
        let toggle = try control(SettingsSwitch.self, titled: "Reduce transparency")
        appState.reduceTransparency = true
        await waitUntil("the switch follows the setting") { toggle.state == .on }
        XCTAssertTrue(try control(SettingsSwitch.self, titled: "Reduce transparency") === toggle)

        appState.reduceTransparency = false
        await waitUntil("the switch follows a second change") { toggle.state == .off }
    }

    func testEveryControlHasAnAccessibilityLabel() throws {
        for pane in SettingsPane.allCases {
            controller.select(pane)
            for control in views(of: NSControl.self, in: try contentView())
            where control is SettingsSwitch || control is SettingsPopUpButton || control is SettingsButton {
                let label = control.accessibilityLabel() ?? (control as? NSButton)?.title ?? ""
                XCTAssertFalse(label.isEmpty, "\(pane.title) has an unlabeled \(type(of: control))")
            }
        }
    }

    /// Tab moves through a pane from top to bottom.
    func testTabOrderFollowsTheRows() throws {
        controller.select(.tasks)
        let window = try XCTUnwrap(controller.window)
        try contentView().layoutSubtreeIfNeeded()
        window.recalculateKeyViewLoop()
        let switches = views(of: SettingsSwitch.self, in: try contentView())
        XCTAssertEqual(switches.count, 3)
        for (current, next) in zip(switches, switches.dropFirst()) {
            XCTAssertTrue(current.acceptsFirstResponder)
            var view = current.nextKeyView
            var steps = 0
            while let candidate = view, !(candidate is SettingsSwitch), steps < 50 {
                view = candidate.nextKeyView
                steps += 1
            }
            XCTAssertTrue(view === next, "Tab leaves \(current.accessibilityLabel() ?? "") for the wrong control")
        }
    }

    // MARK: - Account

    func testAccountRowFollowsSignInState() async throws {
        controller.select(.account)
        let row = try XCTUnwrap(views(of: SettingsRowView.self, in: try contentView()).first)
        let button = try XCTUnwrap(views(of: SettingsButton.self, in: row).first)
        XCTAssertEqual(row.title, "Not signed in")
        XCTAssertTrue(button.isHidden)

        appState.isSignedIn = true
        appState.googleAccountProfile = GoogleAccountProfile(email: "you@example.com")
        await waitUntil("the account shows") { row.title == "you@example.com" }
        XCTAssertFalse(button.isHidden)
        XCTAssertEqual(button.title, "Disconnect…")
    }

    // MARK: - Updates

    /// Only the direct download may offer updates (guideline 2.4.5(vii)).
    func testUpdateControlsExistOnlyInTheDirectDownload() throws {
        let toggle = views(of: SettingsSwitch.self, in: try contentView())
            .first { $0.accessibilityLabel() == "Automatically check for updates" }
        let check = views(of: SettingsButton.self, in: try contentView()).first { $0.title == "Check Now" }
        #if DIRECT_DOWNLOAD_BUILD
        let updates = SoftwareUpdateService.shared
        let original = updates.automaticallyChecksForUpdates
        defer { updates.automaticallyChecksForUpdates = original }
        try XCTUnwrap(toggle).performClick(nil)
        XCTAssertEqual(updates.automaticallyChecksForUpdates, !original)
        XCTAssertEqual(try XCTUnwrap(check).isEnabled, updates.canCheckForUpdates)
        #else
        XCTAssertNil(toggle)
        XCTAssertNil(check)
        #endif
    }

    // MARK: - Helpers

    private func makeState() -> AppState {
        AppState(
            authService: GoogleAuthService(keychain: InMemoryKeychainService()),
            userDefaults: userDefaults,
            dueDateNotificationService: TestDueDateNotificationService()
        )
    }

    private func contentView() throws -> NSView {
        try XCTUnwrap(controller.window?.contentViewController?.view)
    }

    private func control<Control: NSControl>(_ type: Control.Type, titled title: String) throws -> Control {
        try XCTUnwrap(
            views(of: type, in: try contentView()).first { $0.accessibilityLabel() == title },
            "No control named \(title)"
        )
    }

    private func views<View: NSView>(of type: View.Type, in view: NSView) -> [View] {
        ((view as? View).map { [$0] } ?? []) + view.subviews.flatMap { views(of: type, in: $0) }
    }

    private func waitUntil(_ description: String, _ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting until \(description)")
                return
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}
