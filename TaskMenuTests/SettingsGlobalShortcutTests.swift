import AppKit
import Carbon.HIToolbox
import XCTest
@testable import TaskMenu

/// The shortcut from `AppState` to its row in Settings > General: recorded,
/// saved, removed, refused, and out of the way while another is recorded.
@MainActor
final class SettingsGlobalShortcutTests: XCTestCase {
    private var userDefaults: UserDefaults!
    private var suiteName: String!
    private var hotKeys: FakeGlobalHotKeys!
    private var systemShortcuts: FakeSystemShortcuts!
    private var appState: AppState!
    private var controller: SettingsWindowController!
    private var presses = 0

    private let first = GlobalShortcut(keyCode: UInt16(kVK_ANSI_T), modifiers: [.command, .option, .shift], keyLabel: "T")
    private let second = GlobalShortcut(keyCode: UInt16(kVK_ANSI_J), modifiers: [.control, .option], keyLabel: "J")

    override func setUp() async throws {
        suiteName = "dev.crazytan.TaskMenu.tests.shortcut.\(UUID().uuidString)"
        userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        hotKeys = FakeGlobalHotKeys()
        systemShortcuts = FakeSystemShortcuts()
        appState = makeState()
        presses = 0
        appState.activateGlobalShortcut { [weak self] in self?.presses += 1 }
        controller = SettingsWindowController(appState: appState)
    }

    override func tearDown() async throws {
        controller.window?.close()
        controller = nil
        appState = nil
        hotKeys = nil
        systemShortcuts = nil
        userDefaults.removePersistentDomain(forName: suiteName)
        userDefaults = nil
        suiteName = nil
    }

    // MARK: - AppState

    func testThereIsNoShortcutAtFirst() {
        XCTAssertNil(appState.globalShortcut)
        XCTAssertNil(hotKeys.registered)
    }

    func testARecordedShortcutWorksAtOnceAndAfterARelaunch() {
        appState.setGlobalShortcut(first)
        hotKeys.press()
        XCTAssertEqual(presses, 1)

        hotKeys.unregister()
        let relaunched = makeState()
        XCTAssertEqual(relaunched.globalShortcut, first)
        XCTAssertNil(hotKeys.registered, "not before the menu bar app asks for it")
        relaunched.activateGlobalShortcut { [weak self] in self?.presses += 1 }
        hotKeys.press()
        XCTAssertEqual(presses, 2)
    }

    func testARemovedShortcutStaysRemoved() {
        appState.setGlobalShortcut(first)
        appState.setGlobalShortcut(nil)
        XCTAssertNil(hotKeys.registered)
        XCTAssertNil(makeState().globalShortcut)
    }

    func testARefusedShortcutKeepsThePreviousOne() {
        appState.setGlobalShortcut(first)

        hotKeys.taken = [second]
        appState.setGlobalShortcut(second)
        XCTAssertEqual(appState.globalShortcutRefusal, .usedByAnotherApp)

        systemShortcuts.reserved = [second]
        appState.setGlobalShortcut(second)
        XCTAssertEqual(appState.globalShortcutRefusal, .usedByMacOS)

        XCTAssertEqual(appState.globalShortcut, first)
        XCTAssertEqual(hotKeys.registered, first)
        XCTAssertEqual(makeState().globalShortcut, first)

        systemShortcuts.reserved = []
        hotKeys.taken = []
        appState.setGlobalShortcut(second)
        XCTAssertNil(appState.globalShortcutRefusal)
        XCTAssertEqual(hotKeys.registered, second)
    }

    /// ⌘C would no longer copy in any app.
    func testCommandAndOneKeyIsLeftToApps() {
        appState.setGlobalShortcut(first)
        for (key, label) in [(kVK_ANSI_C, "C"), (kVK_ANSI_V, "V"), (kVK_ANSI_Q, "Q"), (kVK_Return, "↩")] {
            appState.setGlobalShortcut(GlobalShortcut(keyCode: UInt16(key), modifiers: [.command], keyLabel: label))
            XCTAssertEqual(appState.globalShortcutRefusal, .leftToApps, label)
            XCTAssertEqual(hotKeys.registered, first, label)
            XCTAssertEqual(makeState().globalShortcut, first, label)
        }
        for modifiers in [[.command, .shift], [.command, .option], [.command, .control], [.control]] as [NSEvent.ModifierFlags] {
            let shortcut = GlobalShortcut(keyCode: UInt16(kVK_ANSI_C), modifiers: modifiers, keyLabel: "C")
            appState.setGlobalShortcut(shortcut)
            XCTAssertNil(appState.globalShortcutRefusal)
            XCTAssertEqual(hotKeys.registered, shortcut)
        }
    }

    /// Another app took it while TaskMenu wasn't running.
    func testAShortcutRefusedAtLaunchIsKeptAndSaysWhy() {
        appState.setGlobalShortcut(first)
        hotKeys.unregister()
        hotKeys.taken = [first]
        let relaunched = makeState()
        relaunched.activateGlobalShortcut {}
        XCTAssertEqual(relaunched.globalShortcut, first)
        XCTAssertEqual(relaunched.globalShortcutRefusal, .usedByAnotherApp)
    }

    // MARK: - Settings

