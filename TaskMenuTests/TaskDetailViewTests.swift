import AppKit
import XCTest
@testable import TaskMenu

final class TaskDetailViewTests: XCTestCase {
    private func makeTask(
        id: String,
        title: String = "Task",
        parent: String? = nil,
        status: TaskItem.TaskStatus = .needsAction
    ) -> TaskItem {
        TaskItem(
            id: id,
            title: title,
            notes: nil,
            status: status,
            due: nil,
            selfLink: nil,
            parent: parent,
            position: nil,
            updated: nil
        )
    }

    @MainActor
    private func makeDetailController(
        task: TaskItem,
        tasks: [TaskItem]
    ) -> (state: AppState, controller: TaskDetailAppKitViewController) {
        let state = AppState()
        state.tasks = tasks
        let controller = TaskDetailAppKitViewController(appState: state, task: task, onDismiss: {})
        _ = controller.view
        return (state, controller)
    }

    /// `AppState` on demo data and an isolated defaults suite, so the editor
    /// can be exercised end to end without touching the host's preferences.
    @MainActor
    private func makeDemoAppState() async -> AppState {
        let suiteName = "dev.crazytan.TaskMenu.tests.taskdetailview.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName) ?? .standard
        userDefaults.removePersistentDomain(forName: suiteName)
        let state = AppState(api: DemoTasksAPI(), userDefaults: userDefaults)
        state.isSignedIn = true
        state.taskLists = (try? await DemoTasksAPI().listTaskLists()) ?? []
        state.selectedListId = "demo-today"
        await state.refreshTasks()
        return state
    }

