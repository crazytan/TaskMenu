import SwiftUI
import XCTest
@testable import TaskMenu

/// Selecting several tasks, and the keys of a hardware keyboard.
@MainActor
final class IOSPicksTests: XCTestCase {
    private func task(_ id: String, done: Bool = false) -> TaskItem {
        TaskItem(id: id, title: id, status: done ? .completed : .needsAction, selfLink: nil, updated: nil)
    }

    // MARK: - Selecting

    func testATapSelectsAndASecondTapTakesItBack() {
        let picks = TaskPicks()
        picks.toggle("a")
        XCTAssertTrue(picks.ids.isEmpty, "Only while selecting")
        XCTAssertTrue(picks.isEmpty, "Esc closes the open task")
        picks.startSelecting()
        XCTAssertFalse(picks.isEmpty, "Esc ends the selecting first")
        picks.toggle("a")
        picks.toggle("b")
        picks.toggle("a")
        XCTAssertEqual(picks.ids, ["b"])
        picks.clear()
        XCTAssertFalse(picks.isSelecting)
        XCTAssertTrue(picks.ids.isEmpty)
    }

    func testTheActionsGetTheSelectedTasksThatStillShowInTheirOrder() {
        let picks = TaskPicks()
        picks.startSelecting(["c", "a", "gone"])
        let rows = ["a", "b", "c"].map { task($0) }
        XCTAssertEqual(picks.targets(in: rows, openTask: "b").map(\.id), ["a", "c"])
    }

    func testOneOpenTaskAmongTheSelectedMakesTheButtonMarkDone() {
        XCTAssertTrue(marksDone([task("a", done: true), task("b")]))
        XCTAssertFalse(marksDone([task("a", done: true)]))
    }

    func testASelectedTaskKeepsItsMarkWhenGoogleGivesItAnID() {
        let picks = TaskPicks()
        picks.startSelecting(["local", "b"])
        picks.follow(["local": "google"])
        XCTAssertEqual(picks.ids, ["google", "b"])
    }

    func testTheMoveMenuSaysWhichSubtasksStay() {
        func subtask(_ id: String, of parent: String) -> TaskItem {
            var subtask = task(id)
            subtask.parent = parent
            return subtask
        }
        XCTAssertNil(SelectionBar.moveNote(for: [task("a"), subtask("a1", of: "a")]), "goes with its parent")
        XCTAssertEqual(
            SelectionBar.moveNote(for: [task("a"), subtask("b1", of: "b")]), "1 subtask stays with its parent"
        )
        XCTAssertEqual(
            SelectionBar.moveNote(for: [task("a"), subtask("b1", of: "b"), subtask("c1", of: "c")]),
            "2 subtasks stay with their parents"
        )
    }

    // MARK: - Arrow keys

    func testArrowsStartAtAnEndAndStopAtTheEnds() {
        let picks = TaskPicks()
        picks.moveCursor(by: 1, in: ["a", "b"], openTask: nil)
        XCTAssertEqual(picks.cursor, "a")
        for _ in 0..<3 { picks.moveCursor(by: 1, in: ["a", "b"], openTask: nil) }
        XCTAssertEqual(picks.cursor, "b")
        picks.clear()
        picks.moveCursor(by: -1, in: ["a", "b"], openTask: nil)
        XCTAssertEqual(picks.cursor, "b")
        picks.moveCursor(by: 1, in: [], openTask: nil)
        XCTAssertNil(picks.cursor)
    }

    func testArrowsGoOnFromTheOpenTaskAndEndTheSelection() {
        let picks = TaskPicks()
        picks.startSelecting(["a"])
        picks.moveCursor(by: 1, in: ["a", "b", "c"], openTask: "b")
        XCTAssertEqual(picks.cursor, "c")
        XCTAssertFalse(picks.isSelecting)
        XCTAssertEqual(picks.targets(in: [task("b"), task("c")], openTask: "b").map(\.id), ["c"])
    }

    func testArrowsGoOnWhereATickedTaskWas() {
        for (step, next) in [(1, "c"), (-1, "a")] {
            let picks = TaskPicks()
            picks.moveCursor(by: 1, in: ["a", "b", "c"], openTask: "a")
            XCTAssertEqual(picks.cursor, "b")
            picks.moveCursor(by: step, in: ["a", "c"], openTask: nil)
            XCTAssertEqual(picks.cursor, next)
        }
    }

    // MARK: - Keys

    func testKeysWaitForTheirScreenInOrder() {
        let keys = KeyCommands()
        keys.send(.nextTask)
        XCTAssertEqual(keys.pressCount, 0, "Nothing on screen to act on")
        keys.isActive = true
        [.nextTask, .nextTask, .settings, .open].forEach(keys.send)
        XCTAssertEqual(keys.take { $0 == .settings }, [.settings])
        XCTAssertEqual(keys.take { $0 != .settings }, [.nextTask, .nextTask, .open])
        XCTAssertTrue(keys.take { _ in true }.isEmpty)
    }

    func testWhileTypingOnlyTheKeysTextHasNoUseForWork() {
        let keys = KeyCommands()
        keys.isActive = true
        NotificationCenter.default.post(name: UITextField.textDidBeginEditingNotification, object: nil)
        XCTAssertEqual(KeyCommand.allCases.filter(keys.isEnabled), [.newTask, .refresh, .settings])
        NotificationCenter.default.post(name: UITextField.textDidEndEditingNotification, object: nil)
        XCTAssertEqual(
            KeyCommand.allCases.filter(keys.isEnabled),
            KeyCommand.allCases.filter { $0 != .leftList && $0 != .rightList }
        )
    }

    func testUnderAnOpenTaskTheListGetsNoKeys() {
        let keys = KeyCommands()
        keys.isActive = true
        keys.showsList = false
        KeyCommand.allCases.forEach(keys.send)
        XCTAssertEqual(keys.take { _ in true }, [.settings])
    }

    func testReturnDeleteAndEscWorkOnlyWithoutAModifier() {
        let expected: [(UIKeyboardHIDUsage, KeyCommand)] = [
            (.keyboardReturnOrEnter, .open), (.keyboardDeleteOrBackspace, .delete), (.keyboardEscape, .endSelection)
        ]
        for (code, command) in expected {
            XCTAssertEqual(KeyCatcherView.command(for: code, modifiers: []), command)
            XCTAssertNil(KeyCatcherView.command(for: code, modifiers: .command))
        }
        XCTAssertNil(KeyCatcherView.command(for: .keyboardA, modifiers: []))
    }

    /// iPadOS drops a whole menu that has a key of its own menus.
    func testNoTwoMenuKeysAreTheSameNorTheSystems() {
        let shortcuts = KeyCommand.allCases.compactMap(\.shortcut)
        XCTAssertEqual(Set(shortcuts).count, shortcuts.count)
        XCTAssertTrue(Set(shortcuts).isDisjoint(with: [KeyboardShortcut("a"), KeyboardShortcut("f")]))
    }
}