    func testTheRowRecordsAndRemoves() async throws {
        let row = try row()
        let recorder = try recorder()
        XCTAssertEqual(recorder.title, "Record Shortcut")
        XCTAssertEqual(row.detailText, "Opens and pins TaskMenu from any app, or closes it.")

        recorder.performClick(nil)
        XCTAssertEqual(recorder.title, "Type Shortcut…")
        XCTAssertEqual(row.detailText, "Press the new shortcut. Delete removes it, Escape cancels.")
        XCTAssertTrue(recorder.performKeyEquivalent(with: try keyDown(kVK_ANSI_T, [.command, .option, .shift], "t")))
        await settle()
        XCTAssertEqual(appState.globalShortcut?.hasSameKeys(as: first), true)
        XCTAssertFalse(recorder.isRecording)
        XCTAssertTrue(recorder.title.hasPrefix("⌥⇧⌘"))
        XCTAssertEqual(row.detailText, "Opens and pins TaskMenu from any app, or closes it.")

        recorder.performClick(nil)
        recorder.keyDown(with: try keyDown(kVK_Delete, [], "\u{7f}"))
        await settle()
        XCTAssertNil(appState.globalShortcut)
        XCTAssertEqual(recorder.title, "Record Shortcut")
    }

    func testARefusalShowsInRedUntilTheNextRecording() async throws {
        appState.setGlobalShortcut(first)
        systemShortcuts.reserved = [second]
        let row = try row()
        let recorder = try recorder()
        recorder.performClick(nil)
        recorder.apply(.record(second))
        await settle()
        XCTAssertEqual(row.detailText, "Used by macOS. Choose another shortcut.")
        XCTAssertTrue(row.isDetailAnError)
        XCTAssertEqual(recorder.title, "⌥⇧⌘T")

        recorder.performClick(nil)
        XCTAssertFalse(row.isDetailAnError)
        recorder.apply(.cancel)
        await settle()
        XCTAssertEqual(row.detailText, "Opens and pins TaskMenu from any app, or closes it.")
        XCTAssertEqual(appState.globalShortcut, first)
    }

    func testKeysThatCannotBeAShortcutAreWaitedForAgain() throws {
        let recorder = try recorder()
        recorder.performClick(nil)
        recorder.keyDown(with: try keyDown(kVK_ANSI_T, [], "t"))
        XCTAssertTrue(recorder.isRecording)
        XCTAssertNil(appState.globalShortcut)
    }

    /// Otherwise pressing the current keys would open the popover, and they
    /// would never reach Settings.
    func testTheCurrentShortcutIsOffWhileRecording() throws {
        appState.setGlobalShortcut(first)
        let recorder = try recorder()
        recorder.performClick(nil)
        XCTAssertNil(hotKeys.registered)
        recorder.apply(.record(first))
        XCTAssertEqual(hotKeys.registered, first)
        XCTAssertNil(appState.globalShortcutRefusal)
    }

    func testLeavingSettingsEndsRecordingAndTurnsTheShortcutOnAgain() throws {
        appState.setGlobalShortcut(first)
        let window = try XCTUnwrap(controller.window)
        let recorder = try recorder()

        recorder.performClick(nil)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertFalse(recorder.isRecording)
        XCTAssertEqual(hotKeys.registered, first)

        recorder.performClick(nil)
        XCTAssertTrue(recorder.isRecording)
        controller.select(.about)
        XCTAssertFalse(recorder.isRecording)
        XCTAssertEqual(hotKeys.registered, first)
    }

    // MARK: - Helpers

    private func makeState() -> AppState {
        AppState(
            authService: GoogleAuthService(keychain: InMemoryKeychainService()),
            api: DemoTasksAPI(),
            userDefaults: userDefaults,
            dueDateNotificationService: TestDueDateNotificationService(),
            globalHotKeys: hotKeys,
            systemShortcuts: systemShortcuts
        )
    }

    private func row() throws -> SettingsRowView {
        let content = try XCTUnwrap(controller.window?.contentViewController?.view)
        return try XCTUnwrap(views(of: SettingsRowView.self, in: content).first { $0.title == "Keyboard shortcut" })
    }

    private func recorder() throws -> ShortcutRecorderButton {
        try XCTUnwrap(views(of: ShortcutRecorderButton.self, in: row()).first)
    }

    private func views<T: NSView>(of type: T.Type, in view: NSView) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { views(of: type, in: $0) }
    }

    private func keyDown(_ key: Int, _ modifiers: NSEvent.ModifierFlags, _ characters: String) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: controller.window?.windowNumber ?? 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(key)
        ))
    }

    private func settle() async {
        for _ in 0..<20 {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

/// Holds a shortcut without touching the Mac's; `taken` are another app's.
@MainActor
private final class FakeGlobalHotKeys: GlobalHotKeyRegistering {
    private(set) var registered: GlobalShortcut?
    var taken: [GlobalShortcut] = []
    private var onPress: (@MainActor () -> Void)?

    func register(_ shortcut: GlobalShortcut, onPress: @escaping @MainActor () -> Void) -> Bool {
        guard !taken.contains(shortcut) else { return false }
        registered = shortcut
        self.onPress = onPress
        return true
    }

    func unregister() {
        registered = nil
        onPress = nil
    }

    func press() { onPress?() }
}

@MainActor
private final class FakeSystemShortcuts: SystemShortcutChecking {
    var reserved: [GlobalShortcut] = []

    func isReservedBySystem(_ shortcut: GlobalShortcut) -> Bool { reserved.contains(shortcut) }
}
