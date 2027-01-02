import AppKit
import Carbon.HIToolbox
import XCTest
@testable import TaskMenu

/// The shortcut value, what a key press means while recording, macOS's own
/// shortcuts and the real hot key registration.
@MainActor
final class GlobalShortcutTests: XCTestCase {
    func testShownInTheOrderMenusUse() {
        let all = GlobalShortcut(keyCode: UInt16(kVK_ANSI_K), modifiers: [.command, .shift, .control, .option], keyLabel: "K")
        XCTAssertEqual(all.displayString, "⌃⌥⇧⌘K")
    }

    func testNeedsCommandOrControl() {
        func has(_ modifiers: NSEvent.ModifierFlags) -> Bool {
            GlobalShortcut(keyCode: 1, modifiers: modifiers, keyLabel: "S").hasRequiredModifier
        }
        XCTAssertTrue(has([.command]))
        XCTAssertTrue(has([.control, .shift]))
        XCTAssertFalse(has([.option]))
        XCTAssertFalse(has([.option, .shift]))
        XCTAssertFalse(has([]))
    }

    func testModifiersMatchAppKitAndCarbon() {
        let pairs: [(NSEvent.ModifierFlags, Int)] = [
            (.command, cmdKey), (.option, optionKey), (.control, controlKey), (.shift, shiftKey)
        ]
        for (flag, carbon) in pairs {
            let shortcut = GlobalShortcut(keyCode: 1, modifiers: [flag, .capsLock, .function], keyLabel: "S")
            XCTAssertEqual(shortcut.modifiers, flag, "Caps Lock and Fn are left out")
            XCTAssertEqual(shortcut.carbonModifiers, UInt32(carbon))
        }
    }

    func testEscapeCancelsAndDeleteClears() {
        XCTAssertEqual(interpret(kVK_Escape, [], "\u{1b}"), .cancel)
        XCTAssertEqual(interpret(kVK_Delete, [], "\u{7f}"), .clear)
        XCTAssertEqual(interpret(kVK_ForwardDelete, [.function], "\u{f728}"), .clear)
    }

    func testRecordsAnyKeyWithCommandOrControl() {
        XCTAssertEqual(interpret(kVK_ANSI_J, [.control, .option], "j"), record(kVK_ANSI_J, [.control, .option], "J"))
        XCTAssertEqual(interpret(kVK_Space, [.command, .shift], " "), record(kVK_Space, [.command, .shift], "Space"))
        XCTAssertEqual(interpret(kVK_LeftArrow, [.control, .function], "\u{f702}"), record(kVK_LeftArrow, [.control], "←"))
        XCTAssertEqual(interpret(kVK_Escape, [.command], "\u{1b}"), record(kVK_Escape, [.command], "⎋"))
    }

    func testRejectsTypingAndKeysWithoutAName() {
        XCTAssertEqual(interpret(kVK_ANSI_T, [], "t"), .reject)
        XCTAssertEqual(interpret(kVK_ANSI_T, [.shift], "t"), .reject)
        XCTAssertEqual(interpret(kVK_ANSI_T, [.option], "t"), .reject)
        XCTAssertEqual(interpret(kVK_Help, [.command], "\u{f746}"), .reject)
        XCTAssertEqual(interpret(kVK_ANSI_Grave, [.command], ""), .reject)
    }

    func testMacOSShortcutsAreReserved() {
        let turnedOn = CarbonSystemShortcuts { [(keyCode: UInt16(kVK_ANSI_J), carbonModifiers: UInt32(controlKey))] }
        XCTAssertTrue(turnedOn.isReservedBySystem(shortcut(kVK_ANSI_J, [.control], "J")))
        XCTAssertFalse(turnedOn.isReservedBySystem(shortcut(kVK_ANSI_J, [.control, .shift], "J")))

        let notListed = CarbonSystemShortcuts { [] }
        XCTAssertTrue(notListed.isReservedBySystem(shortcut(kVK_Space, [.command], "Space")))
        XCTAssertFalse(notListed.isReservedBySystem(shortcut(kVK_ANSI_T, [.command, .option, .shift], "T")))
    }

    /// The keys are too odd for anything else to hold.
    func testTheSameKeysCanBeRegisteredAgain() {
        let service = CarbonGlobalHotKeyService()
        defer { service.unregister() }
        let odd = shortcut(kVK_F19, [.control, .option, .shift, .command], "F19")
        XCTAssertTrue(service.register(odd) {})
        XCTAssertTrue(service.register(odd) {})
        service.unregister()
        XCTAssertTrue(service.register(odd) {})
    }

    private func shortcut(_ key: Int, _ modifiers: NSEvent.ModifierFlags, _ label: String) -> GlobalShortcut {
        GlobalShortcut(keyCode: UInt16(key), modifiers: modifiers, keyLabel: label)
    }

    private func record(_ key: Int, _ modifiers: NSEvent.ModifierFlags, _ label: String) -> ShortcutRecorderInput {
        .record(shortcut(key, modifiers, label))
    }

    private func interpret(_ key: Int, _ modifiers: NSEvent.ModifierFlags, _ character: String) -> ShortcutRecorderInput {
        ShortcutRecorderInput.interpret(keyCode: UInt16(key), modifiers: modifiers, character: character)
    }
}
