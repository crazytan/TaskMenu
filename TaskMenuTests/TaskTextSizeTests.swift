import AppKit
import XCTest
@testable import TaskMenu

/// The text size of the task lists and editor: its steps, how it is saved,
/// what grows with it, the Settings row and shortcuts, and what a change must keep.
@MainActor
final class TaskTextSizeTests: XCTestCase {
    private var userDefaults: UserDefaults!
    private var suiteName: String!
    private var windows: [NSWindow] = []

    override func setUp() async throws {
        suiteName = "dev.crazytan.TaskMenu.tests.textsize.\(UUID().uuidString)"
        userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        userDefaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        windows.forEach { $0.orderOut(nil) }
        windows = []
        userDefaults.removePersistentDomain(forName: suiteName)
        userDefaults = nil
        suiteName = nil
    }

    // MARK: - Steps

    func testStepsStopAtEachEnd() {
        XCTAssertEqual(TaskTextSize.bigger(than: 1), 1.15)
        XCTAssertEqual(TaskTextSize.smaller(than: 1), 0.9)
        XCTAssertNil(TaskTextSize.bigger(than: 1.5))
        XCTAssertNil(TaskTextSize.smaller(than: 0.8))
    }

    func testOtherValuesSnapToTheClosestStep() {
        XCTAssertEqual(TaskTextSize.snapped(1.2), 1.15)
        XCTAssertEqual(TaskTextSize.snapped(9), 1.5)
        XCTAssertEqual(TaskTextSize.snapped(-1), 0.8)
        XCTAssertEqual(TaskTextSize.snapped(.nan), 1)
        XCTAssertEqual(TaskTextSize.percentLabel(1.15), "115%")
    }

    // MARK: - AppState

    func testSizeStartsNormalAndIsSaved() {
        let state = makeState()
        XCTAssertEqual(state.taskTextScale, 1)
        XCTAssertTrue(state.isTextSizeNormal)

        state.increaseTextSize()
        state.increaseTextSize()
        XCTAssertEqual(makeState().taskTextScale, 1.3)

        state.resetTextSize()
        state.decreaseTextSize()
        XCTAssertEqual(makeState().taskTextScale, 0.9)
    }

    func testCommandsStopAtTheEnds() {
        let state = makeState()
        for _ in 0..<20 { state.increaseTextSize() }
        XCTAssertEqual(state.taskTextScale, 1.5)
        XCTAssertFalse(state.canIncreaseTextSize)
        for _ in 0..<20 { state.decreaseTextSize() }
        XCTAssertEqual(state.taskTextScale, 0.8)
        XCTAssertFalse(state.canDecreaseTextSize)
    }

    func testAStoredValueBetweenStepsLoadsAsAStep() {
        userDefaults.set(1.6, forKey: Constants.UserDefaults.taskTextScaleKey)
        XCTAssertEqual(makeState().taskTextScale, 1.5)
    }

    // MARK: - Rows

    func testRowsAndTheirTextGrow() throws {
        let state = makeState()
        state.tasks = [makeTask(id: "a", title: "Renew passport"), makeTask(id: "b", title: "Pack", notes: "Charger")]
        let content = makeHostedContentView()
        render(content, state)
        let outline = try XCTUnwrap(descendants(NSOutlineView.self, in: content).first)
        XCTAssertEqual(outline.rect(ofRow: 0).height, 34)
        XCTAssertEqual(outline.rect(ofRow: 1).height, 45)

        state.setTextSize(1.5)
        render(content, state)

        XCTAssertEqual(outline.rect(ofRow: 0).height, 51)
        XCTAssertEqual(outline.rect(ofRow: 1).height, 68)
        let title = try XCTUnwrap(label("Renew passport", in: outline))
        XCTAssertEqual(title.font?.pointSize ?? 0, 19.5, accuracy: 0.01)
        let notes = try XCTUnwrap(label("Charger", in: outline))
        let notesFont = notes.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        XCTAssertEqual(notesFont?.pointSize ?? 0, 17.25, accuracy: 0.01)
    }

    func testAChangeKeepsTheSelectedRow() throws {
        let state = makeState()
        state.tasks = [makeTask(id: "a", title: "A", position: "1"), makeTask(id: "b", title: "B", position: "2")]
        let content = makeHostedContentView()
        render(content, state)
        let outline = try XCTUnwrap(descendants(NSOutlineView.self, in: content).first)
        outline.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)

        state.increaseTextSize()
        render(content, state)