    @MainActor
    private func waitUntil(_ condition: @MainActor @escaping () -> Bool) async {
        for _ in 0..<50 {
            if condition() { return }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    // MARK: - Subtask editing (#15)

    /// Hosts the list page the way the popover does, without a window, so the
    /// detail push and the subtask push happen instantly with no animation.
    @MainActor
    private func makeListController(state: AppState) -> TaskListAppKitViewController {
        let controller = TaskListAppKitViewController(
            appState: state,
            pane: state.primaryPane,
            onOpenSettings: {},
            onRequestClose: {}
        )
        _ = controller.view
        return controller
    }

    @MainActor
    func testClickingSubtaskRowInTaskEditorOpensThatSubtask() {
        let parent = makeTask(id: "p1", title: "Parent")
        let child = makeTask(id: "c1", title: "Child", parent: "p1")
        let (_, controller) = makeDetailController(task: parent, tasks: [parent, child])
        var opened: [String] = []
        controller.onOpenSubtask = { opened.append($0.id) }

        let rows = controller.subtaskListStack.arrangedSubviews.compactMap { $0 as? TaskDetailSubtaskRow }
        XCTAssertEqual(rows.map(\.taskID), ["c1"])
        rows.first?.performOpen()

        XCTAssertEqual(opened, ["c1"])
    }

    @MainActor
    func testSubtaskEditorBackButtonNamesTheParentTask() {
        let parent = makeTask(id: "p1", title: "Parent")
        let child = makeTask(id: "c1", title: "Child", parent: "p1")
        let state = AppState()
        state.tasks = [parent, child]
        let controller = TaskDetailAppKitViewController(
            appState: state,
            task: child,
            backTitle: "Parent",
            onDismiss: {}
        )
        _ = controller.view

        // With Markdown on, Back is its arrow alone in both modes and names
        // the parent in its tooltip, so the View / Edit switch never moves.
        for mode in [TaskDetailNotesMode.edit, .view] {
            controller.setNotesMode(mode, focus: false)
            XCTAssertEqual(controller.backButton?.toolTip, "Parent")
            XCTAssertEqual(controller.backButton?.title, "")
        }
    }

    @MainActor
    func testOpeningSubtaskFromTaskEditorShowsSubtaskEditorAndBackKeepsParentEdits() async throws {
        let state = await makeDemoAppState()
        let parent = try XCTUnwrap(state.tasks.first { $0.id == "today-review" })
        let child = try XCTUnwrap(state.tasks.first { $0.id == "today-review-api" })
        let list = makeListController(state: state)

        list.presentTaskDetail(for: parent)
        let parentEditor = try XCTUnwrap(list.detailController)
        parentEditor.titleField.stringValue = "Unsaved parent title"

        parentEditor.openSubtask(child)
        let subtaskEditor = try XCTUnwrap(list.subtaskDetailController)
        XCTAssertEqual(subtaskEditor.taskID, "today-review-api")
        XCTAssertEqual(subtaskEditor.titleField.stringValue, child.title)
        XCTAssertTrue(parentEditor.view.isHidden, "the subtask editor replaces the task editor on screen")

        subtaskEditor.cancelOperation(nil)

        XCTAssertNil(list.subtaskDetailController)
        XCTAssertTrue(list.detailController === parentEditor, "Back returns to the same task editor")
        XCTAssertFalse(parentEditor.view.isHidden)
        XCTAssertEqual(parentEditor.titleField.stringValue, "Unsaved parent title")
    }

    @MainActor
    func testSavingSubtaskEditorUpdatesSubtaskAndReturnsToTaskEditor() async throws {
        let state = await makeDemoAppState()
        let parent = try XCTUnwrap(state.tasks.first { $0.id == "today-review" })
        let child = try XCTUnwrap(state.tasks.first { $0.id == "today-review-api" })
        let list = makeListController(state: state)

        list.presentTaskDetail(for: parent)
        let parentEditor = try XCTUnwrap(list.detailController)
        parentEditor.openSubtask(child)
        let subtaskEditor = try XCTUnwrap(list.subtaskDetailController)
        subtaskEditor.titleField.stringValue = "Sync the API client"

        subtaskEditor.saveTask()

        await waitUntil { list.subtaskDetailController == nil }
        XCTAssertNil(list.subtaskDetailController)
        XCTAssertTrue(list.detailController === parentEditor)
        XCTAssertEqual(state.tasks.first { $0.id == "today-review-api" }?.title, "Sync the API client")
        XCTAssertNil(state.errorMessage)

        let rowTitles = parentEditor.subtaskListStack.arrangedSubviews
            .compactMap { $0 as? TaskDetailSubtaskRow }
            .map(\.title)
        XCTAssertTrue(rowTitles.contains("Sync the API client"), "the task editor shows the edited subtask")
    }

    // MARK: - List picker

    @MainActor
    func testListPickerIsEnabledForTopLevelTaskAndSelectsCurrentListByID() {
        let state = AppState()
        state.taskLists = [
            TaskList(id: "A", title: "Inbox", selfLink: nil, updated: nil),
            TaskList(id: "B", title: "Inbox", selfLink: nil, updated: nil)
        ]
        state.selectedListId = "B"
        let task = makeTask(id: "t1")
        state.tasks = [task]
        let controller = TaskDetailAppKitViewController(appState: state, task: task, onDismiss: {})
        _ = controller.view

        XCTAssertTrue(controller.listPopup.isEnabled)
        XCTAssertEqual(controller.listPopup.itemTitles, ["Inbox", "Inbox"])
        XCTAssertEqual(controller.listPopup.indexOfSelectedItem, 1)
        XCTAssertEqual(controller.listPopup.selectedItem?.representedObject as? String, "B")
    }

    @MainActor
    func testListPickerIsDisabledForSubtasksAndSingleList() {
        let twoLists = [
            TaskList(id: "A", title: "Inbox", selfLink: nil, updated: nil),
            TaskList(id: "B", title: "Later", selfLink: nil, updated: nil)
        ]
        let parent = makeTask(id: "p1")
        let child = makeTask(id: "c1", parent: "p1")

        let subtaskState = AppState()
        subtaskState.taskLists = twoLists
        subtaskState.selectedListId = "A"
        subtaskState.tasks = [parent, child]
        let subtaskController = TaskDetailAppKitViewController(appState: subtaskState, task: child, onDismiss: {})
        _ = subtaskController.view
        XCTAssertFalse(subtaskController.listPopup.isEnabled, "subtasks move with their parent")

        let singleListState = AppState()
        singleListState.taskLists = [twoLists[0]]
        singleListState.selectedListId = "A"
        singleListState.tasks = [parent]
        let singleListController = TaskDetailAppKitViewController(appState: singleListState, task: parent, onDismiss: {})
        _ = singleListController.view
        XCTAssertFalse(singleListController.listPopup.isEnabled, "nowhere else to go")
    }

    @MainActor
    func testChoosingAnotherListMovesTaskAndDismisses() async throws {
        let state = await makeDemoAppState()
        let walk = try XCTUnwrap(state.tasks.first { $0.id == "today-walk" })
        var dismissCount = 0
        let controller = TaskDetailAppKitViewController(appState: state, task: walk, onDismiss: { dismissCount += 1 })
        _ = controller.view
        XCTAssertTrue(controller.listPopup.isEnabled)

        controller.moveTask(toList: "demo-work")

        await waitUntil { dismissCount == 1 }
        XCTAssertEqual(dismissCount, 1)
        XCTAssertFalse(state.tasks.contains { $0.id == "today-walk" })
        XCTAssertNil(state.errorMessage)

        await state.selectList("demo-work")
        XCTAssertEqual(state.rootTasks.first?.id, "today-walk")
    }

    @MainActor
    func testChoosingAnotherListSavesUnsavedTitleFirst() async throws {
        let state = await makeDemoAppState()
        let walk = try XCTUnwrap(state.tasks.first { $0.id == "today-walk" })
        var dismissCount = 0
        let controller = TaskDetailAppKitViewController(appState: state, task: walk, onDismiss: { dismissCount += 1 })
        _ = controller.view
        controller.titleField.stringValue = "Evening walk"

        controller.moveTask(toList: "demo-work")

        await waitUntil { dismissCount == 1 }
        XCTAssertEqual(dismissCount, 1)
        await state.selectList("demo-work")
        XCTAssertEqual(state.rootTasks.first?.id, "today-walk")
        XCTAssertEqual(state.rootTasks.first?.title, "Evening walk")
    }

    func testDueDateStateStartsDisabledForTaskWithoutDueDate() {
        let task = TaskItem(
            id: "t1",
            title: "Test",
            notes: nil,
            status: .needsAction,
            due: nil,
            selfLink: nil,
            parent: nil,
            position: nil,
            updated: nil
        )
        let referenceDate = Date(timeIntervalSince1970: 1_800_000_000)

        let state = TaskDetailDueDateState(task: task, defaultDate: referenceDate)

        XCTAssertFalse(state.isEnabled)
        XCTAssertEqual(state.selection, referenceDate)
    }

    func testApplyingDisabledDueDateStateClearsDueDate() {
        var task = TaskItem(
            id: "t1",
            title: "Test",
            notes: nil,
            status: .needsAction,
            due: nil,
            selfLink: nil,
            parent: nil,
            position: nil,
            updated: nil
        )
        task.dueDate = Date(timeIntervalSince1970: 1_800_000_000)
        var state = TaskDetailDueDateState(task: task)

        state.clear()
        let updatedTask = state.applying(to: task)

        XCTAssertNil(updatedTask.due)
        XCTAssertNil(updatedTask.dueDate)
    }

    func testApplyingEnabledDueDateStateSetsDueDate() {
        let task = TaskItem(
            id: "t1",
            title: "Test",
            notes: nil,
            status: .needsAction,
            due: nil,
            selfLink: nil,
            parent: nil,
            position: nil,
            updated: nil
        )
        let dueDate = Date(timeIntervalSince1970: 1_800_000_000)
        var state = TaskDetailDueDateState(task: task, defaultDate: dueDate)

        state.enable(defaultDate: dueDate)
        let updatedTask = state.applying(to: task)

        XCTAssertEqual(updatedTask.due, DateFormatting.formatGoogleTaskDueDate(dueDate))
        XCTAssertEqual(updatedTask.dueDate, DateFormatting.parseGoogleTaskDueDate(DateFormatting.formatGoogleTaskDueDate(dueDate)))
    }

    func testEffectiveTitleUsesTrimmedFieldTextWhenNonEmpty() {
        XCTAssertEqual(
            TaskDetailEditing.effectiveTitle(fieldText: "  New title  ", existingTitle: "Old title"),
            "New title"
        )
    }

    func testEffectiveTitleKeepsExistingTitleWhenFieldIsEmpty() {
        XCTAssertEqual(
            TaskDetailEditing.effectiveTitle(fieldText: "   \n ", existingTitle: "Old title"),
            "Old title"
        )
    }

    func testClampedScrollOffsetKeepsOffsetWithinRange() {
        // documentHeight 12 rows * 32 = 384, visibleHeight 160 -> maxOffset 224
        XCTAssertEqual(
            TaskDetailEditing.clampedScrollOffset(100, documentHeight: 384, visibleHeight: 160),
            100
        )
    }

    func testClampedScrollOffsetClampsToMaxWhenDocumentShrinks() {
        // Offset 300 exceeds maxOffset (384 - 160 = 224).
        XCTAssertEqual(
            TaskDetailEditing.clampedScrollOffset(300, documentHeight: 384, visibleHeight: 160),
            224
        )
    }

    func testClampedScrollOffsetFloorsAtZeroWhenDocumentFits() {
        // documentHeight <= visibleHeight -> maxOffset floors at 0.
        XCTAssertEqual(
            TaskDetailEditing.clampedScrollOffset(50, documentHeight: 96, visibleHeight: 160),
            0
        )
        XCTAssertEqual(
            TaskDetailEditing.clampedScrollOffset(-10, documentHeight: 384, visibleHeight: 160),
            0
        )
    }

    @MainActor
    func testDatePickerInstanceAndUncommittedValueSurviveTasksRender() {
        var parent = makeTask(id: "p1")
        parent.dueDate = Date(timeIntervalSince1970: 1_800_000_000)
        let (state, controller) = makeDetailController(task: parent, tasks: [parent])

        guard let picker = controller.dueDatePicker else {
            return XCTFail("Expected a due-date picker for a task with a due date")
        }
        // Simulate an in-progress edit that the user has not committed yet.
        let uncommitted = Date(timeIntervalSince1970: 1_900_000_000)
        picker.dateValue = uncommitted

        // A background tasks mutation re-runs the subtask render path.
        state.tasks = [parent, makeTask(id: "s1", parent: "p1")]
        controller.renderSubtasks()

        XCTAssertTrue(controller.dueDatePicker === picker)
        XCTAssertNotNil(picker.superview)
        XCTAssertEqual(picker.dateValue, uncommitted)
    }

    @MainActor
    func testCalendarSelectionWritesIntoExistingPickerAndCloses() {
        var parent = makeTask(id: "p1")
        parent.dueDate = Date(timeIntervalSince1970: 1_800_000_000)
        let (_, controller) = makeDetailController(task: parent, tasks: [parent])

        guard let picker = controller.dueDatePicker else {
            return XCTFail("Expected a due-date picker for a task with a due date")
        }

        controller.openCalendar(for: controller.dueDateField)
        guard let calendar = controller.calendarPicker else {
            return XCTFail("Expected the calendar overlay to be open")
        }
        XCTAssertTrue(controller.isCalendarOpen)
        XCTAssertEqual(calendar.dateValue, picker.dateValue)

        let picked = Date(timeIntervalSince1970: 1_900_000_000)
        calendar.dateValue = picked
        calendar.sendAction(calendar.action, to: calendar.target)

        // The text picker is updated in place, not rebuilt.
        XCTAssertTrue(controller.dueDatePicker === picker)
        XCTAssertEqual(picker.dateValue, picked)
        XCTAssertFalse(controller.isCalendarOpen)
    }

    @MainActor
    func testEscapeClosesCalendarBeforeDismissingDetail() {
        var parent = makeTask(id: "p1")
        parent.dueDate = Date(timeIntervalSince1970: 1_800_000_000)
        let state = AppState()
        state.tasks = [parent]
        var dismissed = false
        let controller = TaskDetailAppKitViewController(
            appState: state,
            task: parent,
            onDismiss: { dismissed = true }
        )
        _ = controller.view

        controller.openCalendar(for: controller.dueDateField)
        XCTAssertTrue(controller.isCalendarOpen)

        controller.cancelOperation(nil)
        XCTAssertFalse(controller.isCalendarOpen)
        XCTAssertFalse(dismissed, "First Escape should only close the calendar")

        controller.cancelOperation(nil)
        XCTAssertTrue(dismissed)
    }

    @MainActor
    func testClearingDueDateClosesOpenCalendar() {
        var parent = makeTask(id: "p1")
        parent.dueDate = Date(timeIntervalSince1970: 1_800_000_000)
        let (_, controller) = makeDetailController(task: parent, tasks: [parent])

        controller.openCalendar(for: controller.dueDateField)
        XCTAssertTrue(controller.isCalendarOpen)

        guard let clearButton = controller.dueDateClearButton else {
            return XCTFail("Expected a Clear button while a due date is set")
        }
        clearButton.sendAction(clearButton.action, to: clearButton.target)

        XCTAssertFalse(controller.isCalendarOpen)
        XCTAssertNil(controller.dueDatePicker)
    }

    @MainActor
    func testCalendarDoesNotOpenWhenNoDueDateIsSet() {
        let parent = makeTask(id: "p1")
        let (_, controller) = makeDetailController(task: parent, tasks: [parent])

        controller.openCalendar(for: controller.dueDateField)

        XCTAssertFalse(controller.isCalendarOpen)
        XCTAssertNil(controller.calendarPicker)
    }

    @MainActor
    func testAddSubtaskFieldSurvivesTasksRenderWithoutRebuild() {
        let parent = makeTask(id: "p1")
        let (state, controller) = makeDetailController(task: parent, tasks: [parent])

        controller.openAddSubtaskField()
        guard let field = controller.addSubtaskField, let row = controller.addSubtaskRowView else {
            return XCTFail("Expected the add-subtask field to be open")
        }
        field.stringValue = "half-typed subtask"

        // A background tasks mutation re-runs the subtask render path.
        state.tasks = [parent, makeTask(id: "s1", parent: "p1")]
        controller.renderSubtasks()

        XCTAssertTrue(controller.addSubtaskField === field)
        XCTAssertTrue(controller.addSubtaskRowView === row)
        XCTAssertTrue(controller.subtaskListStack.arrangedSubviews.first === row)
        XCTAssertEqual(controller.subtaskListStack.arrangedSubviews.count, 2)
        XCTAssertEqual(field.stringValue, "half-typed subtask")
    }

    @MainActor
    func testEscapeClosesAddSubtaskFieldAndRestoresButtonRow() {
        let parent = makeTask(id: "p1")
        let (_, controller) = makeDetailController(task: parent, tasks: [parent])

        controller.openAddSubtaskField()
        guard let field = controller.addSubtaskField else {
            return XCTFail("Expected the add-subtask field to be open")
        }
        let openRow = controller.addSubtaskRowView

        field.onEscape?()

        XCTAssertNil(controller.addSubtaskField)
        XCTAssertNotNil(controller.addSubtaskRowView)
        XCTAssertFalse(controller.addSubtaskRowView === openRow)
        XCTAssertTrue(controller.subtaskListStack.arrangedSubviews.first === controller.addSubtaskRowView)
    }

    @MainActor
    func testDetailGroupBoxReappliesLayerColorsOnAppearanceChange() {
        let group = TaskDetailGroupBoxView()
        group.appearance = NSAppearance(named: .aqua)
        group.viewDidChangeEffectiveAppearance()
        let lightBackground = group.layer?.backgroundColor

        group.appearance = NSAppearance(named: .darkAqua)
        group.viewDidChangeEffectiveAppearance()

        var expectedBorder: CGColor?
        var expectedBackground: CGColor?
        group.effectiveAppearance.performAsCurrentDrawingAppearance {
            expectedBorder = NSColor.separatorColor.cgColor
            expectedBackground = NSColor.textBackgroundColor.withAlphaComponent(0.42).cgColor
        }
        XCTAssertEqual(group.layer?.borderColor, expectedBorder)
        XCTAssertEqual(group.layer?.backgroundColor, expectedBackground)
        XCTAssertNotEqual(group.layer?.backgroundColor, lightBackground)
    }

    // MARK: - A wrapped title in the popover (#33 follow-up)

    private static let threeLineTitle = String(
        repeating: "Call the insurance company about the windshield claim ",
        count: 6
    )

    /// A signed-in popover on a list whose first task has `subtaskCount`
    /// subtasks and a title long enough to wrap onto three lines, hosted in a
    /// window at the popover's size so the editor lays out as it does on screen.
    @MainActor
    private func makeHostedPopover(
        subtaskCount: Int = 7,
        title: String = threeLineTitle,
        errorMessage: String? = nil,
        sideBySide: Bool = false,
        listTitle: String = "One",
        markdown: Bool = true
    ) throws -> (window: NSWindow, popover: TaskPopoverViewController, panes: [TaskListAppKitViewController]) {
        let suiteName = "dev.crazytan.TaskMenu.tests.taskdetailfit.\(UUID().uuidString)"
        let userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { userDefaults.removePersistentDomain(forName: suiteName) }
        let state = AppState(
            authService: GoogleAuthService(keychain: InMemoryKeychainService()),
            api: DemoTasksAPI(),
            userDefaults: userDefaults
        )
        state.isSignedIn = true
        state.hasCompletedInitialTaskLoad = true
        state.taskLists = [
            TaskList(id: "one", title: listTitle, selfLink: nil, updated: nil),
            TaskList(id: "two", title: "Two", selfLink: nil, updated: nil)
        ]
        state.selectedListId = "one"
        let parent = makeTask(id: "p1", title: title)
        let children = (1...subtaskCount).map {
            makeTask(id: "c\($0)", title: "Subtask \($0)", parent: "p1")
        }
        state.tasks = [parent] + children
        state.errorMessage = errorMessage
        state.sideBySideListsEnabled = sideBySide
        state.markdownNotesEnabled = markdown

        let popover = TaskPopoverViewController(appState: state, onRequestClose: {})
        _ = popover.view
        let panes = popover.children.compactMap { $0 as? TaskListAppKitViewController }
        panes.forEach { $0.prefersReducedMotion = { true } }
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: popover.preferredContentSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = popover
        window.setContentSize(popover.preferredContentSize)
        window.layoutIfNeeded()
        addTeardownBlock { @MainActor in window.close() }
        return (window, popover, panes)
    }

    @MainActor
    private func findButton(titled title: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == title { return button }
        for subview in view.subviews {
            if let found = findButton(titled: title, in: subview) { return found }
        }
        return nil
    }

    /// The editor's title field at its height for `text`, measured on a
    /// field set up like the editor's.
    @MainActor
    private func titleHeight(_ text: String, width: CGFloat) -> CGFloat {
        let field = TaskTitleField()
        field.font = .systemFont(ofSize: 13, weight: .medium)
        field.bezelStyle = .roundedBezel
        field.stringValue = text
        field.frame = NSRect(x: 0, y: 0, width: width, height: 22)
        return field.intrinsicContentSize.height
    }

    /// The header's controls keep their size and order without touching, and
    /// the editor ends inside the window with all three title lines showing.
    @MainActor
    private func assertEditorFits(
        _ editor: TaskDetailAppKitViewController,
        in window: NSWindow,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        window.layoutIfNeeded()
        try assertHeaderFits(editor, in: window, file: file, line: line)
        let contentBounds = try XCTUnwrap(window.contentView?.bounds, file: file, line: line)
        let editorFrame = editor.view.convert(editor.view.bounds, to: nil)
        XCTAssertTrue(
            contentBounds.insetBy(dx: -0.5, dy: -0.5).contains(editorFrame),
            "the editor at \(editorFrame) is clipped by the window \(contentBounds)", file: file, line: line
        )
        if let subtaskScroll = editor.subtaskListStack.enclosingScrollView {
            let subtaskFrame = subtaskScroll.convert(subtaskScroll.bounds, to: nil)
            XCTAssertGreaterThanOrEqual(subtaskFrame.minY, editorFrame.minY, "the subtasks end inside the editor", file: file, line: line)
        }
        let title = editor.titleField
        let oneLine = titleHeight("Walk", width: title.frame.width)
        let threeLines = titleHeight(Self.threeLineTitle, width: title.frame.width)
        XCTAssertGreaterThan(threeLines, oneLine + 20, "the reference title wraps onto three lines", file: file, line: line)
        XCTAssertEqual(title.frame.height, threeLines, accuracy: 0.5, "the title shows three lines", file: file, line: line)
    }

    /// Back, the View / Edit switch (when there is one), the trash button and
    /// Done, left to right, inside the editor and never overlapping.
    @MainActor
    private func assertHeaderFits(
        _ editor: TaskDetailAppKitViewController,
        in window: NSWindow,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        window.layoutIfNeeded()
        let back = try XCTUnwrap(editor.backButton, file: file, line: line)
        let delete = try XCTUnwrap(editor.deleteButton, file: file, line: line)
        let done = try XCTUnwrap(editor.doneButton, file: file, line: line)
        let middle: NSView = try XCTUnwrap(
            editor.notesModeControl ?? findLabel("Edit Task", in: editor.view), file: file, line: line
        )
        let formats = [editor.formatButtons].compactMap { $0 }.filter { !$0.isHidden }
        let frames = ([back, middle] + formats + [delete, done]).map { $0.convert($0.bounds, to: editor.view) }
        for (left, right) in zip(frames, frames.dropFirst()) {
            XCTAssertLessThanOrEqual(left.maxX, right.minX, "header controls overlap: \(frames)", file: file, line: line)
        }
        XCTAssertGreaterThanOrEqual(frames[0].minX, 0, file: file, line: line)
        XCTAssertLessThanOrEqual(frames[frames.count - 1].maxX, editor.view.bounds.maxX, file: file, line: line)
        XCTAssertEqual(frames[frames.count - 2].midY, frames[frames.count - 1].midY, accuracy: 1.5, "the trash lines up with Done", file: file, line: line)
        XCTAssertGreaterThanOrEqual(done.frame.width, done.intrinsicContentSize.width - 0.5, "Done is squashed", file: file, line: line)
        XCTAssertEqual(delete.frame.width, 24, accuracy: 0.5, "the trash is squashed", file: file, line: line)
        if let formatButtons = editor.formatButtons {
            // Bare icons are only about 10 pt tall: too small to click.
            for button in [back] + formatButtons.arrangedSubviews where !button.isHiddenOrHasHiddenAncestor {
                XCTAssertGreaterThanOrEqual(button.frame.height, 22, "small click area", file: file, line: line)
            }
            XCTAssertGreaterThanOrEqual(back.frame.width, 16, "small click area", file: file, line: line)
        }
    }

    @MainActor
    private func findLabel(_ text: String, in view: NSView) -> NSTextField? {
        if let label = view as? NSTextField, label.stringValue == text { return label }
        for subview in view.subviews {
            if let found = findLabel(text, in: subview) { return found }
        }
        return nil
    }

    @MainActor
    func testAThreeLineTitleFitsInThePopover() throws {
        for errorMessage in [nil, "Couldn't reach Google."] {
            let (window, _, panes) = try makeHostedPopover(errorMessage: errorMessage)
            let pane = try XCTUnwrap(panes.first)
            pane.presentTaskDetail(for: makeTask(id: "p1", title: Self.threeLineTitle))
            let editor = try XCTUnwrap(pane.detailController)
            try assertEditorFits(editor, in: window)
            // The subtasks give up the height, but still show two rows and scroll.
            let subtaskScroll = try XCTUnwrap(editor.subtaskListStack.enclosingScrollView)
            XCTAssertGreaterThanOrEqual(subtaskScroll.frame.height, 64 - 0.5, "error strip: \(errorMessage ?? "none")")
        }
    }

    /// The editor alone at each pane height the popover gives it: the full
    /// 480, less the demo banner or the error strip, and less both.
    @MainActor
    func testAThreeLineTitleFitsEveryPaneHeight() throws {
        let strips = TaskMenuMetrics.demoBannerHeight + TaskMenuMetrics.errorStripHeight
        for height in [TaskMenuMetrics.signedInPopoverHeight,
                       TaskMenuMetrics.signedInPopoverHeight - TaskMenuMetrics.errorStripHeight,
                       TaskMenuMetrics.signedInPopoverHeight - strips] {
            let parent = makeTask(id: "p1", title: Self.threeLineTitle)
            let children = (1...7).map { makeTask(id: "c\($0)", title: "Subtask \($0)", parent: "p1") }
            let (_, editor) = makeDetailController(task: parent, tasks: [parent] + children)
            let size = NSSize(width: TaskMenuMetrics.popoverWidth, height: height)
            // Held at the pane's size by required constraints, as the
            // popover's pane row is.
            let host = NSViewController()
            host.view = NSView(frame: NSRect(origin: .zero, size: size))
            host.view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                host.view.widthAnchor.constraint(equalToConstant: size.width),
                host.view.heightAnchor.constraint(equalToConstant: size.height)
            ])
            host.addChild(editor)
            host.view.addSubview(editor.view)
            TaskMenuAppKit.pin(editor.view, to: host.view)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = host
            window.setContentSize(size)
            defer { window.close() }
            try assertEditorFits(editor, in: window)
            XCTAssertEqual(window.contentView?.bounds.height ?? 0, height, accuracy: 0.5, "the editor kept the pane's height")
            let subtaskScroll = try XCTUnwrap(editor.subtaskListStack.enclosingScrollView)
            XCTAssertGreaterThanOrEqual(subtaskScroll.frame.height, 2 * 32 - 0.5, "pane height \(height)")
        }
    }

