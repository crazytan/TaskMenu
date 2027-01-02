import AppKit
import XCTest
@testable import TaskMenu

/// Review follow-ups for opening a subtask's editor from its parent's (#15):
/// a late save or delete closes only the editor that started it, the
/// subtask push and pop slide like list to editor, the subtask row answers
/// VoiceOver's press, and Escape walks back even when no field has focus.
@MainActor
final class SubtaskEditorNavigationTests: XCTestCase {
    private var window: NSWindow?
    private var suiteName: String!

    override func tearDown() async throws {
        window?.close()
        window = nil
        if let suiteName { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
    }

    // MARK: Fixtures

    /// The demo data ("today-review" has subtasks "today-review-api" and
    /// "today-review-tests"), with edits that can be made slow.
    private func makeState(api: SlowEditsTasksAPI) async -> AppState {
        suiteName = "dev.crazytan.TaskMenu.tests.subtasknav.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        let state = AppState(api: api, userDefaults: defaults)
        state.isSignedIn = true
        state.taskLists = (try? await api.listTaskLists()) ?? []
        state.selectedListId = "demo-today"
        await state.refreshTasks()
        return state
    }

    private func task(_ state: AppState, _ id: String) throws -> TaskItem {
        try XCTUnwrap(state.tasks.first { $0.id == id })
    }

    /// The list page without a window: pushes and pops happen at once.
    private func makeList(_ state: AppState) -> TaskListAppKitViewController {
        let list = TaskListAppKitViewController(appState: state, pane: state.primaryPane, onOpenSettings: {}, onRequestClose: {})
        _ = list.view
        return list
    }

    /// The list page in a window, as in the popover, so slides animate
    /// (unless Reduce Motion) and focus and Escape go through the window.
    private func makeWindowedList(_ state: AppState, reduceMotion: Bool) -> TaskListAppKitViewController {
        let list = TaskListAppKitViewController(appState: state, pane: state.primaryPane, onOpenSettings: {}, onRequestClose: {})
        list.prefersReducedMotion = { reduceMotion }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 560), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = list
        window.setContentSize(NSSize(width: 360, height: 560))
        window.layoutIfNeeded()
        self.window = window
        return list
    }

