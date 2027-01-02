import SwiftUI
import XCTest
@testable import TaskMenu

/// Typing a task in its row, and a new one in a row of its own.
@MainActor
final class IOSInlineEditTests: XCTestCase {
    private var state: AppState!

    private var pane: TaskListPane { state.primaryPane }

    private func start(_ arguments: String...) async {
        state = AppStateFactory.testing(LaunchOptions(arguments: ["TaskMenu", "--testing-window"] + arguments))
        await state.refreshEverything()
        await state.show(.list("seeded-list"), in: pane)
    }

    /// The open ones: completed subtasks stay below a new one.
    private func subtaskTitles(of id: String) -> [String] {
        TaskRows(state: state, pane: pane).active.filter { $0.task.parent == id && !$0.task.isCompleted }.map(\.task.title)
    }

    private func newEdit(under parentID: String? = nil) throws -> InlineEdit {
        try XCTUnwrap(state.newInlineEdit(in: pane, parentID: parentID))
    }

    // MARK: - New tasks

    func testReturnAddsOneAfterTheOtherAtTheEnd() async throws {
        await start()
        XCTAssertTrue(state.addsAtEnd(in: pane))
        let edit = try newEdit()
        for title in ["  First ", "Second"] {
            edit.editor.title = title
            XCTAssertTrue(edit.save(in: state, isLast: true))
            XCTAssertEqual(edit.editor.title, "", "ready for the next one")
        }
        func lastTitles() -> [String] {
            TaskRows(state: state, pane: pane).active.filter { $0.task.parent == nil }.suffix(2).map(\.task.title)
        }
        XCTAssertEqual(lastTitles(), ["First", "Second"])
        await state.waitForPendingEditSync()
        await state.refreshShownList(in: pane)
        XCTAssertEqual(lastTitles(), ["First", "Second"], "Google has them there too")
        XCTAssertNil(state.errorMessage)
    }

    /// The row is drawn again a moment after Return, and until then the field
    /// has the binding from before.
    func testWhatIsTypedRightAfterReturnBelongsToTheNextTask() async throws {
        await start()
        let edit = try newEdit()
        let title = Bindable(edit).title
        title.wrappedValue = "Bread"
        XCTAssertTrue(edit.save(in: state, isLast: true))
        title.wrappedValue = "E"
        XCTAssertEqual(edit.editor.title, "E")
        XCTAssertEqual(edit.addedCount, 1, "the list scrolls to the row again")
    }

    /// Nothing can ask as the row goes away, so the notes are not dropped.
    func testNotesWithoutATitleAreKeptUnderTheirFirstLine() async throws {
        await start()
        let edit = try newEdit()
        edit.editor.notes = "\n  Bring the keys\nand the card"
        XCTAssertTrue(edit.save(in: state, isLast: true))
        let task = try XCTUnwrap(state.tasks.first { $0.title == "Bring the keys" })
        XCTAssertEqual(task.notes, "\n  Bring the keys\nand the card")
    }

    func testAnEmptyRowAddsNothing() async throws {
        await start()
        let before = state.tasks
        let edit = try newEdit()
        edit.editor.title = " \n"
        XCTAssertFalse(edit.save(in: state, isLast: true))
        XCTAssertEqual(state.tasks, before)
    }