    @MainActor
    func testAShortTitleKeepsSixSubtaskRowsInThePopover() throws {
        let (window, _, panes) = try makeHostedPopover(title: "Walk")
        let pane = try XCTUnwrap(panes.first)
        pane.presentTaskDetail(for: makeTask(id: "p1", title: "Walk"))
        let editor = try XCTUnwrap(pane.detailController)
        window.layoutIfNeeded()
        let subtaskScroll = try XCTUnwrap(editor.subtaskListStack.enclosingScrollView)
        XCTAssertEqual(subtaskScroll.frame.height, 6 * 32, accuracy: 0.5)
        try assertHeaderFits(editor, in: window)
    }

    @MainActor
    func testAThreeLineTitleFitsInBothSideBySidePanes() throws {
        let (window, _, panes) = try makeHostedPopover(errorMessage: "Couldn't reach Google.", sideBySide: true)
        XCTAssertEqual(panes.count, 2)
        for pane in panes {
            pane.presentTaskDetail(for: makeTask(id: "p1", title: Self.threeLineTitle))
            try assertEditorFits(try XCTUnwrap(pane.detailController), in: window)
        }
    }

    @MainActor
    func testAThreeLineSubtaskTitleFitsInThePopover() throws {
        let (window, _, panes) = try makeHostedPopover(errorMessage: "Couldn't reach Google.")
        let pane = try XCTUnwrap(panes.first)
        pane.presentTaskDetail(for: makeTask(id: "p1", title: Self.threeLineTitle))
        let parentEditor = try XCTUnwrap(pane.detailController)
        parentEditor.openSubtask(makeTask(id: "c1", title: Self.threeLineTitle, parent: "p1"))
        try assertEditorFits(try XCTUnwrap(pane.subtaskDetailController), in: window)
    }

