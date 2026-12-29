import AppKit
import XCTest
@testable import TaskMenu

@MainActor
final class TaskMenuAppTests: XCTestCase {
    func testRuntimeDetectsUnitTesting() {
        XCTAssertTrue(TaskMenuApp.isUnitTesting)
    }

    func testUIModeDefaultsToMenuBar() {
        XCTAssertEqual(
            TaskMenuApp.uiMode(arguments: ["TaskMenu"]),
            .menuBar
        )
    }

    func testUIModeDetectsTestingWindowArgument() {
        XCTAssertEqual(
            TaskMenuApp.uiMode(arguments: ["TaskMenu", "--testing-window"]),
            .testingWindow
        )
    }

    func testUIModeIgnoresUnknownArguments() {
        XCTAssertEqual(
            TaskMenuApp.uiMode(arguments: ["TaskMenu", "--seeded-tasks"]),
            .menuBar
        )
    }

    func testCaptureScreenIsNilWithoutTheFlag() {
        XCTAssertNil(TaskMenuApp.captureScreen(arguments: ["TaskMenu", "--testing-window"]))
    }

    func testCaptureScreenParsesEachKnownScreen() {
        for screen in [TaskMenuApp.CaptureScreen.list, .task, .settings] {
            XCTAssertEqual(
                TaskMenuApp.captureScreen(arguments: ["TaskMenu", "--capture", screen.rawValue]),
                screen
            )
        }
    }

    func testWindowIsAnnouncedForCapturesAndOnRequest() {
        XCTAssertFalse(TaskMenuApp.announcesWindow(arguments: ["TaskMenu", "--testing-window"]))
        XCTAssertFalse(TaskMenuApp.announcesWindow(arguments: ["TaskMenu", "--capture", "nope"]))
        XCTAssertTrue(TaskMenuApp.announcesWindow(arguments: ["TaskMenu", "--capture", "list"]))
        XCTAssertTrue(TaskMenuApp.announcesWindow(arguments: ["TaskMenu", "--announce-window"]))
    }

    func testCaptureScreenIsNilForUnknownOrMissingValue() {
        XCTAssertNil(TaskMenuApp.captureScreen(arguments: ["TaskMenu", "--capture", "nope"]))
        XCTAssertNil(TaskMenuApp.captureScreen(arguments: ["TaskMenu", "--capture"]))
    }

    func testApplicationMainInstallsDelegate() throws {
        let delegate = try XCTUnwrap(TaskMenuApplication.installedDelegate)

        XCTAssertTrue(NSApplication.shared.delegate === delegate)
    }

    func testAppDelegateReusesSharedAppState() {
        let delegate = TaskMenuAppDelegate()
        let firstState = delegate.appState
        let secondState = delegate.appState

        XCTAssertTrue(firstState === secondState)
    }

    func testSettingsFlagNamesAPane() {
        XCTAssertEqual(TaskMenuApp.settingsPane(arguments: ["TaskMenu", "--settings", "about"]), .about)
        XCTAssertNil(TaskMenuApp.settingsPane(arguments: ["TaskMenu", "--settings", "nope"]))
        XCTAssertNil(TaskMenuApp.settingsPane(arguments: ["TaskMenu", "--settings"]))
    }
}
