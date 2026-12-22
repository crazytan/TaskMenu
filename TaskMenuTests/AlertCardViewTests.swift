import AppKit
import XCTest
@testable import TaskMenu

/// The card the popover draws for `AlertService`'s question: what it shows,
/// that it blocks everything under it, and its keys. Hosted in a window that
/// is never key; events go straight to the window or what holds focus.
@MainActor
final class AlertCardViewTests: XCTestCase {
    private var window: NSWindow?
    private var state: AppState?
    private var popover: TaskPopoverViewController?
    private var answers: [String] = []

    override func tearDown() async throws {
        window?.close()
        window = nil
        popover = nil
        state = nil
    }

    // MARK: - Helpers

    private let question = InAppAlert(
        icon: .warning,
        title: "Delete “Groceries”?",
        message: "Its 14 tasks will be deleted.",
        buttons: [.cancel, .init(title: "Delete", role: .destructive)]
    )

    /// The popover's content on two lists, one or two panes, in a window.
    private func makePopover(sideBySide: Bool = false) throws -> (AppState, TaskPopoverViewController) {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "AlertCardViewTests-\(UUID().uuidString)"))
        let state = AppState(
            api: DemoTasksAPI(),
            userDefaults: defaults,
            dueDateNotificationService: TestDueDateNotificationService(),
            updateChecker: DisabledUpdateChecker(),
            widgetSnapshotPublisher: NoOpTaskWidgetSnapshotPublisher()
        )
        state.isSignedIn = true
        state.hasCompletedInitialTaskLoad = true
        state.taskLists = [
            TaskList(id: "one", title: "One", selfLink: nil, updated: nil),
            TaskList(id: "two", title: "Two", selfLink: nil, updated: nil)
        ]
        state.selectedListId = "one"
        state.tasks = [TaskItem(
            id: "t1", title: "Milk", notes: nil, status: .needsAction, due: nil,
            selfLink: nil, parent: nil, position: nil, updated: nil
        )]
        state.sideBySideListsEnabled = sideBySide
        let popover = TaskPopoverViewController(appState: state, onRequestClose: {})
        _ = popover.view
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
        self.window = window
        self.state = state
        self.popover = popover
        return (state, popover)
    }

    private func ask(_ alert: InAppAlert? = nil) {
        state?.alerts.present(alert ?? question) { self.answers.append($0.title) }
        window?.layoutIfNeeded()
    }

    private func allSubviews(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { allSubviews(of: $0) }
    }

    private func button(_ title: String) -> NSButton? {
        guard let view = popover?.view else { return nil }
        return allSubviews(of: view).compactMap { $0 as? NSButton }.first { $0.title == title }
    }

    private func label(_ text: String) -> NSTextField? {
        guard let view = popover?.view else { return nil }
        return allSubviews(of: view).compactMap { $0 as? NSTextField }.first { $0.stringValue == text }
    }

    private func frameInPopover(_ view: NSView) -> NSRect {
        view.convert(view.bounds, to: popover?.view)
    }

    private func key(_ characters: String, _ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window?.windowNumber ?? 0, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        ))
    }

    /// Sends a key press the way the window would: key equivalents first,
    /// then whatever holds focus.
    private func press(_ event: NSEvent) throws {
        let window = try XCTUnwrap(window)
        if window.performKeyEquivalent(with: event) { return }
        try XCTUnwrap(window.firstResponder).keyDown(with: event)
    }

    // MARK: - Content

    func testTheCardShowsTheQuestionAndGoesWithTheAnswer() throws {
        _ = try makePopover()
        XCTAssertNil(button("Delete"))
        ask()

        XCTAssertNotNil(label("Delete “Groceries”?"))
        XCTAssertNotNil(label("Its 14 tasks will be deleted."))
        let delete = try XCTUnwrap(button("Delete"))
        XCTAssertTrue(delete.hasDestructiveAction)

        state?.alerts.cancel()
        XCTAssertNil(button("Delete"))
        XCTAssertNil(label("Delete “Groceries”?"))
    }

    func testCancelAndDeleteSitSideBySideAtOneWidthInACenteredCard() throws {
        for sideBySide in [false, true] {
            let (_, popover) = try makePopover(sideBySide: sideBySide)
            ask()
            let cancel = frameInPopover(try XCTUnwrap(button("Cancel")))
            let delete = frameInPopover(try XCTUnwrap(button("Delete")))

            XCTAssertLessThan(cancel.maxX, delete.minX)
            XCTAssertEqual(cancel.midY, delete.midY, accuracy: 0.5)
            XCTAssertEqual(cancel.width, delete.width, accuracy: 0.5)
            XCTAssertEqual((cancel.minX + delete.maxX) / 2, popover.view.bounds.midX, accuracy: 1)
        }
    }

    /// The whole link has to be readable before it is opened, so a long
    /// message scrolls inside the card instead of being cut or pushing the
    /// buttons out.
    func testALongMessageScrollsAndKeepsTheButtonsInView() throws {
        let (_, popover) = try makePopover()
        let url = "claude://resume/" + String(repeating: "abcdefghij", count: 200)
        ask(InAppAlert(icon: .warning, title: "Open?", message: url, buttons: question.buttons))

        XCTAssertTrue(popover.view.bounds.contains(frameInPopover(try XCTUnwrap(button("Delete")))))
        let message = try XCTUnwrap(label(url))
        let scroll = try XCTUnwrap(message.enclosingScrollView)
        XCTAssertGreaterThan(message.frame.height, scroll.contentSize.height)
        XCTAssertEqual(message.frame.width, scroll.contentSize.width, accuracy: 0.5)
        XCTAssertEqual(scroll.documentVisibleRect.minY, 0, accuracy: 0.5, "starts at the top")
    }

    func testAnAppLinksButtonsFitALongAppName() throws {
        _ = try makePopover()
        let url = try XCTUnwrap(URL(string: "vscode://file/x"))
        let alert = TaskAppLinkConfirmation(appName: "Visual Studio Code", url: url).alert
        ask(alert)
        XCTAssertNotNil(label("Open this link in Visual Studio Code?"))
        for title in alert.buttons.map(\.title) {
            let button = try XCTUnwrap(button(title))
            XCTAssertLessThanOrEqual(button.intrinsicContentSize.width, button.frame.width)
        }
    }

    // MARK: - Blocking

    func testNothingUnderTheCardCanBeClicked() throws {
        for sideBySide in [false, true] {
            let (_, popover) = try makePopover(sideBySide: sideBySide)
            let pages = popover.children.map(\.view)
            let bounds = popover.view.bounds
            let points = stride(from: 5, to: bounds.width, by: 15).flatMap { x in
                stride(from: 5, to: bounds.height, by: 15).map { NSPoint(x: x, y: $0) }
            }
            func hitsPage(_ point: NSPoint) -> Bool {
                guard let hit = popover.view.hitTest(point) else { return false }
                return pages.contains { hit.isDescendant(of: $0) }
            }
            XCTAssertTrue(points.contains(where: hitsPage))
            ask()
            XCTAssertFalse(points.contains(where: hitsPage), "every click lands on the card's layer")
        }
    }

    /// Key equivalents travel the whole view tree, not only the focused view,
    /// so the list's shortcuts must be cut off too.
    func testShortcutsOfTheViewsUnderneathAreOff() throws {
        let (_, popover) = try makePopover()
        let probe = KeyEquivalentProbe()
        popover.children.first?.view.addSubview(probe)
        let event = try key("]", 30, .command)
        _ = window?.performKeyEquivalent(with: event)
        XCTAssertEqual(probe.count, 1)

        ask()
        _ = window?.performKeyEquivalent(with: event)
        XCTAssertEqual(probe.count, 1)

        state?.alerts.cancel()
        _ = window?.performKeyEquivalent(with: event)
        XCTAssertEqual(probe.count, 2)
    }

    /// ⌘N and ⌘F find their action through the responder chain.
    func testMenuShortcutsDoNotReachTheListPage() throws {
        let (_, popover) = try makePopover()
        let outline = try XCTUnwrap(allSubviews(of: popover.view).first { $0 is TaskListOutlineView })
        XCTAssertTrue(try XCTUnwrap(window).makeFirstResponder(outline))
        ask()
        for action in [#selector(TaskListAppKitViewController.focusQuickAdd(_:)), #selector(TaskListAppKitViewController.focusFilterField(_:))] {
            var responder = window?.firstResponder
            while let current = responder {
                XCTAssertFalse(current.responds(to: action))
                responder = current.nextResponder
            }
        }
    }

    // MARK: - Keys

    func testCancelHoldsFocusAndTheOldFocusComesBack() throws {
        _ = try makePopover()
        let window = try XCTUnwrap(window)
        let outline = try XCTUnwrap(allSubviews(of: try XCTUnwrap(popover).view).first { $0 is TaskListOutlineView })
        XCTAssertTrue(window.makeFirstResponder(outline))

        ask()
        XCTAssertTrue(window.firstResponder === button("Cancel"))
        state?.alerts.cancel()
        XCTAssertTrue(window.firstResponder === outline)
    }

    /// A save landing closes its subtask editor, which hands focus to the
    /// parent's editor; with a card up, the card keeps the keyboard.
    func testASubtaskEditorClosingInTheOtherPaneLeavesFocusOnTheCard() async throws {
        for (characters, keyCode) in [("\r", 36), ("\u{1b}", 53)] as [(String, UInt16)] {
            answers = []
            let (state, popover) = try makePopover(sideBySide: true)
            let window = try XCTUnwrap(window)
            let pane = try XCTUnwrap(popover.children.first as? TaskListAppKitViewController)
            pane.prefersReducedMotion = { true }
            pane.presentTaskDetail(for: state.tasks[0])
            pane.detailController?.onOpenSubtask?(TaskItem(
                id: "c1", title: "Oat", notes: nil, status: .needsAction, due: nil,
                selfLink: nil, parent: "t1", position: nil, updated: nil
            ))
            let subtask = try XCTUnwrap(pane.subtaskDetailController)
            ask()
            XCTAssertTrue(window.firstResponder === button("Cancel"))

            subtask.cancelOperation(nil)
            XCTAssertNil(pane.subtaskDetailController)
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertTrue(window.firstResponder === button("Cancel"))
            try press(try key(characters, keyCode))
            XCTAssertEqual(answers, ["Cancel"], "key \(keyCode)")
            let focused = try XCTUnwrap(window.firstResponder as? NSView)
            let editor = try XCTUnwrap(pane.detailController).view
            XCTAssertTrue(focused.isDescendant(of: editor), "\(focused)")
            window.close()
        }
    }

    /// Without a card the parent's editor takes focus as before.
    func testASubtaskEditorClosingWithoutACardFocusesTheParentEditor() async throws {
        let (state, popover) = try makePopover()
        let pane = try XCTUnwrap(popover.children.first as? TaskListAppKitViewController)
        pane.prefersReducedMotion = { true }
        pane.presentTaskDetail(for: state.tasks[0])
        pane.detailController?.onOpenSubtask?(TaskItem(
            id: "c1", title: "Oat", notes: nil, status: .needsAction, due: nil,
            selfLink: nil, parent: "t1", position: nil, updated: nil
        ))
        try XCTUnwrap(pane.subtaskDetailController).cancelOperation(nil)
        try await Task.sleep(for: .milliseconds(50))
        let focused = try XCTUnwrap(window?.firstResponder as? NSView)
        XCTAssertTrue(focused.isDescendant(of: try XCTUnwrap(pane.detailController).view))
    }

    private func quickAddField(in popover: TaskPopoverViewController) throws -> TaskMenuTextField {
        try XCTUnwrap(allSubviews(of: popover.view).compactMap { $0 as? TaskMenuTextField }
            .first { $0.placeholderString?.hasPrefix("Add a task") == true })
    }

    /// Focusing a field selects its text, so the next key would replace a
    /// half-typed draft.
    func testADraftKeepsItsCaretOrSelection() throws {
        let (state, popover) = try makePopover()
        let field = try quickAddField(in: popover)
        for selection in [NSRange(location: 8, length: 0), NSRange(location: 4, length: 2)] {
            field.stringValue = "Buy milk"
            XCTAssertTrue(try XCTUnwrap(window).makeFirstResponder(field))
            try XCTUnwrap(field.currentEditor()).selectedRange = selection
            ask()
            state.alerts.cancel()
            XCTAssertEqual(field.currentEditor()?.selectedRange, selection)
            XCTAssertEqual(field.stringValue, "Buy milk")
        }
    }

    /// Cancelling a delete question also asks for quick-add focus.
    func testADraftKeepsItsCaretAfterADeleteQuestion() async throws {
        let (state, popover) = try makePopover()
        state.selectedListId = "two"
        let pane = try XCTUnwrap(popover.children.first as? TaskListAppKitViewController)
        func deleteItem() -> NSMenuItem? {
            pane.listPickerMenu?.items.first { $0.title == TaskListManagementPresentation.deleteMenuTitle }
        }
        for _ in 0..<200 where deleteItem()?.isEnabled != true {
            try await Task.sleep(for: .milliseconds(10))
        }
        let field = try quickAddField(in: popover)
        field.stringValue = "Buy milk"
        XCTAssertTrue(try XCTUnwrap(window).makeFirstResponder(field))
        try XCTUnwrap(field.currentEditor()).selectedRange = NSRange(location: 3, length: 0)
        let item = try XCTUnwrap(deleteItem())
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
        for _ in 0..<200 where state.alerts.current == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNotNil(state.alerts.current)

        state.alerts.cancel()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(field.currentEditor()?.selectedRange, NSRange(location: 3, length: 0))
    }

    func testReturnEnterAndEscapeCancel() throws {
        _ = try makePopover()
        for (characters, keyCode) in [("\r", 36), ("\u{3}", 76), ("\u{1b}", 53)] as [(String, UInt16)] {
            answers = []
            ask()
            try press(try key(characters, keyCode))
            XCTAssertEqual(answers, ["Cancel"], "key \(keyCode)")
            XCTAssertNil(state?.alerts.current)
        }
    }

    /// With Full Keyboard Access, Tab can focus Delete; Return still cancels.
    func testReturnAndEscapeCancelEvenWithDeleteFocused() throws {
        _ = try makePopover()
        for (characters, keyCode) in [("\r", 36), ("\u{1b}", 53)] as [(String, UInt16)] {
            answers = []
            ask()
            let delete = try XCTUnwrap(button("Delete"))
            XCTAssertTrue(try XCTUnwrap(window).makeFirstResponder(delete))
            try press(try key(characters, keyCode))
            XCTAssertEqual(answers, ["Cancel"])
        }
    }

    func testTabStaysOnTheCard() throws {
        _ = try makePopover()
        ask()
        let cancel = try XCTUnwrap(button("Cancel"))
        let delete = try XCTUnwrap(button("Delete"))
        for _ in 0..<3 {
            try press(try key("\t", 48))
            let focused = try XCTUnwrap(window?.firstResponder as? NSView)
            XCTAssertTrue(focused === cancel || focused === delete, "\(focused)")
        }
        XCTAssertTrue(answers.isEmpty)
    }

    func testOnlyAClickOnDeleteAnswersDelete() throws {
        _ = try makePopover()
        ask()
        try XCTUnwrap(button("Delete")).performClick(nil)
        XCTAssertEqual(answers, ["Delete"])
        ask()
        try XCTUnwrap(button("Cancel")).performClick(nil)
        XCTAssertEqual(answers, ["Delete", "Cancel"])
    }

    // MARK: - Lifetime

    /// Closing the popover (an outside click) drops the question unanswered.
    func testClosingThePopoverTakesTheQuestionDown() throws {
        let (state, popover) = try makePopover()
        ask()
        XCTAssertNotNil(state.alerts.current)
        popover.viewDidDisappear()
        XCTAssertNil(state.alerts.current)
        XCTAssertTrue(answers.isEmpty)
    }

    /// An expired session swaps the lists for the sign-in screen.
    func testSigningOutTakesTheQuestionDown() async throws {
        let (state, _) = try makePopover()
        ask()
        XCTAssertNotNil(state.alerts.current)
        state.isSignedIn = false
        for _ in 0..<200 where state.alerts.current != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(state.alerts.current)
        XCTAssertTrue(answers.isEmpty)
    }
}

/// Counts the key equivalents offered to it and takes none.
private final class KeyEquivalentProbe: NSView {
    var count = 0
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        count += 1
        return false
    }
}