    func testAddsEveryDetail() async throws {
        await start()
        let edit = try newEdit()
        let today = Calendar.current.startOfDay(for: Date())
        let tomorrow = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: today))
        edit.editor.title = "Everything"
        edit.editor.notes = "Notes"
        edit.editor.dueDate = today
        edit.editor.deadline = tomorrow
        XCTAssertTrue(edit.save(in: state, isLast: true))
        XCTAssertNil(edit.editor.deadline, "the next one starts afresh")

        await state.waitForPendingEditSync()
        await state.refreshShownList(in: pane)
        let task = try XCTUnwrap(state.tasks.first { $0.title == "Everything" })
        XCTAssertEqual(task.notes, "Notes")
        XCTAssertEqual(task.dueDate, today)
        XCTAssertEqual(task.deadlineDate, tomorrow)
        XCTAssertEqual(state.unsyncedChangeCount, 0)
    }

    func testSubtasksGoLast() async throws {
        await start()
        let before = subtaskTitles(of: "active-parent")
        let edit = try newEdit(under: "active-parent")
        for title in ["First", "Second"] {
            edit.editor.title = title
            edit.save(in: state, isLast: true)
        }
        XCTAssertEqual(subtaskTitles(of: "active-parent"), before + ["First", "Second"])
        await state.waitForPendingEditSync()
        await state.refreshShownList(in: pane)
        XCTAssertEqual(subtaskTitles(of: "active-parent"), before + ["First", "Second"])
    }

    /// What is left in the row is added as it closes, by then maybe with
    /// another list on screen.
    func testGoesToItsOwnListAfterAnotherOneOpened() async throws {
        await start()
        let edit = try newEdit(under: "active-parent")
        edit.editor.title = "Left in the row"
        await state.show(.list("seeded-due-dates"), in: pane)
        XCTAssertTrue(edit.save(in: state, isLast: true))
        await state.waitForPendingEditSync()
        await state.show(.list("seeded-list"), in: pane)
        XCTAssertEqual(subtaskTitles(of: "active-parent").last, "Left in the row")
    }

    func testATaskWhoseParentIsGoneIsStillAdded() async throws {
        await start()
        let edit = try newEdit(under: "active-parent")
        edit.editor.title = "On its own"
        let parent = try XCTUnwrap(state.tasks.first { $0.id == "active-parent" })
        await state.deleteTask(parent)
        XCTAssertTrue(edit.save(in: state, isLast: true))
        XCTAssertEqual(state.tasks.first { $0.title == "On its own" }.map { $0.parent == nil }, true)
    }

    func testChangingTheListLeavesTheParent() async throws {
        await start()
        let edit = try newEdit(under: "active-parent")
        edit.setList("seeded-empty")
        XCTAssertNil(edit.parentID)
        edit.editor.title = "Elsewhere"
        edit.save(in: state, isLast: true)
        XCTAssertEqual(state.tasks(in: "seeded-empty").map(\.title), ["Elsewhere"])
    }

    func testAddsOffline() async throws {
        await start("--offline")
        let edit = try newEdit()
        edit.editor.title = "On the train"
        XCTAssertTrue(edit.save(in: state, isLast: true))
        let task = try XCTUnwrap(state.tasks.first { $0.title == "On the train" })
        XCTAssertTrue(state.isPending(taskID: task.id))
    }

    /// Demo mode has no queue and nothing to send.
    func testAddsAndEditsInTheDemo() async throws {
        state = AppStateFactory.testing(LaunchOptions(isTesting: true, isDemo: true))
        for _ in 0..<200 where state.tasks.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let edit = try newEdit()
        let today = Calendar.current.startOfDay(for: Date())
        edit.editor.title = "Try it"
        edit.editor.deadline = today
        XCTAssertTrue(edit.save(in: state, isLast: true))
        for _ in 0..<200 where !state.tasks.contains(where: { $0.title == "Try it" }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let added = try XCTUnwrap(state.tasks.first { $0.title == "Try it" })
        XCTAssertEqual(added.deadlineDate, today)

        let listID = try XCTUnwrap(pane.selectedListId)
        let editor = TaskEditor(task: added, listID: listID)
        editor.deadline = nil
        editor.save(in: state)
        XCTAssertNil(state.currentTask(added.id, inList: listID)?.deadline)
        XCTAssertEqual(state.pendingEditCount, 0)
    }

    /// "New Task" on the lists screen.
    func testANewTaskGoesToTheDefaultList() async {
        await start("--accounts", "2")
        await state.show(.list("work-team"), in: pane)
        XCTAssertEqual(state.newTaskList?.id, "seeded-list")
    }

    func testOnlyAListInItsOwnOrderKeepsANewTaskLast() async {
        await start()
        XCTAssertNotNil(state.parentForNewLastRow(in: pane))
        state.setSortReversed(true, in: pane)
        XCTAssertFalse(state.addsAtEnd(in: pane))
        state.setSortReversed(false, in: pane)
        state.setSortOrder(.dueDate, in: pane)
        XCTAssertFalse(state.addsAtEnd(in: pane))
        XCTAssertNil(state.parentForNewLastRow(in: pane))
    }

    // MARK: - Existing tasks

    func testSavesTheTitleTypedInARow() async throws {
        await start()
        let task = try XCTUnwrap(state.tasks.first { $0.id == "active-standalone" })
        let edit = InlineEdit(task: task, listID: "seeded-list", shownIn: state.selection(in: pane))
        XCTAssertTrue(edit.edits(task.id, in: state))
        edit.editor.title = "Renamed"
        XCTAssertEqual(edit.shown(task).title, "Renamed")
        XCTAssertFalse(edit.save(in: state, isLast: false), "nothing was added")
        XCTAssertEqual(state.tasks.first { $0.id == task.id }?.title, "Renamed")
    }

    // MARK: - The rows

    func testTheNewRowIsLastOrUnderItsParent() async throws {
        await start()
        let entries = TaskRows(state: state, pane: pane).active
        func ids(_ newRow: TaskSection.NewRow?, of entries: [TaskListTaskEntry]) -> [String] {
            TaskSection.make(entries, in: nil, listID: { _ in "seeded-list" }, newRow: newRow)
                .flatMap { $0.rows.map(\.id) }
        }
        XCTAssertEqual(ids(nil, of: entries), entries.map(\.task.id))
        XCTAssertEqual(ids(.init(listID: "seeded-list"), of: entries).last, TaskListRow.newTaskID)
        let under = ids(.init(listID: "seeded-list", parentID: "active-parent"), of: entries)
        let lastChild = try XCTUnwrap(
            entries.last { $0.task.parent == "active-parent" && !$0.task.isCompleted }?.task.id
        )
        let place = try XCTUnwrap(under.firstIndex(of: TaskListRow.newTaskID))
        XCTAssertEqual(under[place - 1], lastChild)
        XCTAssertEqual(ids(.init(listID: "seeded-list"), of: []), [TaskListRow.newTaskID])
    }

    /// Return leaves the keyboard on an empty field, without a moment in
    /// which nothing has it: that would lose what is typed next.
    func testReturnKeepsTheKeyboardOnAnEmptyField() throws {
        let view = RowTitleFieldView(text: "")
        var typed = ""
        var added: [String] = []
        var closes = 0
        view.onChange = { typed = $0 }
        view.onReturn = {
            guard !typed.isEmpty else { return false }
            added.append(typed)
            typed = ""
            return true
        }
        view.onClose = { closes += 1 }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 300, height: 100)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        view.frame = CGRect(x: 0, y: 0, width: 300, height: 30)
        window.addSubview(view)
        XCTAssertTrue(view.field.isFirstResponder)

        func pressReturn(_ field: UITextView) -> Bool {
            view.textView(field, shouldChangeTextIn: field.selectedRange, replacementText: "\n")
        }
        for title in ["First", "Second", "Third"] {
            let field = view.field
            field.insertText(title)
            XCTAssertFalse(pressReturn(field))
            XCTAssertTrue(view.field.isFirstResponder)
            XCTAssertEqual(view.field.text, "")
            XCTAssertFalse(view.field.isHidden)
            XCTAssertTrue(field.isHidden)
        }
        XCTAssertEqual(added, ["First", "Second", "Third"])
        XCTAssertEqual(closes, 0)
        XCTAssertFalse(pressReturn(view.field))
        XCTAssertEqual(closes, 1, "Return in the empty field closes it")
    }

    /// The keyboard can still correct the old field as it leaves it.
    func testACorrectionAfterReturnStaysOutOfTheNextTitle() throws {
        @MainActor
        final class LateCorrection: NSObject {
            let view: RowTitleFieldView
            private(set) var count = 0
            init(view: RowTitleFieldView) { self.view = view }
            @objc func correct(_ notification: Notification) {
                guard let field = notification.object as? UITextView else { return }
                count += 1
                field.text = "Left six's"
                view.textViewDidChange(field)
            }
        }
        let view = RowTitleFieldView(text: "")
        var typed = ""
        view.onChange = { typed = $0 }
        view.onReturn = {
            typed = ""
            return true
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 300, height: 100)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        view.frame = CGRect(x: 0, y: 0, width: 300, height: 30)
        window.addSubview(view)
        let old = view.field
        XCTAssertTrue(old.isFirstResponder)
        old.insertText("Left six")

        let correction = LateCorrection(view: view)
        NotificationCenter.default.addObserver(
            correction, selector: #selector(LateCorrection.correct), name: UITextView.textDidEndEditingNotification, object: old
        )
        defer { NotificationCenter.default.removeObserver(correction) }
        XCTAssertFalse(view.textView(old, shouldChangeTextIn: old.selectedRange, replacementText: "\n"))
        XCTAssertEqual(correction.count, 1)
        XCTAssertEqual(typed, "")
        XCTAssertEqual(view.field.text, "")
        XCTAssertTrue(view.field.isFirstResponder)
    }

    /// In a long list the keyboard is refused at first. Here another field
    /// refuses to let go of it.
    func testARowRefusedTheKeyboardAsksAgain() async throws {
        final class Holder: NSObject, UITextFieldDelegate {
            var letsGo = false
            func textFieldShouldEndEditing(_ textField: UITextField) -> Bool { letsGo }
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 300, height: 100)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let holder = Holder()
        let other = UITextField(frame: CGRect(x: 0, y: 50, width: 300, height: 30))
        other.delegate = holder
        window.addSubview(other)
        XCTAssertTrue(other.becomeFirstResponder())

        let view = RowTitleFieldView(text: "")
        view.frame = CGRect(x: 0, y: 0, width: 300, height: 30)
        window.addSubview(view)
        XCTAssertFalse(view.field.isFirstResponder)

        holder.letsGo = true
        for _ in 0..<40 where !view.field.isFirstResponder { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(view.field.isFirstResponder)
    }

    /// The list keeps the views of a closed row for the next one.
    func testEveryNewRowTakesTheKeyboard() async throws {
        func titleField(in view: UIView) -> RowTitleFieldView? {
            (view as? RowTitleFieldView).flatMap { $0.field.isFirstResponder ? $0 : nil }
                ?? view.subviews.lazy.compactMap { titleField(in: $0) }.first
        }
        await start()
        let shown = ShownList()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: ListHost(state: state, shown: shown))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        for round in 1...3 {
            shown.wantsNewTask = true
            for _ in 0..<120 where titleField(in: window) == nil { try await Task.sleep(for: .milliseconds(25)) }
            let row = try XCTUnwrap(titleField(in: window), "new row \(round) has no keyboard")
            row.onClose()
            for _ in 0..<120 where titleField(in: window) != nil { try await Task.sleep(for: .milliseconds(25)) }
            XCTAssertNil(titleField(in: window))
            // The row leaves with an animation.
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    private func showWindow(_ views: UIView...) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 300, height: 200)
        window.makeKeyAndVisible()
        for (index, view) in views.enumerated() {
            view.frame = CGRect(x: 0, y: index * 50, width: 300, height: 40)
            window.addSubview(view)
        }
        return window
    }

    /// At the largest text sizes the list takes it away as it draws the row
    /// again.
    func testTheKeyboardTakenAwayAfterALetterComesBack() async throws {
        let view = RowTitleFieldView(text: "Mik")
        let window = try showWindow(view)
        defer { window.isHidden = true }
        view.field.selectedRange = NSRange(location: 2, length: 0)
        view.field.insertText("l")
        XCTAssertTrue(view.field.resignFirstResponder())
        for _ in 0..<40 where !view.field.isFirstResponder { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(view.field.isFirstResponder)
        XCTAssertEqual(view.field.selectedRange.location, 3, "where it was typed")

        // Put away later, such as with the iPad's own key, it stays away.
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(view.field.resignFirstResponder())
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(view.field.isFirstResponder)
    }

    func testTheNotesTakeTheKeyboardAndGiveItBack() async throws {
        let title = RowTitleFieldView(text: "Milk")
        let notes = RowNotesFieldView()
        let window = try showWindow(title)
        defer { window.isHidden = true }
        title.field.insertText("!")
        title.wantsKeyboard = false
        notes.frame = CGRect(x: 0, y: 50, width: 300, height: 40)
        window.addSubview(notes)
        XCTAssertTrue(notes.isFirstResponder)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(notes.isFirstResponder, "the title doesn't take it back")

        notes.removeFromSuperview()
        title.wantsKeyboard = true
        for _ in 0..<40 where !title.field.isFirstResponder { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertTrue(title.field.isFirstResponder)
    }

    /// The list makes room for every line, and so follows the cursor.
    func testTheNotesGrowWithTheirLines() throws {
        let view = RowNotesFieldView()
        var typed = ""
        view.onChange = { typed = $0 }
        let window = try showWindow(view)
        defer { window.isHidden = true }
        func height() -> CGFloat { view.sizeThatFits(CGSize(width: 300, height: CGFloat.greatestFiniteMagnitude)).height }
        let empty = height()
        XCTAssertFalse(view.placeholder.isHidden)
        for text in ["One", "\n", "Two", "\n", "Three"] { view.insertText(text) }
        XCTAssertEqual(typed, "One\nTwo\nThree")
        XCTAssertTrue(view.placeholder.isHidden)
        XCTAssertGreaterThan(height(), empty * 2.5)
        XCTAssertFalse(view.isScrollEnabled)
    }

    func testPastedLinesBecomeOne() {
        let view = RowTitleFieldView(text: "")
        view.field.text = "Milk\nBread\n"
        view.textViewDidChange(view.field)
        XCTAssertEqual(view.field.text, "Milk Bread")
    }
}

@MainActor
@Observable
private final class ShownList {
    var wantsNewTask = false
}

/// The list as `MainView` shows it.
private struct ListHost: View {
    let state: AppState
    @Bindable var shown: ShownList
    @State private var openTask = OpenTask()
    @State private var picks = TaskPicks()

    init(state: AppState, shown: ShownList) {
        self.state = state
        self.shown = shown
    }

    var body: some View {
        NavigationStack {
            TaskListScreen(
                state: state, pane: state.primaryPane, openTask: openTask, picks: picks, selectedTaskID: .constant(nil),
                wantsNewTask: $shown.wantsNewTask, revealedTaskID: .constant(nil)
            )
        }
    }
}