        XCTAssertEqual(outline.selectedRow, 1)
    }

    func testAChangeKeepsTextTypedInTheInlineSubtaskField() throws {
        let state = makeState()
        state.tasks = [makeTask(id: "a", title: "A")]
        let content = makeHostedContentView()
        render(content, state, addingSubtaskParentID: "a")
        let outline = try XCTUnwrap(descendants(NSOutlineView.self, in: content).first)
        _ = outline.view(atColumn: 0, row: 1, makeIfNecessary: true)
        try XCTUnwrap(descendants(TaskMenuTextField.self, in: content).first).stringValue = "Half a subt"

        state.increaseTextSize()
        render(content, state, addingSubtaskParentID: "a")

        _ = outline.view(atColumn: 0, row: 1, makeIfNecessary: true)
        let field = try XCTUnwrap(descendants(TaskMenuTextField.self, in: content).first)
        XCTAssertEqual(field.stringValue, "Half a subt")
        XCTAssertEqual(field.font?.pointSize ?? 0, 12.5 * 1.15, accuracy: 0.01)
    }

    func testAChangeKeepsTheCaretInTheInlineSubtaskField() async throws {
        let state = makeState()
        state.tasks = [makeTask(id: "a", title: "A")]
        let content = makeHostedContentView()
        let window = try XCTUnwrap(content.window)
        window.orderFront(nil)
        render(content, state, addingSubtaskParentID: "a")
        window.layoutIfNeeded()
        await settle()
        let field = try XCTUnwrap(descendants(TaskMenuTextField.self, in: content).first)
        field.stringValue = "Half a subt"
        XCTAssertTrue(window.makeFirstResponder(field))
        field.currentEditor()?.selectedRange = NSRange(location: 4, length: 0)

        // Twice in a row, before the first reload has given the focus back.
        for _ in 0..<2 {
            state.increaseTextSize()
            render(content, state, addingSubtaskParentID: "a")
            window.layoutIfNeeded()
        }
        await settle()

        let resized = try XCTUnwrap(descendants(TaskMenuTextField.self, in: content).first)
        XCTAssertFalse(resized === field)
        XCTAssertEqual(resized.stringValue, "Half a subt")
        XCTAssertEqual(resized.currentEditor()?.selectedRange, NSRange(location: 4, length: 0))
    }

    /// Near the bottom of a long list, taller rows push the field out of view,
    /// where its row isn't rebuilt. It is scrolled back, with its text and caret,
    /// however many steps are taken at once.
    func testAChangeKeepsTheInlineSubtaskFieldInViewInALongList() async throws {
        let (state, content, window, outline) = try await longListWithInlineSubtaskField()
        let composerRow = Self.longListParentRow + 1

        for _ in 0..<2 {
            state.increaseTextSize()
            render(content, state, addingSubtaskParentID: Self.longListParentID)
            window.layoutIfNeeded()
        }
        await settle()

        XCTAssertTrue(outline.visibleRect.contains(outline.rect(ofRow: composerRow)))
        let field = try XCTUnwrap(descendants(TaskMenuTextField.self, in: outline).first)
        XCTAssertEqual(field.stringValue, "Half a subt")
        XCTAssertEqual(field.currentEditor()?.selectedRange, NSRange(location: 4, length: 0))
    }

    /// Two changes in a row with no layout between, so the first one's row was
    /// never built.
    func testTwoChangesBeforeTheRowIsRebuiltKeepTheTypedText() async throws {
        let (state, content, window, outline) = try await longListWithInlineSubtaskField()

        for _ in 0..<2 {
            state.increaseTextSize()
            render(content, state, addingSubtaskParentID: Self.longListParentID)
        }
        window.layoutIfNeeded()
        await settle()

        let field = try XCTUnwrap(descendants(TaskMenuTextField.self, in: outline).first)
        XCTAssertEqual(field.stringValue, "Half a subt")
    }

    /// The new size is drawn first, with the field's row pushed down, and only
    /// then is another task's field opened.
    func testTypedTextNeverShowsUnderAnotherTask() async throws {
        let (state, content, window, outline) = try await longListWithInlineSubtaskField()

        state.setTextSize(1.3)
        render(content, state, addingSubtaskParentID: Self.longListParentID)
        window.layoutIfNeeded()
        await settle()
        // Straight to another task's field, then closed and opened again.
        for parentID in ["t0", nil, Self.longListParentID] as [String?] {
            render(content, state, addingSubtaskParentID: parentID)
            guard let parentID else { continue }
            let row = (parentID == "t0" ? 0 : Self.longListParentRow) + 1
            outline.scrollRowToVisible(row)
            window.layoutIfNeeded()
            await settle()
            // The row's own field: the closed one may still be fading out.
            let cell = try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: true))
            let field = try XCTUnwrap(descendants(TaskMenuTextField.self, in: cell).first)
            XCTAssertEqual(field.stringValue, "", parentID)
        }
    }

    /// With the inline field left open, typing goes on where it was.
    func testAChangeDoesNotMoveFocusToTheInlineSubtaskField() async throws {
        let state = makeState()
        state.tasks = [makeTask(id: "a", title: "A")]
        let content = makeHostedContentView()
        let window = try XCTUnwrap(content.window)
        window.orderFront(nil)
        let other = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        window.contentView?.addSubview(other)
        render(content, state, addingSubtaskParentID: "a")
        window.layoutIfNeeded()
        await settle()
        XCTAssertTrue(window.makeFirstResponder(other))

        state.increaseTextSize()
        render(content, state, addingSubtaskParentID: "a")
        window.layoutIfNeeded()
        await settle()

        XCTAssertNotNil(other.currentEditor())
    }

    // MARK: - Editor

    func testAnOpenEditorResizesAndKeepsWhatWasTyped() async throws {
        let state = makeState()
        let task = makeTask(id: "a", title: "Renew passport")
        state.tasks = [task, makeTask(id: "c", title: "Photos", parent: "a")]
        let editor = TaskDetailAppKitViewController(appState: state, task: task, onDismiss: {})
        host(editor)
        editor.titleField.stringValue = "Renew my passport"
        editor.notesTextView.string = "Bring the form"
        editor.openAddSubtaskField()
        editor.addSubtaskField?.stringValue = "Book a slot"

        state.setTextSize(1.5)
        await settle()
        editor.view.layoutSubtreeIfNeeded()

        XCTAssertEqual(editor.titleField.font?.pointSize ?? 0, 19.5, accuracy: 0.01)
        XCTAssertEqual(editor.notesTextView.font?.pointSize ?? 0, 19.5, accuracy: 0.01)
        XCTAssertEqual(editor.titleField.stringValue, "Renew my passport")
        XCTAssertEqual(editor.currentNotesText, "Bring the form")
        XCTAssertEqual(editor.addSubtaskField?.stringValue, "Book a slot")
        XCTAssertEqual(editor.addSubtaskField?.font?.pointSize ?? 0, 19.5, accuracy: 0.01)
        XCTAssertNotNil(editor.addSubtaskField?.window)
        let row = try XCTUnwrap(descendants(TaskDetailSubtaskRow.self, in: editor.view).first)
        XCTAssertEqual(row.frame.height, 48)
        XCTAssertEqual(label("Subtasks", in: editor.view)?.font?.pointSize ?? 0, 16.5, accuracy: 0.01)
        XCTAssertEqual(label("List", in: editor.view)?.font?.pointSize ?? 0, 19.5, accuracy: 0.01)
    }

    func testAnOpenEditorKeepsTheCaretInTheSubtaskField() async throws {
        let state = makeState()
        let task = makeTask(id: "a", title: "Renew passport")
        state.tasks = [task]
        let editor = TaskDetailAppKitViewController(appState: state, task: task, onDismiss: {})
        let window = host(editor)
        editor.openAddSubtaskField()
        await settle()
        let field = try XCTUnwrap(editor.addSubtaskField)
        field.stringValue = "Book a slot"
        XCTAssertTrue(window.makeFirstResponder(field))
        field.currentEditor()?.selectedRange = NSRange(location: 4, length: 0)

        state.increaseTextSize()
        await settle()

        XCTAssertEqual(field.currentEditor()?.selectedRange, NSRange(location: 4, length: 0))
        XCTAssertEqual(field.stringValue, "Book a slot")
    }

    func testFormattedNotesFollowTheSize() async throws {
        let state = makeState()
        let task = makeTask(id: "a", title: "Renew passport", notes: "Bring the **form**")
        state.tasks = [task]
        let editor = TaskDetailAppKitViewController(appState: state, task: task, onDismiss: {})
        host(editor)
        XCTAssertEqual(editor.notesMode, .view)

        state.setTextSize(1.5)
        await settle()

        let font = editor.notesTextView.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        XCTAssertEqual(font?.pointSize ?? 0, 19.5, accuracy: 0.01)
        XCTAssertEqual(editor.currentNotesText, "Bring the **form**")
    }

    /// Each list marker stays in its column, with the item's text after it on
    /// the same line.
    func testListItemsStayBesideTheirMarkersAtEverySize() throws {
        for scale in TaskTextSize.steps {
            let rendered = MarkdownNotesRenderer.render(
                "- [x] Agree\n- [ ] Check\n- Bullet\n10. Tenth",
                font: .systemFont(ofSize: 13 * scale),
                color: .labelColor
            )
            let storage = NSTextStorage(attributedString: rendered)
            let layout = NSLayoutManager()
            let container = NSTextContainer(size: NSSize(width: 270, height: CGFloat.greatestFiniteMagnitude))
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
            layout.ensureLayout(for: container)

            var lines = 0
            layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { _, _, _, _, _ in lines += 1 }
            XCTAssertEqual(lines, 4, "an item wrapped after its marker at \(scale)")
        }
    }

    /// A three-line title at the largest size leaves the last rows inside
    /// the popover, with and without its strips: the notes and subtasks
    /// scroll instead.
    func testTheEditorFitsThePopoverAtTheLargestSize() throws {
        let strips = TaskMenuMetrics.demoBannerHeight + TaskMenuMetrics.errorStripHeight
        for height in [TaskMenuMetrics.signedInPopoverHeight,
                       TaskMenuMetrics.signedInPopoverHeight - TaskMenuMetrics.errorStripHeight,
                       TaskMenuMetrics.signedInPopoverHeight - strips] {
            let state = makeState()
            state.setTextSize(1.5)
            let task = makeTask(id: "a", title: String(repeating: "A long title ", count: 12), notes: "Notes")
            state.tasks = [task] + (0..<8).map { makeTask(id: "s\($0)", title: "Subtask \($0)", parent: "a") }
            let editor = TaskDetailAppKitViewController(appState: state, task: task, onDismiss: {})
            // Held at the pane's size by required constraints, as in the popover.
            let pane = NSViewController()
            pane.view = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: height))
            pane.view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                pane.view.widthAnchor.constraint(equalToConstant: 320),
                pane.view.heightAnchor.constraint(equalToConstant: height)
            ])
            pane.addChild(editor)
            pane.view.addSubview(editor.view)
            TaskMenuAppKit.pin(editor.view, to: pane.view)
            host(pane)

            let subtasks = try XCTUnwrap(editor.subtaskListStack.enclosingScrollView)
            let frame = subtasks.convert(subtasks.bounds, to: editor.view)
            XCTAssertEqual(editor.view.frame.height, height, accuracy: 0.5)
            XCTAssertTrue(editor.view.bounds.insetBy(dx: -0.5, dy: -0.5).contains(frame), "\(frame) at \(height)")
            XCTAssertGreaterThanOrEqual(frame.height, 64 - 0.5, "pane height \(height)")
            XCTAssertGreaterThanOrEqual(
                editor.titleField.frame.height, editor.titleField.intrinsicContentSize.height - 0.5,
                "the title is cut at \(height)"
            )
        }
    }

    // MARK: - Settings and shortcuts

    func testTheSettingsRowShowsTheSizeAndChangesIt() async throws {
        let state = makeState()
        let settings = SettingsWindowController(appState: state)
        settings.select(.tasks)
        let window = try XCTUnwrap(settings.window)
        windows.append(window)
        let content = try XCTUnwrap(window.contentView)
        let row = try XCTUnwrap(descendants(SettingsRowView.self, in: content).first { $0.title == "Text size" })
        let popUp = try XCTUnwrap(descendants(SettingsPopUpButton.self, in: row).first)
        XCTAssertEqual(popUp.itemTitles, ["80%", "90%", "100%", "115%", "130%", "150%"])
        XCTAssertEqual(popUp.titleOfSelectedItem, "100%")

        popUp.selectItem(withTitle: "130%")
        XCTAssertTrue(popUp.sendAction(popUp.action, to: popUp.target))
        XCTAssertEqual(state.taskTextScale, 1.3)
        XCTAssertEqual(makeState().taskTextScale, 1.3)

        // A shortcut used in the popover shows in an open Settings window.
        state.resetTextSize()
        await settle()
        XCTAssertEqual(popUp.titleOfSelectedItem, "100%")
    }

    func testThePopoverAnswersTheShortcuts() async throws {
        let state = makeState()
        state.isSignedIn = true
        state.hasCompletedInitialTaskLoad = true
        let popover = TaskPopoverViewController(appState: state, onRequestClose: {}, clearsWindowBackground: false)
        host(popover)

        // As from ⌘+ with the caret in the filter field.
        let list = try XCTUnwrap(popover.children.first)
        var responder: NSResponder? = list.view
        while let current = responder, !current.responds(to: #selector(TaskPopoverViewController.increaseTextSize(_:))) {
            responder = current.nextResponder
        }
        XCTAssertTrue(responder === popover)
        let bigger = NSMenuItem(title: "", action: #selector(TaskPopoverViewController.increaseTextSize(_:)), keyEquivalent: "+")
        XCTAssertTrue(popover.validateMenuItem(bigger))
        for _ in 0..<5 { popover.increaseTextSize(nil) }
        XCTAssertEqual(state.taskTextScale, 1.5)
        XCTAssertFalse(popover.validateMenuItem(bigger))
        popover.resetTextSize(nil)
        XCTAssertEqual(state.taskTextScale, 1)
    }

    func testTheShortcutsDoNothingOnTheSignInScreen() {
        let state = makeState()
        let popover = TaskPopoverViewController(appState: state, onRequestClose: {}, clearsWindowBackground: false)
        host(popover)

        let bigger = NSMenuItem(title: "", action: #selector(TaskPopoverViewController.increaseTextSize(_:)), keyEquivalent: "+")
        XCTAssertFalse(popover.validateMenuItem(bigger))
        popover.increaseTextSize(nil)
        XCTAssertEqual(state.taskTextScale, 1)
    }

    // MARK: - Helpers

    private static let longListParentRow = 11
    private static let longListParentID = "t11"

    /// 40 tasks in a 320 x 480 list, with "Half a subt" typed in the inline
    /// field of the lowest task that shows its field without scrolling.
    private func longListWithInlineSubtaskField() async throws -> (
        AppState, TaskListContentView, NSWindow, NSOutlineView
    ) {
        let state = makeState()
        state.tasks = (0..<40).map {
            makeTask(id: "t\($0)", title: "Task \($0)", position: String(format: "%03d", $0))
        }
        let content = makeHostedContentView()
        let window = try XCTUnwrap(content.window)
        window.orderFront(nil)
        render(content, state, addingSubtaskParentID: Self.longListParentID)
        window.layoutIfNeeded()
        await settle()
        let outline = try XCTUnwrap(descendants(NSOutlineView.self, in: content).first)
        XCTAssertTrue(outline.visibleRect.contains(outline.rect(ofRow: Self.longListParentRow + 1)))
        let field = try XCTUnwrap(descendants(TaskMenuTextField.self, in: outline).first)
        field.stringValue = "Half a subt"
        XCTAssertTrue(window.makeFirstResponder(field))
        field.currentEditor()?.selectedRange = NSRange(location: 4, length: 0)
        return (state, content, window, outline)
    }

    private func makeState() -> AppState {
        AppState(
            authService: GoogleAuthService(keychain: InMemoryKeychainService()),
            userDefaults: userDefaults,
            dueDateNotificationService: TestDueDateNotificationService()
        )
    }

    private func makeTask(
        id: String,
        title: String,
        notes: String? = nil,
        parent: String? = nil,
        position: String = "1"
    ) -> TaskItem {
        TaskItem(
            id: id,
            title: title,
            notes: notes,
            status: .needsAction,
            due: nil,
            selfLink: nil,
            parent: parent,
            position: position,
            updated: nil
        )
    }

    private func makeHostedContentView() -> TaskListContentView {
        let content = TaskListContentView()
        let window = makeWindow()
        if let contentView = window.contentView {
            contentView.addSubview(content)
            TaskMenuAppKit.pin(content, to: contentView)
        }
        window.layoutIfNeeded()
        return content
    }

    @discardableResult
    private func host(_ controller: NSViewController) -> NSWindow {
        let window = makeWindow()
        window.contentViewController = controller
        controller.view.layoutSubtreeIfNeeded()
        return window
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 480),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        windows.append(window)
        return window
    }

    private func render(_ content: TaskListContentView, _ state: AppState, addingSubtaskParentID: String? = nil) {
        content.render(
            appState: state,
            showCompleted: false,
            expandedCompletedSubtaskParentIDs: [],
            addingSubtaskParentID: addingSubtaskParentID
        )
    }

    /// Lets observation callbacks and deferred focus run.
    private func settle() async {
        for _ in 0..<5 {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private func descendants<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants(type, in: $0) }
    }

    private func label(_ text: String, in view: NSView) -> NSTextField? {
        if let outline = view as? NSOutlineView {
            for row in 0..<outline.numberOfRows {
                _ = outline.view(atColumn: 0, row: row, makeIfNecessary: true)
            }
        }
        return descendants(NSTextField.self, in: view).first { !$0.isEditable && $0.stringValue == text }
    }
}
