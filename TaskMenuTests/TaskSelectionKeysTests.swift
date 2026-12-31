import AppKit
import XCTest
@testable import TaskMenu

/// Space and Delete on the task selected in the list: what they do, what is
/// selected afterwards, and when they do nothing.
@MainActor
final class TaskSelectionKeysTests: XCTestCase {
    private var harness: TaskSelectionHarness!

    override func tearDown() async throws {
        harness?.tearDown()
        harness = nil
    }

    private func makeHarness(sideEffects: (AppState) -> Void = { _ in }) async throws {
        harness = try await TaskSelectionHarness()
        sideEffects(harness.state)
        await harness.settle()
    }

    // MARK: - Which keys

    func testOnlyThePlainKeysCount() {
        typealias Keys = TaskListKeyboardCommands
        XCTAssertEqual(Keys.selectionCommand(keyCode: 49, modifierFlags: []), .toggleCompletion)
        XCTAssertEqual(Keys.selectionCommand(keyCode: 51, modifierFlags: []), .delete)
        XCTAssertEqual(Keys.selectionCommand(keyCode: 117, modifierFlags: [.function]), .delete)
        XCTAssertEqual(Keys.selectionCommand(keyCode: 53, modifierFlags: []), .clear)
        XCTAssertNil(Keys.selectionCommand(keyCode: 36, modifierFlags: []))
        for flags in [NSEvent.ModifierFlags.command, .option, .control, .shift] {
            XCTAssertNil(Keys.selectionCommand(keyCode: 49, modifierFlags: flags))
            XCTAssertNil(Keys.selectionCommand(keyCode: 51, modifierFlags: flags))
        }
    }

    // MARK: - Space

    func testSpaceCompletesTheTaskAndSelectsTheNextOne() async throws {
        try await makeHarness()
        harness.select(["today-invoice"])
        try harness.press(.space)
        await harness.wait("the task to be done") { self.harness.isCompleted("today-invoice") == true }
        await harness.wait("the next task") { self.harness.selectedIDs == ["today-walk"] }
    }

    func testSpaceOnAParentSkipsItsSubtasks() async throws {
        try await makeHarness()
        harness.select(["today-review"])
        try harness.press(.space)
        await harness.wait("the next task") { self.harness.selectedIDs == ["today-invoice"] }
        XCTAssertEqual(harness.isCompleted("today-review-api"), true)
    }

    func testSpaceOnTheLastTaskSelectsTheOneAbove() async throws {
        try await makeHarness()
        harness.select(["today-walk"])
        try harness.press(.space)
        await harness.wait("the task above") { self.harness.selectedIDs == ["today-invoice"] }
    }

    func testSpaceOnACompletedTaskReopensIt() async throws {
        try await makeHarness()
        try harness.showCompleted()
        await harness.settle()
        harness.select(["today-inbox"])
        XCTAssertEqual(harness.selectedIDs, ["today-inbox"])
        try harness.press(.space)
        await harness.wait("the task to be open") { self.harness.isCompleted("today-inbox") == false }
        // No completed task is left to select.
        await harness.wait("the selection to go after the pause") { self.harness.selectedIDs.isEmpty }
    }

    func testAHeldSpaceCompletesOnlyOneTask() async throws {
        try await makeHarness()
        harness.select(["today-standup"])
        try harness.press(.space)
        await harness.wait("the next task") { self.harness.selectedIDs == ["today-review"] }
        try harness.press(.space, isRepeat: true)
        await harness.settle()
        XCTAssertEqual(harness.isCompleted("today-review"), false)
    }

    func testASelectionMadeMeanwhileStands() async throws {
        try await makeHarness()
        harness.select(["today-standup"])
        try harness.press(.space)
        harness.select(["today-walk"])
        await harness.wait("the task to be done") { self.harness.isCompleted("today-standup") == true }
        await harness.settle()
        XCTAssertEqual(harness.selectedIDs, ["today-walk"])
    }

    func testTheKeysDoNothingWithNothingSelected() async throws {
        try await makeHarness()
        let before = harness.state.tasks
        harness.select([])
        try harness.press(.space)
        try harness.press(.delete)
        await harness.settle()
        XCTAssertEqual(harness.state.tasks, before)
        XCTAssertNil(harness.state.alerts.current)
    }

    // MARK: - Delete

    func testDeleteAsksWithTheEditorsWords() async throws {
        try await makeHarness()
        harness.select(["today-review"])
        try harness.press(.delete)
        let title = try XCTUnwrap(harness.state.tasks.first { $0.id == "today-review" }).title
        XCTAssertEqual(harness.state.alerts.current, TaskDetailEditing.deleteAlert(title: title, subtaskCount: 2))

        harness.state.alerts.cancel()
        await harness.settle()
        XCTAssertNotNil(harness.isCompleted("today-review"))
        XCTAssertEqual(harness.selectedIDs, ["today-review"])
    }

