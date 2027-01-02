import XCTest
@testable import TaskMenu

/// The open task's own circle, × and what Escape asks before it drops an edit.
@MainActor
final class TaskDetailDoneTests: XCTestCase {
    private final class Dismissals {
        var count = 0
    }

    private let suiteName = "TaskDetailDoneTests"

    override func tearDown() async throws {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    private func makeState() async throws -> AppState {
        let api = TestingWindowTasksAPI()
        let state = AppState(api: api, userDefaults: try XCTUnwrap(UserDefaults(suiteName: suiteName)))
        state.isSignedIn = true
        state.taskLists = try await api.listTaskLists()
        state.selectedListId = state.taskLists.first?.id
        await state.refreshTasks()
        return state
    }

    private func makeEditor(
        _ state: AppState, task: TaskItem
    ) -> (editor: TaskDetailAppKitViewController, dismissals: Dismissals) {
        let dismissals = Dismissals()
        let editor = TaskDetailAppKitViewController(appState: state, task: task) { dismissals.count += 1 }
        _ = editor.view
        return (editor, dismissals)
    }

    /// An open task with one open and one completed subtask.
    private func parent(in state: AppState) throws -> TaskItem {
        try XCTUnwrap(state.tasks.first { $0.id == "active-parent" })
    }

    private func wait(
        _ what: String, file: StaticString = #filePath, line: UInt = #line, until condition: () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(3)
        while !condition() {
            guard Date() < deadline else { return XCTFail("timed out waiting for \(what)", file: file, line: line) }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func isCompleted(_ id: String, in state: AppState) -> Bool {
        state.tasks.first { $0.id == id }?.isCompleted == true
    }

    func testTheCircleSavesWhatIsTypedThenTicksAndStaysOpen() async throws {
        let state = try await makeState()
        let task = try parent(in: state)
        let (editor, dismissals) = makeEditor(state, task: task)
        editor.titleField.stringValue = "Renamed first"

        try XCTUnwrap(editor.doneCircle).performClick(nil)
        XCTAssertTrue(editor.titleField.isCrossedOut, "shown at once")
        XCTAssertEqual(editor.titleField.stringValue, "Renamed first")
        await wait("the tick") { isCompleted(task.id, in: state) }

        XCTAssertEqual(state.tasks.first { $0.id == task.id }?.title, "Renamed first")
        XCTAssertEqual(dismissals.count, 0)
        XCTAssertEqual(editor.doneCircle?.toolTip, "Mark incomplete")
    }

    func testASecondClickReopensTheSubtasksTheFirstTicked() async throws {
        let state = try await makeState()
        let task = try parent(in: state)
        let open = state.tasks.filter { $0.parent == task.id && !$0.isCompleted }.map(\.id)
        let done = state.tasks.filter { $0.parent == task.id && $0.isCompleted }.map(\.id)
        let (editor, _) = makeEditor(state, task: task)

        editor.toggleDone()
        await wait("the tick") { isCompleted(task.id, in: state) && open.allSatisfy { isCompleted($0, in: state) } }
        editor.toggleDone()
        await wait("the undo") { !isCompleted(task.id, in: state) && !open.contains { isCompleted($0, in: state) } }

        XCTAssertTrue(done.allSatisfy { isCompleted($0, in: state) }, "ticked before, so still ticked")
        XCTAssertFalse(editor.titleField.isCrossedOut)
    }

    func testTwoQuickClicksLeaveTheTaskOpen() async throws {
        let state = try await makeState()
        let task = try parent(in: state)
        let (editor, _) = makeEditor(state, task: task)

        editor.toggleDone()
        editor.toggleDone()
        try await Task.sleep(nanoseconds: 300_000_000)

        XCTAssertFalse(isCompleted(task.id, in: state))
        XCTAssertEqual(editor.doneCircle?.toolTip, "Mark complete")
    }

    func testCloseSavesTheTitleAndASubtaskBeingTyped() async throws {
        let state = try await makeState()
        let task = try parent(in: state)
        let (editor, dismissals) = makeEditor(state, task: task)
        editor.titleField.stringValue = "Saved by ×"
        editor.openAddSubtaskField()
        editor.addSubtaskField?.stringValue = "Half typed"

        XCTAssertEqual(editor.backButton?.toolTip, "Save and close")
        editor.saveAndClose()
        await wait("the editor to close") { dismissals.count == 1 }
        await wait("the subtask") { state.tasks.contains { $0.title == "Half typed" && $0.parent == task.id } }
        XCTAssertEqual(state.tasks.first { $0.id == task.id }?.title, "Saved by ×")
        XCTAssertNil(state.alerts.current)
    }

    func testEscapeClosesAtOnceWhenNothingChanged() async throws {
        let state = try await makeState()
        let (editor, dismissals) = makeEditor(state, task: try parent(in: state))
        editor.cancelOperation(nil)
        XCTAssertNil(state.alerts.current)
        XCTAssertEqual(dismissals.count, 1)
    }

    func testEscapeAsksBeforeItDropsAnEdit() async throws {
        let state = try await makeState()
        let task = try parent(in: state)
        let (editor, dismissals) = makeEditor(state, task: task)
        editor.titleField.stringValue = "Not saved"

        editor.cancelOperation(nil)
        XCTAssertEqual(state.alerts.current, TaskDetailEditing.discardAlert())
        XCTAssertEqual(dismissals.count, 0)

        // Return and a second Escape keep editing.
        state.alerts.cancel()
        XCTAssertEqual(dismissals.count, 0)
        XCTAssertEqual(editor.titleField.stringValue, "Not saved")

        editor.cancelOperation(nil)
        state.alerts.answer(try XCTUnwrap(state.alerts.current?.buttons.last))
        XCTAssertEqual(dismissals.count, 1)
        XCTAssertEqual(state.tasks.first { $0.id == task.id }?.title, task.title)
    }

    func testEscapeAsksBeforeItDropsASubtaskBeingTyped() async throws {
        let state = try await makeState()
        let (editor, dismissals) = makeEditor(state, task: try parent(in: state))
        editor.openAddSubtaskField()
        let field = try XCTUnwrap(editor.addSubtaskField)
        field.stringValue = "Half typed"

        field.onEscape?()
        XCTAssertEqual(state.alerts.current, .discardSubtask)
        state.alerts.cancel()
        XCTAssertEqual(editor.addSubtaskField?.stringValue, "Half typed")

        editor.cancelOperation(nil)
        XCTAssertEqual(state.alerts.current, TaskDetailEditing.discardAlert())
        state.alerts.cancel()

        field.onEscape?()
        state.alerts.answer(try XCTUnwrap(state.alerts.current?.buttons.last))
        XCTAssertNil(editor.addSubtaskField)
        XCTAssertEqual(dismissals.count, 0)
    }

    // MARK: - Outside the open task

    func testEscapeAsksBeforeItDropsANewTask() async throws {
        let quickAdd = TaskQuickAddView()
        var question: InAppAlert?
        var discard: (@MainActor () -> Void)?
        quickAdd.confirmDiscard = { question = $0; discard = $1 }
        let field = try XCTUnwrap(descendants(of: TaskMenuTextField.self, in: quickAdd).first)
        field.stringValue = "Half typed"

        field.onEscape?()
        XCTAssertEqual(question, .discardNewTask)
        XCTAssertEqual(field.stringValue, "Half typed")
        discard?()
        XCTAssertEqual(field.stringValue, "")
    }

    private func descendants<View: NSView>(of type: View.Type, in view: NSView) -> [View] {
        view.subviews.flatMap { [$0 as? View].compactMap { $0 } + descendants(of: type, in: $0) }
    }

    private func renderHeader(_ header: TaskListHeaderView, composing: Bool) {
        header.render(
            listTitle: "Inbox",
            taskLists: [TaskList(id: "inbox", title: "Inbox", selfLink: nil, updated: nil)],
            selectedListID: "inbox",
            sortOrder: .myOrder,
            isLoading: false,
            isComposingNewList: composing
        )
    }

    func testAListNameIsAskedAboutAndKeptWhenItsFieldCloses() throws {
        let header = TaskListHeaderView()
        var question: InAppAlert?
        var discard: (@MainActor () -> Void)?
        var cancels = 0
        header.confirmDiscard = { question = $0; discard = $1 }
        header.onCancelNewList = { cancels += 1 }
        renderHeader(header, composing: true)
        let field = try XCTUnwrap(
            descendants(of: TaskMenuTextField.self, in: header)
                .first { $0.accessibilityLabel() == "New list name" }
        )
        field.stringValue = "Garden"

        // Closed by something else: still there the next time.
        renderHeader(header, composing: false)
        renderHeader(header, composing: true)
        XCTAssertEqual(field.stringValue, "Garden")

        field.onEscape?()
        XCTAssertEqual(question, .discardListName)
        XCTAssertEqual(cancels, 0)
        discard?()
        XCTAssertEqual(cancels, 1)
        renderHeader(header, composing: false)
        renderHeader(header, composing: true)
        XCTAssertEqual(field.stringValue, "")
    }
}