    // MARK: - Delete in the header

    /// A long list name, with and without the View / Edit switch, in one and
    /// two panes, for a task and for a subtask named after a long parent.
    @MainActor
    func testTheHeaderFitsTheTrashButtonWithLongNames() throws {
        let longName = "Errands and appointments for the whole family"
        for markdown in [true, false] {
            for sideBySide in [true, false] {
                let (window, _, panes) = try makeHostedPopover(
                    title: longName, sideBySide: sideBySide, listTitle: longName, markdown: markdown
                )
                for pane in panes {
                    pane.presentTaskDetail(for: makeTask(id: "p1", title: longName))
                    let editor = try XCTUnwrap(pane.detailController)
                    XCTAssertEqual(editor.notesModeControl != nil, markdown)
                    for mode in [TaskDetailNotesMode.view, .edit] {
                        editor.setNotesMode(mode, focus: false)
                        try assertHeaderFits(editor, in: window)
                    }
                    editor.openSubtask(makeTask(id: "c1", title: "Subtask 1", parent: "p1"))
                    try assertHeaderFits(try XCTUnwrap(pane.subtaskDetailController), in: window)
                }
            }
        }
    }

    @MainActor
    func testTheTrashButtonIsNamedForTooltipAndVoiceOver() throws {
        let task = makeTask(id: "t1")
        let (_, controller) = makeDetailController(task: task, tasks: [task])
        let delete = try XCTUnwrap(controller.deleteButton)
        XCTAssertEqual(delete.toolTip, "Delete Task")
        XCTAssertEqual(delete.accessibilityLabel(), "Delete Task")
        XCTAssertNil(findButton(titled: "Delete Task", in: controller.view), "the bottom row is gone")
    }

