import AppKit
import ServiceManagement
import XCTest
@testable import TaskMenu

final class SettingsLaunchAtLoginTests: XCTestCase {
    func testEnablingWithRequiresApprovalStatusNeedsNotice() {
        XCTAssertTrue(
            SettingsLaunchAtLogin.needsApprovalNotice(enabling: true, status: .requiresApproval)
        )
    }

    func testEnablingWithEnabledStatusNeedsNoNotice() {
        XCTAssertFalse(
            SettingsLaunchAtLogin.needsApprovalNotice(enabling: true, status: .enabled)
        )
    }

    func testEnablingWithOtherStatusesNeedsNoNotice() {
        XCTAssertFalse(
            SettingsLaunchAtLogin.needsApprovalNotice(enabling: true, status: .notRegistered)
        )
        XCTAssertFalse(
            SettingsLaunchAtLogin.needsApprovalNotice(enabling: true, status: .notFound)
        )
    }

    func testDisablingNeverNeedsNotice() {
        for status: SMAppService.Status in [.requiresApproval, .enabled, .notRegistered, .notFound] {
            XCTAssertFalse(
                SettingsLaunchAtLogin.needsApprovalNotice(enabling: false, status: status),
                "Disabling should not surface an approval notice for status \(status)"
            )
        }
    }
}

/// The "Launch at login" switch goes through the injected service, never
/// `SMAppService` directly, so neither tests nor the `--testing-window`
/// launch register the build as a real login item.
@MainActor
final class SettingsLaunchAtLoginSwitchTests: XCTestCase {
    func testSwitchReflectsAndDrivesTheInjectedService() throws {
        let suiteName = "dev.crazytan.TaskMenu.tests.launchatlogin.\(UUID().uuidString)"
        let userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let appState = AppState(
            authService: GoogleAuthService(keychain: InMemoryKeychainService()),
            userDefaults: userDefaults,
            dueDateNotificationService: TestDueDateNotificationService()
        )
        let service = RecordingLaunchAtLoginService()
        let controller = SettingsWindowController(appState: appState, launchAtLoginService: service)
        defer { controller.window?.close() }
        let contentViewController = try XCTUnwrap(controller.window?.contentViewController)
        contentViewController.loadViewIfNeeded()

        var toggle = try XCTUnwrap(launchAtLoginSwitch(in: contentViewController.view))
        XCTAssertEqual(toggle.state, .off)

        toggle.state = .on
        XCTAssertTrue(toggle.sendAction(toggle.action, to: toggle.target))
        XCTAssertEqual(service.calls, ["register"])
        toggle = try XCTUnwrap(launchAtLoginSwitch(in: contentViewController.view))
        XCTAssertEqual(toggle.state, .on, "the re-rendered switch follows the service's status")

        toggle.state = .off
        XCTAssertTrue(toggle.sendAction(toggle.action, to: toggle.target))
        XCTAssertEqual(service.calls, ["register", "unregister"])
        toggle = try XCTUnwrap(launchAtLoginSwitch(in: contentViewController.view))
        XCTAssertEqual(toggle.state, .off)
    }

    private func launchAtLoginSwitch(in view: NSView) -> NSSwitch? {
        if let toggle = view as? NSSwitch, toggle.accessibilityLabel() == "Launch at login" {
            return toggle
        }
        for subview in view.subviews {
            if let found = launchAtLoginSwitch(in: subview) { return found }
        }
        return nil
    }
}

@MainActor
private final class RecordingLaunchAtLoginService: LaunchAtLoginServicing {
    private(set) var status: SMAppService.Status = .notRegistered
    private(set) var calls: [String] = []

    func register() throws {
        calls.append("register")
        status = .enabled
    }

    func unregister() throws {
        calls.append("unregister")
        status = .notRegistered
    }

    func openSystemSettingsLoginItems() {
        calls.append("openSystemSettingsLoginItems")
    }
}