    /// Fails the test, rather than returning quietly, when `condition`
    /// never holds.
    private func wait(
        _ what: String,
        timeout: TimeInterval = 2,
        file: StaticString = #filePath,
        line: UInt = #line,
        until condition: () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("timed out waiting for \(what)", file: file, line: line)
                return
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func hasFocus(_ field: NSTextField) -> Bool {
        guard let responder = field.window?.firstResponder else { return false }
        if let editor = responder as? NSTextView, editor.isFieldEditor {
            return (editor.delegate as? NSTextField) === field
        }
        return responder === field
    }

    // MARK: 1. A late save or delete closes only its own editor

    /// crazytan's steps: save subtask A slowly, go Back before it lands,
    /// open subtask B and type; A's save landing must leave B open.
    func testALateSaveLeavesAnotherSubtasksEditorOpen() async throws {
        let api = SlowEditsTasksAPI()
        let state = await makeState(api: api)
        let list = makeList(state)
        list.presentTaskDetail(for: try task(state, "today-review"))
        let parentEditor = try XCTUnwrap(list.detailController)

        parentEditor.openSubtask(try task(state, "today-review-api"))
        let editorA = try XCTUnwrap(list.subtaskDetailController)
        editorA.titleField.stringValue = "Renamed A"
        await api.setEditDelay(.milliseconds(400))
        editorA.saveTask()
        editorA.cancelOperation(nil)
        XCTAssertNil(list.subtaskDetailController, "Back before the save lands")

        parentEditor.openSubtask(try task(state, "today-review-tests"))
        let editorB = try XCTUnwrap(list.subtaskDetailController)
        editorB.titleField.stringValue = "Typing in B"

        await wait("A's save to land") { state.tasks.contains { $0.title == "Renamed A" } }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(list.subtaskDetailController === editorB, "A's save must not close B")
        XCTAssertEqual(editorB.titleField.stringValue, "Typing in B")
        XCTAssertTrue(list.detailController === parentEditor)
    }

    func testALateDeleteLeavesAnotherSubtasksEditorOpen() async throws {
        let api = SlowEditsTasksAPI()
        let state = await makeState(api: api)
        let list = makeList(state)
        list.presentTaskDetail(for: try task(state, "today-review"))
        let parentEditor = try XCTUnwrap(list.detailController)

        parentEditor.openSubtask(try task(state, "today-review-api"))
        let editorA = try XCTUnwrap(list.subtaskDetailController)
        await api.setEditDelay(.milliseconds(400))
        editorA.deleteTask()
        editorA.cancelOperation(nil)

        parentEditor.openSubtask(try task(state, "today-review-tests"))
        let editorB = try XCTUnwrap(list.subtaskDetailController)

        await wait("A's delete to land") { !state.tasks.contains { $0.id == "today-review-api" } }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(list.subtaskDetailController === editorB, "A's delete must not close B")
    }

    /// Done on the parent while its save is in flight: a subtask can't be
    /// opened over it, so the save landing closes nothing the user is in.
    func testASubtaskCannotOpenWhileItsParentIsSaving() async throws {
        let api = SlowEditsTasksAPI()
        let state = await makeState(api: api)
        let list = makeList(state)
        list.presentTaskDetail(for: try task(state, "today-review"))
        let parentEditor = try XCTUnwrap(list.detailController)

        await api.setEditDelay(.milliseconds(300))
        parentEditor.saveTask()
        parentEditor.openSubtask(try task(state, "today-review-api"))
        XCTAssertNil(list.subtaskDetailController, "no subtask editor over a closing parent")

        await wait("the parent's save to close it") { list.detailController == nil }
        XCTAssertNil(list.subtaskDetailController)
    }

    // MARK: 2. The subtask push and pop slide like list to editor

    /// Slides finish when the test says so (`ManualSlides`), so nothing
    /// here waits on Core Animation.
    func testTheSubtaskPushAndPopSlideAndEndFocused() async throws {
        let state = await makeState(api: SlowEditsTasksAPI())
        let list = makeWindowedList(state, reduceMotion: false)
        let slides = ManualSlides(on: list)
        list.presentTaskDetail(for: try task(state, "today-review"))
        XCTAssertTrue(list.isTransitioningDetail, "the editor slides in")
        slides.finish()
        XCTAssertFalse(list.isTransitioningDetail)
        let parentEditor = try XCTUnwrap(list.detailController)
        window?.makeFirstResponder(parentEditor.titleField)

        parentEditor.openSubtask(try task(state, "today-review-api"))
        XCTAssertTrue(list.isTransitioningDetail, "the subtask editor slides in")
        parentEditor.openSubtask(try task(state, "today-review-tests"))
        XCTAssertEqual(list.subtaskDetailController?.taskID, "today-review-api", "a second push waits for the slide")
        XCTAssertEqual(slides.count, 1, "the blocked push starts no slide")

        slides.finish()
        XCTAssertFalse(list.isTransitioningDetail)
        let subtaskEditor = try XCTUnwrap(list.subtaskDetailController)
        XCTAssertFalse(subtaskEditor.view.isHidden)
        XCTAssertTrue(parentEditor.view.isHidden)
        XCTAssertTrue(hasFocus(subtaskEditor.titleField))

        subtaskEditor.cancelOperation(nil)
        XCTAssertTrue(list.isTransitioningDetail, "the subtask editor slides out")
        XCTAssertFalse(parentEditor.view.isHidden, "the parent shows behind the slide")

        slides.finish()
        XCTAssertFalse(list.isTransitioningDetail)
        XCTAssertNil(list.subtaskDetailController)
        XCTAssertTrue(list.detailController === parentEditor)
        XCTAssertTrue(hasFocus(parentEditor.titleField))
    }

    /// The real Core Animation slide marks the transition before it yields;
    /// nothing waits for it to end.
    func testARealSlideIsMarkedAsTransitioning() async throws {
        let state = await makeState(api: SlowEditsTasksAPI())
        let list = makeWindowedList(state, reduceMotion: false)
        list.presentTaskDetail(for: try task(state, "today-review"))
        XCTAssertTrue(list.isTransitioningDetail)
    }

    func testReduceMotionSkipsTheSubtaskSlide() async throws {
        let state = await makeState(api: SlowEditsTasksAPI())
        let list = makeWindowedList(state, reduceMotion: true)
        list.presentTaskDetail(for: try task(state, "today-review"))
        XCTAssertFalse(list.isTransitioningDetail)
        let parentEditor = try XCTUnwrap(list.detailController)

        parentEditor.openSubtask(try task(state, "today-review-api"))
        XCTAssertFalse(list.isTransitioningDetail)
        let subtaskEditor = try XCTUnwrap(list.subtaskDetailController)
        XCTAssertTrue(parentEditor.view.isHidden)

        subtaskEditor.cancelOperation(nil)
        XCTAssertFalse(list.isTransitioningDetail)
        XCTAssertNil(list.subtaskDetailController)
        XCTAssertFalse(parentEditor.view.isHidden)
    }

    // MARK: 3. VoiceOver can press the subtask row

    func testVoiceOverPressOpensTheSubtaskAndNamesItOnce() {
        let child = TaskItem(id: "c1", title: "Call the plumber", notes: nil, status: .needsAction, due: nil, selfLink: nil, parent: "p1", position: nil, updated: nil)
        var opened = 0
        let row = TaskDetailSubtaskRow(task: child, onToggle: {}, onOpen: { opened += 1 })

        XCTAssertTrue(row.accessibilityPerformPress())
        XCTAssertEqual(opened, 1)
        XCTAssertEqual(row.accessibilityLabel(), "Call the plumber")

        func labels(in view: NSView) -> [NSTextField] {
            view.subviews.flatMap { sub -> [NSTextField] in
                let own = (sub as? NSTextField).map { [$0] } ?? []
                return own + labels(in: sub)
            }
        }
        let spoken = labels(in: row).filter { $0.isAccessibilityElement() && $0.stringValue == "Call the plumber" }
        XCTAssertTrue(spoken.isEmpty, "the title is read once, as the row's label")
    }

    // MARK: 4. Escape walks back with no field focused

    private func clickEmptySpace(in view: NSView) throws {
        let window = try XCTUnwrap(view.window)
        // Near the bottom-left corner, below the editor's content.
        let local = NSPoint(x: view.bounds.minX + 6, y: view.isFlipped ? view.bounds.maxY - 6 : view.bounds.minY + 6)
        let point = view.convert(local, to: nil)
        let hit = window.contentView?.hitTest(window.contentView?.superview?.convert(point, from: nil) ?? point)
        XCTAssertFalse(hit is NSControl || hit is NSText, "clicked a control: \(String(describing: hit))")
        // Delivered to the view under the point, as the window does for a
        // key window (a test window isn't key, so it would take the click
        // as activation).
        let target = try XCTUnwrap(hit)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
            type == .leftMouseDown ? target.mouseDown(with: event) : target.mouseUp(with: event)
        }
    }