    @MainActor
    func testTheTrashButtonAsksAndCancelKeepsTheTaskAndTheEdits() async throws {
        let state = await makeDemoAppState()
        let review = try XCTUnwrap(state.tasks.first { $0.id == "today-review" })
        var dismissCount = 0
        let controller = TaskDetailAppKitViewController(appState: state, task: review, onDismiss: { dismissCount += 1 })
        _ = controller.view
        controller.titleField.stringValue = "Unsaved title"

        controller.deleteButton?.performClick(nil)
        let question = try XCTUnwrap(state.alerts.current)
        XCTAssertEqual(question, TaskDetailEditing.deleteAlert(
            title: "Unsaved title", subtaskCount: state.subtasks(of: "today-review").count
        ))
        XCTAssertFalse(controller.isClosing, "nothing is deleted before the answer")

        state.alerts.cancel()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNil(state.alerts.current)
        XCTAssertTrue(state.tasks.contains { $0.id == "today-review" })
        XCTAssertEqual(dismissCount, 0)
        XCTAssertFalse(controller.isClosing)
        XCTAssertEqual(controller.titleField.stringValue, "Unsaved title")
    }

    @MainActor
    func testDeleteOnTheCardDeletesTheTaskAndClosesTheEditor() async throws {
        let state = await makeDemoAppState()
        let walk = try XCTUnwrap(state.tasks.first { $0.id == "today-walk" })
        var dismissCount = 0
        let controller = TaskDetailAppKitViewController(appState: state, task: walk, onDismiss: { dismissCount += 1 })
        _ = controller.view

        controller.deleteButton?.performClick(nil)
        let question = try XCTUnwrap(state.alerts.current)
        state.alerts.answer(try XCTUnwrap(question.buttons.first { $0.role == .destructive }))

        await waitUntil { dismissCount == 1 }
        XCTAssertEqual(dismissCount, 1)
        XCTAssertFalse(state.tasks.contains { $0.id == "today-walk" })
        XCTAssertNil(state.errorMessage)
    }