    func testConfirmingDeletesAndSelectsTheNextTask() async throws {
        try await makeHarness()
        harness.select(["today-review"])
        try harness.press(.forwardDelete)
        harness.state.alerts.answer(.init(title: "Delete", role: .destructive))
        await harness.wait("the task to go") { self.harness.isCompleted("today-review") == nil }
        await harness.wait("the next task") { self.harness.selectedIDs == ["today-invoice"] }
    }

    /// The empty state hides the rows, which would leave the keyboard nowhere.
    func testDeletingTheOnlyTaskPutsTheKeyboardInTheAddField() async throws {
        try await makeHarness { state in
            state.tasks = state.tasks.filter { $0.id == "today-walk" }
        }
        harness.select(["today-walk"])
        try harness.press(.delete)
        harness.state.alerts.answer(.init(title: "Delete", role: .destructive))
        await harness.wait("the add field to have the keyboard") {
            (self.harness.window.firstResponder as? NSTextView)?.isFieldEditor == true
        }
    }
}

/// One list of the demo's "Today" tasks in a window: today-standup,
/// today-review (subtasks today-review-api and today-review-tests),
/// today-invoice, today-walk, and today-inbox, which is completed.
@MainActor
final class TaskSelectionHarness {
    enum Key: UInt16 {
        case space = 49, delete = 51, forwardDelete = 117, escape = 53, enter = 36

        var characters: String {
            switch self {
            case .space: " "
            case .delete: "\u{7f}"
            case .forwardDelete: "\u{F728}"
            case .escape: "\u{1b}"
            case .enter: "\r"
            }
        }
    }

    let state: AppState
    let list: TaskListAppKitViewController
    let window: NSWindow
    let content: TaskListContentView
    let outline: TaskListOutlineView
    private let suiteName = "dev.crazytan.TaskMenu.tests.selection.\(UUID().uuidString)"

    init(api: any TasksAPIProtocol = DemoTasksAPI()) async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        state = AppState(
            api: api,
            userDefaults: defaults,
            dueDateNotificationService: TestDueDateNotificationService(),
            widgetSnapshotPublisher: NoOpTaskWidgetSnapshotPublisher()
        )
        state.isSignedIn = true
        state.hasCompletedInitialTaskLoad = true
        state.taskLists = try await api.listTaskLists()
        state.selectedListId = "demo-today"
        await state.refreshTasks()
        list = TaskListAppKitViewController(
            appState: state, pane: state.primaryPane, onOpenSettings: {}, onRequestClose: {}
        )
        list.prefersReducedMotion = { true }
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 480),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = list
        window.setContentSize(NSSize(width: 320, height: 480))
        window.layoutIfNeeded()
        content = try XCTUnwrap(Self.descendants(of: TaskListContentView.self, in: list.view).first)
        outline = try XCTUnwrap(Self.descendants(of: TaskListOutlineView.self, in: list.view).first)
        await settle()
        XCTAssertTrue(window.makeFirstResponder(outline))
    }

    func tearDown() {
        window.close()
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    var selectedIDs: [String] { content.selectedTasks.map(\.id) }

    func select(_ ids: [String]) {
        outline.selectRowIndexes(
            IndexSet((0..<outline.numberOfRows).filter { content.task(atRow: $0).map { ids.contains($0.id) } ?? false }),
            byExtendingSelection: false
        )
    }

    /// nil when the task is gone.
    func isCompleted(_ id: String) -> Bool? {
        state.tasks.first { $0.id == id }?.isCompleted
    }

    func showCompleted() throws {
        try XCTUnwrap(content.onToggleCompletedSection)()
    }

    var selectionBar: TaskSelectionBar? {
        Self.descendants(of: TaskSelectionBar.self, in: list.view).first
    }

    var isBarShown: Bool { selectionBar?.isHidden == false }

    func pressBarButton(_ label: String) throws {
        let bar = try XCTUnwrap(selectionBar)
        let button = try XCTUnwrap(
            Self.descendants(of: NSButton.self, in: bar).first { $0.accessibilityLabel() == label }, label
        )
        button.performClick(nil)
    }

    func press(_ key: Key, isRepeat: Bool = false) throws {
        outline.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: key.characters,
            charactersIgnoringModifiers: key.characters, isARepeat: isRepeat, keyCode: key.rawValue
        )))
    }

    func settle() async {
        for _ in 0..<10 { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func wait(
        _ what: String,
        file: StaticString = #filePath,
        line: UInt = #line,
        until condition: () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(3)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("timed out waiting for \(what)", file: file, line: line)
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    static func descendants<T: NSView>(of type: T.Type, in view: NSView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { descendants(of: type, in: $0) }
    }
}