    /// What Escape does in a key window: the field editor or the window
    /// maps it to `cancelOperation:` and sends that up the responder chain
    /// from the first responder. A test window is never key, so the action
    /// starts at the first responder directly instead of through a key event.
    private func pressEscape(in window: NSWindow) throws {
        let responder = try XCTUnwrap(window.firstResponder)
        XCTAssertTrue(
            responder.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: nil),
            "nothing on the responder chain from \(responder) handled Escape"
        )
    }

    func testEscapeWithNoFieldFocusedGoesBackToTheParentThenTheList() async throws {
        let state = await makeState(api: SlowEditsTasksAPI())
        let list = makeWindowedList(state, reduceMotion: true)
        let window = try XCTUnwrap(self.window)
        list.presentTaskDetail(for: try task(state, "today-review"))
        let parentEditor = try XCTUnwrap(list.detailController)
        window.makeFirstResponder(parentEditor.titleField)
        parentEditor.openSubtask(try task(state, "today-review-api"))
        let subtaskEditor = try XCTUnwrap(list.subtaskDetailController)
        window.layoutIfNeeded()

        try clickEmptySpace(in: subtaskEditor.view)
        XCTAssertFalse(window.firstResponder is NSText, "no field has focus after clicking empty space")
        try pressEscape(in: window)
        await wait("Escape to go back to the parent") { list.subtaskDetailController == nil }
        XCTAssertTrue(list.detailController === parentEditor)

        try clickEmptySpace(in: parentEditor.view)
        try pressEscape(in: window)
        await wait("Escape to go back to the list") { list.detailController == nil }
    }

    /// The editors can also open with nothing focused (no field had focus
    /// when the editor and then the subtask editor opened); Escape still
    /// goes back each time.
    func testEscapeWorksWhenEditorsOpenWithNothingFocused() async throws {
        let state = await makeState(api: SlowEditsTasksAPI())
        let list = makeWindowedList(state, reduceMotion: true)
        let window = try XCTUnwrap(self.window)
        window.makeFirstResponder(nil)
        list.presentTaskDetail(for: try task(state, "today-review"))
        let parentEditor = try XCTUnwrap(list.detailController)
        parentEditor.openSubtask(try task(state, "today-review-api"))

        try pressEscape(in: window)
        await wait("Escape to go back to the parent") { list.subtaskDetailController == nil }
        try pressEscape(in: window)
        await wait("Escape to go back to the list") { list.detailController == nil }
    }

    // MARK: 5. Back on the list, the list has focus

    /// The task rows (the outline view) have focus, inside `list`.
    private func rowsHaveFocus(_ list: TaskListAppKitViewController) -> Bool {
        guard let responder = list.view.window?.firstResponder as? NSView else { return false }
        return responder is TaskListOutlineView && responder.isDescendant(of: list.view)
    }

    /// The text field being edited, if focus is in one.
    private func focusedField(in window: NSWindow) -> NSTextField? {
        guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else { return nil }
        return editor.delegate as? NSTextField
    }

    /// ⌘N and ⌘F travel the responder chain from the first responder; both
    /// must reach the list and focus a field on its page (on the next turn
    /// of the run loop, as the fields focus themselves).
    private func assertNewTaskAndFilterReachTheList(
        _ list: TaskListAppKitViewController,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws {
        let window = try XCTUnwrap(list.view.window, file: file, line: line)
        let start = try XCTUnwrap(window.firstResponder, file: file, line: line)
        XCTAssertTrue(start.tryToPerform(#selector(TaskListAppKitViewController.focusQuickAdd(_:)), with: nil), "⌘N", file: file, line: line)
        await wait("⌘N to focus quick add", file: file, line: line) { focusedField(in: window) != nil }
        let quickAdd = try XCTUnwrap(focusedField(in: window), file: file, line: line)
        XCTAssertTrue(quickAdd.isDescendant(of: list.view), file: file, line: line)

        let fromQuickAdd = try XCTUnwrap(window.firstResponder, file: file, line: line)
        XCTAssertTrue(fromQuickAdd.tryToPerform(#selector(TaskListAppKitViewController.focusFilterField(_:)), with: nil), "⌘F", file: file, line: line)
        await wait("⌘F to focus the filter", file: file, line: line) {
            focusedField(in: window).map { $0 !== quickAdd } ?? false
        }
        let filter = try XCTUnwrap(focusedField(in: window), file: file, line: line)
        XCTAssertTrue(filter.isDescendant(of: list.view), file: file, line: line)
    }

    /// A task opened from its row with nothing else focused: Back (Escape)
    /// hands focus back to the rows, so arrows and ⌘N/⌘F work at once.
    func testBackFromAnEditorFocusesTheRows() async throws {
        let state = await makeState(api: SlowEditsTasksAPI())
        let list = makeWindowedList(state, reduceMotion: true)
        let window = try XCTUnwrap(self.window)
        window.makeFirstResponder(nil)
        list.presentTaskDetail(for: try task(state, "today-review"))
        let editor = try XCTUnwrap(list.detailController)
        XCTAssertTrue(window.firstResponder === editor.view, "focus moves into the editor")

        editor.cancelOperation(nil)
        XCTAssertNil(list.detailController)
        XCTAssertTrue(rowsHaveFocus(list), "focus: \(String(describing: window.firstResponder))")
        try await assertNewTaskAndFilterReachTheList(list)
    }

    /// The rows have focus after a slide too, but only once it ends.
    func testDoneFocusesTheRowsWhenTheSlideEnds() async throws {
        let state = await makeState(api: SlowEditsTasksAPI())
        let list = makeWindowedList(state, reduceMotion: false)
        let slides = ManualSlides(on: list)
        let window = try XCTUnwrap(self.window)
        list.presentTaskDetail(for: try task(state, "today-review"))
        slides.finish()
        let editor = try XCTUnwrap(list.detailController)
        window.makeFirstResponder(editor.titleField)

        editor.saveTask()
        await wait("the save to start the pop") { slides.count == 1 }
        XCTAssertTrue(hasFocus(editor.titleField), "focus stays put during the slide")
        slides.finish()
        XCTAssertNil(list.detailController)
        XCTAssertTrue(rowsHaveFocus(list), "focus: \(String(describing: window.firstResponder))")
        try await assertNewTaskAndFilterReachTheList(list)
    }

    /// Delete and a move to another list close the editor the same way.
    func testDeleteAndMoveFocusTheRows() async throws {
        let state = await makeState(api: SlowEditsTasksAPI())
        let list = makeWindowedList(state, reduceMotion: true)
        let window = try XCTUnwrap(self.window)

        list.presentTaskDetail(for: try task(state, "today-review"))
        try XCTUnwrap(list.detailController).deleteTask()
        await wait("the delete to close the editor") { list.detailController == nil }
        XCTAssertTrue(rowsHaveFocus(list), "after Delete, focus: \(String(describing: window.firstResponder))")

        let remaining = try XCTUnwrap(state.rootTasks(in: state.primaryPane).first { !$0.isCompleted })
        list.presentTaskDetail(for: remaining)
        try XCTUnwrap(list.detailController).moveTask(toList: "demo-work")
        await wait("the move to close the editor") { list.detailController == nil }
        XCTAssertTrue(rowsHaveFocus(list), "after a move, focus: \(String(describing: window.firstResponder))")
    }

    /// Back from a subtask's editor and then its parent's ends on the rows.
    func testBackThroughASubtaskEditorFocusesTheRows() async throws {
        let state = await makeState(api: SlowEditsTasksAPI())
        let list = makeWindowedList(state, reduceMotion: true)
        let window = try XCTUnwrap(self.window)
        list.presentTaskDetail(for: try task(state, "today-review"))
        let parentEditor = try XCTUnwrap(list.detailController)
        parentEditor.openSubtask(try task(state, "today-review-api"))

        try pressEscape(in: window)
        XCTAssertNil(list.subtaskDetailController)
        try pressEscape(in: window)
        XCTAssertNil(list.detailController)
        XCTAssertTrue(rowsHaveFocus(list), "focus: \(String(describing: window.firstResponder))")
    }

    /// What had focus on the list page before the push gets it back.
    func testBackReturnsFocusToTheFieldThatHadIt() async throws {
        let state = await makeState(api: SlowEditsTasksAPI())
        let list = makeWindowedList(state, reduceMotion: true)
        let window = try XCTUnwrap(self.window)
        list.focusQuickAdd(nil)
        await wait("quick add to take focus") { focusedField(in: window) != nil }
        let quickAdd = try XCTUnwrap(focusedField(in: window))

        list.presentTaskDetail(for: try task(state, "today-review"))
        try XCTUnwrap(list.detailController).cancelOperation(nil)
        XCTAssertTrue(focusedField(in: window) === quickAdd)
    }

    /// Focus that left the editor before it closed is not taken back.
    func testClosingAnEditorWithoutFocusLeavesFocusAlone() async throws {
        let state = await makeState(api: SlowEditsTasksAPI())
        let list = makeWindowedList(state, reduceMotion: false)
        let slides = ManualSlides(on: list)
        let window = try XCTUnwrap(self.window)
        list.presentTaskDetail(for: try task(state, "today-review"))
        slides.finish()
        let editor = try XCTUnwrap(list.detailController)

        editor.cancelOperation(nil)
        window.makeFirstResponder(nil)
        slides.finish()
        XCTAssertNil(list.detailController)
        XCTAssertTrue(window.firstResponder === window, "focus: \(String(describing: window.firstResponder))")
    }

    // MARK: 6. A save that lands during a slide still closes the editor

    /// A fast save (demo mode, a cached response) landing while the editor
    /// is still sliding in closes it once the slide ends.
    func testASaveDuringTheEditorsSlideClosesItAfterTheSlide() async throws {
        let state = await makeState(api: SlowEditsTasksAPI())
        let list = makeWindowedList(state, reduceMotion: false)
        let slides = ManualSlides(on: list)
        let window = try XCTUnwrap(self.window)
        list.presentTaskDetail(for: try task(state, "today-review"))
        let editor = try XCTUnwrap(list.detailController)

        editor.saveTask()
        await wait("the save to ask to close the editor") { list.pendingDismissalCount == 1 }
        XCTAssertTrue(list.detailController === editor, "the editor waits for its slide")

        slides.finish()
        XCTAssertTrue(list.isTransitioningDetail, "the editor slides out after its slide in")
        XCTAssertEqual(list.pendingDismissalCount, 0)
        slides.finish()
        XCTAssertFalse(list.isTransitioningDetail)
        XCTAssertNil(list.detailController)
        XCTAssertTrue(rowsHaveFocus(list), "the list shows, focused: \(String(describing: window.firstResponder))")
    }

    /// The same for a subtask's editor: it returns to its parent, which
    /// is not left closing, so its subtask rows open again.
    func testASubtaskSaveDuringItsSlideReturnsToTheParent() async throws {
        let state = await makeState(api: SlowEditsTasksAPI())
        let list = makeWindowedList(state, reduceMotion: false)
        let slides = ManualSlides(on: list)
        list.presentTaskDetail(for: try task(state, "today-review"))
        slides.finish()
        let parentEditor = try XCTUnwrap(list.detailController)
        parentEditor.openSubtask(try task(state, "today-review-api"))
        let subtaskEditor = try XCTUnwrap(list.subtaskDetailController)

        subtaskEditor.saveTask()
        await wait("the save to ask to close the subtask editor") { list.pendingDismissalCount == 1 }
        XCTAssertTrue(list.subtaskDetailController === subtaskEditor)

        slides.finish()
        XCTAssertTrue(list.isTransitioningDetail, "the subtask editor slides out")
        slides.finish()
        XCTAssertNil(list.subtaskDetailController)
        XCTAssertTrue(list.detailController === parentEditor)
        XCTAssertFalse(parentEditor.view.isHidden)
        XCTAssertFalse(parentEditor.isClosing)

        parentEditor.openSubtask(try task(state, "today-review-tests"))
        XCTAssertEqual(list.subtaskDetailController?.taskID, "today-review-tests", "subtask rows open again")
    }

    /// Two closes of one subtask editor during its slide (a fast save and
    /// Escape): the first pops it, the second finds it gone and does
    /// nothing, rather than popping the parent too.
    func testAWaitingDismissalForAClosedEditorIsDropped() async throws {
        let state = await makeState(api: SlowEditsTasksAPI())
        let list = makeWindowedList(state, reduceMotion: false)
        let slides = ManualSlides(on: list)
        list.presentTaskDetail(for: try task(state, "today-review"))
        slides.finish()
        let parentEditor = try XCTUnwrap(list.detailController)
        parentEditor.openSubtask(try task(state, "today-review-api"))
        let subtaskEditor = try XCTUnwrap(list.subtaskDetailController)

        subtaskEditor.saveTask()
        subtaskEditor.cancelOperation(nil)
        await wait("both closes to wait for the slide") { list.pendingDismissalCount == 2 }

        slides.finish()
        XCTAssertEqual(slides.count, 1, "the first close pops the subtask editor")
        XCTAssertEqual(list.pendingDismissalCount, 1, "the second waits for that slide")
        slides.finish()
        XCTAssertEqual(slides.count, 0, "the second close starts nothing")
        XCTAssertEqual(list.pendingDismissalCount, 0)
        XCTAssertFalse(list.isTransitioningDetail)
        XCTAssertNil(list.subtaskDetailController)
        XCTAssertTrue(list.detailController === parentEditor, "the parent stays open")
        XCTAssertFalse(parentEditor.view.isHidden)
    }

    // MARK: 7. Return saves once

    /// Return in a title field as AppKit delivers it: the field editor
    /// runs `insertNewline:`, which reaches the editor's
    /// `control(_:textView:doCommandBy:)`. Nothing goes through the event
    /// queue. Returns false when no field is being edited.
    @discardableResult
    private func pressReturn(in window: NSWindow) -> Bool {
        guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else { return false }
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        return true
    }

    /// What is typed while the save runs is saved after it, never dropped.
    func testTypingDuringASlowSaveIsSavedToo() async throws {
        let api = SlowEditsTasksAPI()
        let state = await makeState(api: api)
        let list = makeWindowedList(state, reduceMotion: true)
        let window = try XCTUnwrap(self.window)
        list.presentTaskDetail(for: try task(state, "today-review"))
        let editor = try XCTUnwrap(list.detailController)
        window.makeFirstResponder(editor.titleField)
        await api.setEditDelay(.milliseconds(300))

        editor.titleField.stringValue = "First"
        XCTAssertTrue(pressReturn(in: window), "the title field is being edited")
        XCTAssertTrue(editor.isClosing)
        editor.titleField.stringValue = "Second"
        XCTAssertTrue(pressReturn(in: window), "focus stays in the title during the save")

        await wait("the save to close the editor") { list.detailController == nil }
        try? await Task.sleep(nanoseconds: 50_000_000)
        let saved = await api.updatedTasks
        XCTAssertEqual(saved.map(\.title), ["First", "Second"], "in the order they were typed")
        XCTAssertEqual(state.tasks.first { $0.id == "today-review" }?.title, "Second")
    }

    /// Return twice while a slow save is in flight (two presses, or a held
    /// key's repeat): one save.
    func testReturnTwiceDuringASlowSaveSavesOnce() async throws {
        let api = SlowEditsTasksAPI()
        let state = await makeState(api: api)
        let list = makeWindowedList(state, reduceMotion: true)
        let window = try XCTUnwrap(self.window)
        list.presentTaskDetail(for: try task(state, "today-review"))
        let editor = try XCTUnwrap(list.detailController)
        window.makeFirstResponder(editor.titleField)
        await api.setEditDelay(.milliseconds(300))

        editor.titleField.stringValue = "First"
        XCTAssertTrue(pressReturn(in: window), "the title field is being edited")
        XCTAssertTrue(pressReturn(in: window), "focus stays in the title during the save")
        await wait("the save to close the editor") { list.detailController == nil }
        try? await Task.sleep(nanoseconds: 50_000_000)
        let saved = await api.updatedTasks
        XCTAssertEqual(saved.map(\.title), ["First"])
    }

    func testEscapeDuringASlowSaveAsksAboutWhatWasTypedSince() async throws {
        let api = SlowEditsTasksAPI()
        let state = await makeState(api: api)
        let list = makeList(state)
        list.presentTaskDetail(for: try task(state, "today-review"))
        let editor = try XCTUnwrap(list.detailController)
        await api.setEditDelay(.milliseconds(200))
        editor.titleField.stringValue = "First"
        editor.saveTask()
        editor.titleField.stringValue = "Second"

        editor.cancelOperation(nil)
        XCTAssertEqual(state.alerts.current, TaskDetailEditing.discardAlert())
        await wait("the save to land") { state.tasks.contains { $0.title == "First" } }
        await wait("the editor to wait for the answer") { !editor.isClosing }
        XCTAssertTrue(list.detailController === editor)

        state.alerts.answer(try XCTUnwrap(state.alerts.current?.buttons.last))
        XCTAssertNil(list.detailController)
        XCTAssertEqual(state.tasks.first { $0.id == "today-review" }?.title, "First")
    }

    /// Return, then × before the save lands: it closes at once, and what was
    /// typed in between is saved after it.
    func testReturnThenCloseDuringASlowSaveSavesBoth() async throws {
        let api = SlowEditsTasksAPI()
        let state = await makeState(api: api)
        let list = makeWindowedList(state, reduceMotion: true)
        let window = try XCTUnwrap(self.window)
        list.presentTaskDetail(for: try task(state, "today-review"))
        let editor = try XCTUnwrap(list.detailController)
        window.makeFirstResponder(editor.titleField)
        await api.setEditDelay(.milliseconds(300))

        editor.titleField.stringValue = "First"
        XCTAssertTrue(pressReturn(in: window))
        editor.titleField.stringValue = "Second"
        try XCTUnwrap(editor.backButton).performClick(nil)
        XCTAssertNil(list.detailController, "× does not wait for the save")

        await wait("both saves") { state.tasks.first { $0.id == "today-review" }?.title == "Second" }
        // Long enough for another save to start.
        try? await Task.sleep(nanoseconds: 400_000_000)
        let saved = await api.updatedTasks
        XCTAssertEqual(saved.map(\.title), ["First", "Second"])
    }

    /// × while the task is being deleted sends nothing more for it.
    func testCloseDuringADeleteSavesNothing() async throws {
        let api = SlowEditsTasksAPI()
        let state = await makeState(api: api)
        let list = makeList(state)
        list.presentTaskDetail(for: try task(state, "today-review"))
        let editor = try XCTUnwrap(list.detailController)
        await api.setEditDelay(.milliseconds(200))
        editor.titleField.stringValue = "Changed"
        editor.openAddSubtaskField()
        editor.addSubtaskField?.stringValue = "Half typed"

        editor.deleteTask()
        editor.saveAndClose()
        XCTAssertNil(list.detailController)
        await wait("the delete") { !state.tasks.contains { $0.id == "today-review" } }
        try? await Task.sleep(nanoseconds: 300_000_000)
        let saved = await api.updatedTasks
        XCTAssertEqual(saved.map(\.title), [])
        XCTAssertFalse(state.tasks.contains { $0.title == "Half typed" })
    }

    /// Return in a subtask's editor saves it and goes back to the parent.
    /// A second Return, during that save or once the parent shows (a held
    /// key), must not save or close the parent.
    func testReturnInASubtaskEditorLeavesTheParentOpen() async throws {
        let api = SlowEditsTasksAPI()
        let state = await makeState(api: api)
        let list = makeWindowedList(state, reduceMotion: true)
        let window = try XCTUnwrap(self.window)
        list.presentTaskDetail(for: try task(state, "today-review"))
        let parentEditor = try XCTUnwrap(list.detailController)
        window.makeFirstResponder(parentEditor.titleField)
        parentEditor.openSubtask(try task(state, "today-review-api"))
        let subtaskEditor = try XCTUnwrap(list.subtaskDetailController)
        XCTAssertTrue(hasFocus(subtaskEditor.titleField))
        await api.setEditDelay(.milliseconds(300))

        subtaskEditor.titleField.stringValue = "Renamed subtask"
        XCTAssertTrue(pressReturn(in: window))
        pressReturn(in: window)
        await wait("the subtask's save to go back to the parent") { list.subtaskDetailController == nil }
        pressReturn(in: window)
        try? await Task.sleep(nanoseconds: 400_000_000)

        let saved = await api.updatedTasks
        XCTAssertEqual(saved.map(\.id), ["today-review-api"], "only the subtask is saved")
        XCTAssertTrue(list.detailController === parentEditor, "the parent stays open")
        XCTAssertFalse(parentEditor.isClosing)
        XCTAssertFalse(parentEditor.view.isHidden)

        // Focus is in the parent's editor, so Escape still goes back.
        let responder = try XCTUnwrap(window.firstResponder as? NSView)
        XCTAssertTrue(responder.isDescendant(of: parentEditor.view), "focus: \(responder)")
        try pressEscape(in: window)
        await wait("Escape to go back to the list") { list.detailController == nil }
        XCTAssertTrue(rowsHaveFocus(list), "focus: \(String(describing: window.firstResponder))")
    }

    /// The same with the slides running: the second Return lands while the
    /// subtask editor slides out.
    func testReturnDuringTheSubtaskEditorsSlideOutLeavesTheParentOpen() async throws {
        let api = SlowEditsTasksAPI()
        let state = await makeState(api: api)
        let list = makeWindowedList(state, reduceMotion: false)
        let slides = ManualSlides(on: list)
        let window = try XCTUnwrap(self.window)
        list.presentTaskDetail(for: try task(state, "today-review"))
        slides.finish()
        let parentEditor = try XCTUnwrap(list.detailController)
        window.makeFirstResponder(parentEditor.titleField)
        parentEditor.openSubtask(try task(state, "today-review-api"))
        slides.finish()
        let subtaskEditor = try XCTUnwrap(list.subtaskDetailController)

        XCTAssertTrue(pressReturn(in: window))
        await wait("the subtask's save to start the pop") { slides.count == 1 }
        pressReturn(in: window)
        slides.finish()
        pressReturn(in: window)
        try? await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertNil(list.subtaskDetailController)
        XCTAssertTrue(subtaskEditor.isClosing)
        let saved = await api.updatedTasks
        XCTAssertEqual(saved.map(\.id), ["today-review-api"])
        XCTAssertTrue(list.detailController === parentEditor)
        XCTAssertFalse(parentEditor.isClosing)
        XCTAssertEqual(slides.count, 0, "nothing else slides")
    }

    /// Done in a subtask's editor still hands its focused title back to the
    /// parent's title: only a Return-triggered close does not.
    func testDoneInASubtaskEditorStillFocusesTheParentsTitle() async throws {
        let state = await makeState(api: SlowEditsTasksAPI())
        let list = makeWindowedList(state, reduceMotion: true)
        let window = try XCTUnwrap(self.window)
        list.presentTaskDetail(for: try task(state, "today-review"))
        let parentEditor = try XCTUnwrap(list.detailController)
        window.makeFirstResponder(parentEditor.titleField)
        parentEditor.openSubtask(try task(state, "today-review-api"))
        let subtaskEditor = try XCTUnwrap(list.subtaskDetailController)
        XCTAssertTrue(hasFocus(subtaskEditor.titleField))

        subtaskEditor.saveTask()
        await wait("Done to go back to the parent") { list.subtaskDetailController == nil }
        XCTAssertTrue(hasFocus(parentEditor.titleField))
    }
}

/// Stands in for the navigation slide's animation: each slide jumps to its
/// end state at once but holds its completion until `finish()`, so a test
/// can act mid-slide and end the slide exactly when it chooses.
@MainActor
private final class ManualSlides {
    private var pending: [@MainActor () -> Void] = []

    init(on list: TaskListAppKitViewController) {
        list.runDetailSlide = { [unowned self] _, changes, completion in
            changes(false)
            pending.append(completion)
        }
    }

    /// Slides started and not yet finished.
    var count: Int { pending.count }

    /// Ends the oldest running slide.
    func finish(file: StaticString = #filePath, line: UInt = #line) {
        guard !pending.isEmpty else {
            XCTFail("no slide is running", file: file, line: line)
            return
        }
        pending.removeFirst()()
    }
}

/// The demo data, with saves and deletes that can be made slow.
private actor SlowEditsTasksAPI: TasksAPIProtocol {
    private let demo = DemoTasksAPI()
    private var editDelay: Duration?
    /// The tasks each `updateTask` call saved, in call order.
    private(set) var updatedTasks: [TaskItem] = []

    func setEditDelay(_ delay: Duration) { editDelay = delay }

    private func pause() async {
        if let editDelay { try? await Task.sleep(for: editDelay) }
    }

    func listTaskLists() async throws -> [TaskList] { try await demo.listTaskLists() }
    func createTaskList(title: String) async throws -> TaskList { try await demo.createTaskList(title: title) }
    func renameTaskList(listId: String, title: String) async throws -> TaskList {
        try await demo.renameTaskList(listId: listId, title: title)
    }
    func deleteTaskList(listId: String) async throws { try await demo.deleteTaskList(listId: listId) }
    func listTasks(listId: String, showCompleted: Bool, showHidden: Bool) async throws -> [TaskItem] {
        try await demo.listTasks(listId: listId, showCompleted: showCompleted, showHidden: showHidden)
    }
    func createTask(listId: String, title: String, notes: String?, due: String?, parentId: String?) async throws -> TaskItem {
        try await demo.createTask(listId: listId, title: title, notes: notes, due: due, parentId: parentId)
    }
    func updateTask(listId: String, taskId: String, task: TaskItem) async throws -> TaskItem {
        updatedTasks.append(task)
        await pause()
        return try await demo.updateTask(listId: listId, taskId: taskId, task: task)
    }
    func deleteTask(listId: String, taskId: String) async throws {
        await pause()
        try await demo.deleteTask(listId: listId, taskId: taskId)
    }
    func moveTask(listId: String, taskId: String, parentId: String?, previousTaskId: String?, destinationListId: String?) async throws -> TaskItem {
        try await demo.moveTask(listId: listId, taskId: taskId, parentId: parentId, previousTaskId: previousTaskId, destinationListId: destinationListId)
    }
}