    /// Done is saving: the trash beside it does nothing.
    @MainActor
    func testTheTrashButtonDoesNothingOnceTheEditorIsClosing() async throws {
        let state = await makeDemoAppState()
        let walk = try XCTUnwrap(state.tasks.first { $0.id == "today-walk" })
        let controller = TaskDetailAppKitViewController(appState: state, task: walk, onDismiss: {})
        _ = controller.view
        controller.saveTask()
        controller.deleteButton?.performClick(nil)
        XCTAssertNil(state.alerts.current)
    }

    @MainActor
    func testDeleteDoesNothingWhenThePaneLeftTheListMeanwhile() async throws {
        let state = await makeDemoAppState()
        let walk = try XCTUnwrap(state.tasks.first { $0.id == "today-walk" })
        let controller = TaskDetailAppKitViewController(appState: state, task: walk, onDismiss: {})
        _ = controller.view
        controller.deleteButton?.performClick(nil)
        let question = try XCTUnwrap(state.alerts.current)
        state.selectedListId = "demo-work"
        state.alerts.answer(try XCTUnwrap(question.buttons.first { $0.role == .destructive }))
        XCTAssertFalse(controller.isClosing)
    }

    func testTheDeleteQuestionCountsSubtasks() {
        let none = TaskDetailEditing.deleteAlert(title: "Milk", subtaskCount: 0)
        XCTAssertEqual(none.title, "Delete “Milk”?")
        XCTAssertEqual(none.message, "This can't be undone.")
        XCTAssertEqual(none.buttons.map(\.role), [.cancel, .destructive])
        XCTAssertEqual(
            TaskDetailEditing.deleteAlert(title: "Milk", subtaskCount: 1).message,
            "Its subtask will be deleted too. This can't be undone."
        )
        XCTAssertEqual(
            TaskDetailEditing.deleteAlert(title: "Milk", subtaskCount: 3).message,
            "Its 3 subtasks will be deleted too. This can't be undone."
        )
        XCTAssertEqual(TaskDetailEditing.deleteAlert(title: "", subtaskCount: 0).title, "Delete this task?")
    }

    // MARK: - Slides stay inside their pane

    /// The editor slides in from one pane width to the right and the list
    /// slides aside to the left, so with two lists shown either pane's slide
    /// reaches over its neighbour. Opening and closing a task and one of its
    /// subtasks must never change a pixel of the other pane.
    @MainActor
    func testSlidesInOnePaneNeverDrawOverTheOtherPane() throws {
        for slidingIndex in 0...1 {
            let (window, _, panes) = try makeHostedPopover(sideBySide: true)
            XCTAssertEqual(panes.count, 2)
            let sliding = panes[slidingIndex]
            let neighbour = panes[1 - slidingIndex]
            let paneName = slidingIndex == 0 ? "left" : "right"
            window.makeFirstResponder(nil)
            let untouched = try settledPixels(of: neighbour.view, in: window)

            var step = ""
            var checkedSlides = 0
            sliding.prefersReducedMotion = { false }
            // Looks at both ends of each slide, where the pages reach
            // furthest, instead of waiting on Core Animation.
            sliding.runDetailSlide = { _, changes, completion in
                let check = { (end: String) in
                    window.layoutIfNeeded()
                    let shown = try? self.renderedPixels(of: neighbour.view, in: window)
                    guard shown != untouched else { return }
                    XCTFail("\(step) in the \(paneName) pane draws over the other pane at the slide's \(end)")
                    for (name, pixels) in [("before", untouched), ("during", shown ?? Data())] {
                        let picture = XCTAttachment(data: pixels, uniformTypeIdentifier: "public.tiff")
                        picture.name = "\(step) \(paneName) \(end) \(name)"
                        self.add(picture)
                    }
                }
                check("start")
                // Not animated: a locked screen draws nothing, so an
                // animation would never move there.
                let before = self.constraintConstants(in: sliding.view)
                changes(false)
                XCTAssertNotEqual(self.constraintConstants(in: sliding.view), before, "\(step): the slide moved")
                check("end")
                checkedSlides += 1
                completion()
            }

            step = "opening a task"
            sliding.presentTaskDetail(for: makeTask(id: "p1", title: "Parent"))
            let editor = try XCTUnwrap(sliding.detailController)
            step = "opening a subtask"
            editor.openSubtask(makeTask(id: "c1", title: "Subtask 1", parent: "p1"))
            let subtaskEditor = try XCTUnwrap(sliding.subtaskDetailController)
            step = "closing a subtask"
            subtaskEditor.cancelOperation(nil)
            XCTAssertNil(sliding.subtaskDetailController)
            step = "closing a task"
            editor.cancelOperation(nil)
            XCTAssertNil(sliding.detailController)
            XCTAssertEqual(checkedSlides, 4, "every slide ran and was checked")
        }
    }

    @MainActor
    private func constraintConstants(in view: NSView) -> [CGFloat] {
        view.constraints.map(\.constant) + view.subviews.flatMap { constraintConstants(in: $0) }
    }

    @MainActor
    private func showsSpinner(in view: NSView) -> Bool {
        if view.isHidden { return false }
        return view is NSProgressIndicator || view.subviews.contains { showsSpinner(in: $0) }
    }

    /// `renderedPixels(of:in:)` once pending updates have been drawn: no
    /// refresh spinner (it outlasts the pane's first load) and the same for
    /// ten run loop passes in a row.
    @MainActor
    private func settledPixels(of view: NSView, in window: NSWindow) throws -> Data {
        var pixels = try renderedPixels(of: view, in: window)
        var unchanged = 0
        let deadline = Date().addingTimeInterval(3)
        while unchanged < 10 {
            guard Date() < deadline else {
                XCTFail("the pane never stopped changing")
                break
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            window.layoutIfNeeded()
            let next = try renderedPixels(of: view, in: window)
            unchanged = next == pixels && !showsSpinner(in: view) ? unchanged + 1 : 0
            pixels = next
        }
        return pixels
    }

    /// What the window shows where `view` is, whatever view drew it.
    @MainActor
    private func renderedPixels(of view: NSView, in window: NSWindow) throws -> Data {
        let content = try XCTUnwrap(window.contentView)
        let area = view.convert(view.bounds, to: content)
        let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: area))
        content.cacheDisplay(in: area, to: bitmap)
        return try XCTUnwrap(bitmap.tiffRepresentation)
    }
}
