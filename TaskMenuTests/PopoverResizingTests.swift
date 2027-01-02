import AppKit
import XCTest
@testable import TaskMenu

/// Dragging the popover's edges: the size under the pointer, what is
/// remembered, and that the panes and the editor follow.
@MainActor
final class PopoverResizingTests: XCTestCase {
    private let screen = CGRect(x: 8, y: 8, width: 1424, height: 850)
    private let minimum = CGSize(width: 320, height: 480)

    /// A 320 x 480 popover under an icon at `anchorX`, its content's top at 858.
    private func start(anchorX: CGFloat, minX: CGFloat? = nil, width: CGFloat = 320) -> PopoverResizing.Start {
        PopoverResizing.Start(
            frame: CGRect(x: minX ?? anchorX - width / 2, y: 378, width: width, height: 480),
            pointer: CGPoint(x: 500, y: 378),
            anchorX: anchorX,
            screen: screen
        )
    }

    private func size(_ edge: PopoverResizing.Edge, _ start: PopoverResizing.Start, dx: CGFloat = 0, dy: CGFloat = 0) -> CGSize {
        let pointer = CGPoint(x: start.pointer.x + dx, y: start.pointer.y + dy)
        return PopoverResizing.size(dragging: edge, from: start, to: pointer, minimum: minimum)
    }

    func testASideMovesTheOtherOneTooUnderTheIcon() {
        let start = start(anchorX: 700)
        XCTAssertEqual(size(.right, start, dx: 40, dy: -50), CGSize(width: 400, height: 480))
        XCTAssertEqual(size(.left, start, dx: -40), CGSize(width: 400, height: 480))
    }

    func testTheBottomAndTheCorners() {
        let start = start(anchorX: 700)
        XCTAssertEqual(size(.bottom, start, dx: 40, dy: -100), CGSize(width: 320, height: 580))
        XCTAssertEqual(size(.bottomLeft, start, dx: -40, dy: -100), CGSize(width: 400, height: 580))
        XCTAssertEqual(size(.bottomRight, start, dx: 40, dy: -100), CGSize(width: 400, height: 580))
    }

    func testOnlyTheDraggedSideMovesOnceTheOtherMeetsTheScreen() {
        // 172 pt from the icon to the screen's right edge.
        let centered = start(anchorX: 1260)
        XCTAssertEqual(size(.left, centered, dx: -12).width, 344)
        XCTAssertEqual(size(.left, centered, dx: -112).width, 444)
        // Back again within one drag, to the size it began at.
        XCTAssertEqual(size(.left, centered, dx: 0).width, 320)
        // The same from the left edge of the screen: 172 pt from it.
        let mirrored = start(anchorX: 180)
        XCTAssertEqual(size(.right, mirrored, dx: 12).width, 344)
        XCTAssertEqual(size(.right, mirrored, dx: 112).width, 444)
        // Already pushed aside when the drag begins.
        let pushed = start(anchorX: 1332, minX: 1112)
        XCTAssertEqual(size(.left, pushed, dx: -100).width, 420)
    }

    func testThePinnedSideDoesNotChangeTheWidth() {
        // Against the right edge of the screen, 800 wide.
        let pushed = start(anchorX: 1180, minX: 632, width: 800)
        for dx in [-100, 0, 100] as [CGFloat] {
            XCTAssertEqual(size(.right, pushed, dx: dx), CGSize(width: 800, height: 480))
            XCTAssertEqual(size(.bottomRight, pushed, dx: dx, dy: -60), CGSize(width: 800, height: 540))
        }
        XCTAssertEqual(size(.left, pushed, dx: 100).width, 700)
        // Against the left one.
        let mirrored = start(anchorX: 260, minX: 8, width: 800)
        XCTAssertEqual(size(.left, mirrored, dx: 100).width, 800)
        XCTAssertEqual(size(.bottomLeft, mirrored, dx: 100, dy: -60), CGSize(width: 800, height: 540))
        XCTAssertEqual(size(.right, mirrored, dx: -100).width, 700)
    }

    func testASideIsPinnedOnlyWhileThePopoverIsOffCenter() {
        func pinned(minX: CGFloat, width: CGFloat) -> [PopoverResizing.Edge] {
            PopoverResizing.Edge.allCases.filter {
                PopoverResizing.isPinned($0, frame: CGRect(x: minX, y: 0, width: width, height: 480), anchorX: 1180)
            }
        }
        XCTAssertEqual(pinned(minX: 632, width: 800), [.right, .bottomRight])
        XCTAssertEqual(pinned(minX: 1100, width: 800), [.left, .bottomLeft])
        XCTAssertEqual(pinned(minX: 1020, width: 320), [])
        // An odd width can't be centered to the point.
        XCTAssertEqual(pinned(minX: 1019, width: 321), [])
    }

    func testThePinnedSideShowsNoResizeCursor() throws {
        try withState { state, _ in
            let popover = TaskPopoverViewController(appState: state, onRequestClose: {})
            let window = show(popover, size: NSSize(width: 320, height: 480))
            defer { window.close() }
            let handles = popover.view.subviews.compactMap { $0 as? PopoverResizeHandle }
            @MainActor func handle(_ edge: PopoverResizing.Edge) throws -> PopoverResizeHandle {
                try XCTUnwrap(handles.first { $0.edge == edge })
            }
            var anchorX = window.frame.midX
            popover.resizeSurroundings = { (anchorX, NSRect(x: 0, y: 0, width: 4000, height: 4000)) }
            XCTAssertTrue(handles.allSatisfy { $0.cursor != nil })
            anchorX = window.frame.maxX - 60
            XCTAssertNil(try handle(.right).cursor)
            XCTAssertNotNil(try handle(.left).cursor)
            XCTAssertEqual(try handle(.bottomRight).cursor, try handle(.bottom).cursor)
            XCTAssertNotEqual(try handle(.bottomLeft).cursor, try handle(.bottom).cursor)
        }
    }

    /// Thick enough to grab, and out of the way of what is near a corner.
    func testWhereTheEdgesCanBeGrabbed() throws {
        try withState { state, _ in
            let popover = TaskPopoverViewController(appState: state, onRequestClose: {})
            let window = show(popover, size: NSSize(width: 320, height: 480))
            defer { window.close() }
            let view = popover.view
            let bounds = view.bounds
            @MainActor func edge(_ x: CGFloat, fromBottom: CGFloat) -> PopoverResizing.Edge? {
                let y = view.isFlipped ? bounds.maxY - fromBottom : fromBottom
                let point = view.convert(NSPoint(x: x, y: y), to: view.superview)
                return (view.hitTest(point) as? PopoverResizeHandle)?.edge
            }
            XCTAssertEqual(edge(7, fromBottom: 200), .left)
            XCTAssertNil(edge(9, fromBottom: 200))
            XCTAssertEqual(edge(bounds.maxX - 4, fromBottom: 200), .right)
            XCTAssertNil(edge(bounds.maxX - 6, fromBottom: 200))
            XCTAssertEqual(edge(160, fromBottom: 7), .bottom)
            XCTAssertNil(edge(160, fromBottom: 9))
            XCTAssertEqual(edge(18, fromBottom: 4), .bottomLeft)
            XCTAssertEqual(edge(4, fromBottom: 18), .bottomLeft)
            XCTAssertNil(edge(12, fromBottom: 12))
            XCTAssertEqual(edge(bounds.maxX - 18, fromBottom: 4), .bottomRight)
            XCTAssertEqual(edge(bounds.maxX - 7, fromBottom: 18), .bottomRight)
            XCTAssertNil(edge(bounds.maxX - 12, fromBottom: 12))
        }
    }

    func testStaysBetweenTheUsualSizeAndTheScreen() {
        let start = start(anchorX: 700)
        XCTAssertEqual(size(.bottomRight, start, dx: -200, dy: 200), minimum)
        XCTAssertEqual(size(.bottomRight, start, dx: 5000, dy: -5000), CGSize(width: 1424, height: 850))
        XCTAssertEqual(
            PopoverResizing.clamped(CGSize(width: 900, height: 900), minimum: minimum, maximum: CGSize(width: 300, height: 700)),
            CGSize(width: 320, height: 700)
        )
    }

    func testDragsNoTallerThanItOpensAgain() {
        var start = start(anchorX: 700)
        // The content's top is a little above where the room for it ends.
        start.screen.size.height = 845
        XCTAssertEqual(size(.bottom, start, dy: -5000).height, 845)
    }

    func testOneAndTwoListsShareTheHeightAndKeepTheirWidths() throws {
        try withState { state, makeState in
            XCTAssertNil(state.popoverSize(sideBySide: false))
            state.setPopoverSize(CGSize(width: 400, height: 600), sideBySide: false)
            // Never dragged with two lists: the usual width, at that height.
            XCTAssertEqual(makeState().popoverSize(sideBySide: true), CGSize(width: 641, height: 600))
            state.setPopoverSize(CGSize(width: 801, height: 500), sideBySide: true)
            XCTAssertEqual(makeState().popoverSize(sideBySide: false), CGSize(width: 400, height: 500))
            XCTAssertEqual(makeState().popoverSize(sideBySide: true), CGSize(width: 801, height: 500))
            // Back at the usual height, one list keeps its width.
            state.setPopoverSize(CGSize(width: 641, height: 480), sideBySide: true)
            XCTAssertNil(makeState().popoverSize(sideBySide: true))
            XCTAssertEqual(makeState().popoverSize(sideBySide: false), CGSize(width: 400, height: 480))
            XCTAssertTrue(makeState().hasCustomPopoverSize)
            state.setPopoverSize(CGSize(width: 320, height: 480), sideBySide: false)
            XCTAssertFalse(state.hasCustomPopoverSize)
            XCTAssertFalse(makeState().hasCustomPopoverSize)
        }
    }

    func testAStoredHeightAlsoCountsForTheLayoutWithNothingStored() throws {
        try withState { state, _ in
            state.setPopoverSize(CGSize(width: 641, height: 604), sideBySide: true)
            state.setPopoverSize(CGSize(width: 320, height: 604), sideBySide: false)
            XCTAssertEqual(state.popoverSize(sideBySide: true), CGSize(width: 641, height: 604))
            state.resetPopoverSizes()
            XCTAssertNil(state.popoverSize(sideBySide: false))
            XCTAssertNil(state.popoverSize(sideBySide: true))
        }
        // As a version that kept a height for each layout could leave it.
        try withState(stored: [Constants.UserDefaults.popoverSizeKey: [400, 604]]) { state, _ in
            XCTAssertEqual(state.popoverSize(sideBySide: true), CGSize(width: 641, height: 604))
            XCTAssertEqual(state.popoverSize(sideBySide: false), CGSize(width: 400, height: 604))
        }
    }

    func testThePopoverOpensAtTheRememberedSizeAndFitsTheScreen() throws {
        try withState { state, _ in
            state.setPopoverSize(CGSize(width: 500, height: 700), sideBySide: false)
            let popover = TaskPopoverViewController(appState: state, onRequestClose: {})
            _ = popover.view
            XCTAssertEqual(popover.preferredContentSize, NSSize(width: 500, height: 700))
            popover.view.layoutSubtreeIfNeeded()
            let pane = try XCTUnwrap(popover.children.first as? TaskListAppKitViewController)
            XCTAssertEqual(pane.view.frame.size, NSSize(width: 500, height: 700))

            popover.resizeSurroundings = { (400, NSRect(x: 0, y: 0, width: 450, height: 600)) }
            popover.fitToScreen()
            XCTAssertEqual(popover.preferredContentSize, NSSize(width: 450, height: 600))
            // Still there for a bigger screen.
            XCTAssertEqual(state.popoverSize(sideBySide: false), CGSize(width: 500, height: 700))
        }
    }

    func testTwoListsShareTheWidth() throws {
        try withState { state, _ in
            state.sideBySideListsEnabled = true
            state.setPopoverSize(CGSize(width: 801, height: 600), sideBySide: true)
            let popover = TaskPopoverViewController(appState: state, onRequestClose: {})
            popover.view.layoutSubtreeIfNeeded()
            let widths = popover.children.map(\.view.frame.width)
            XCTAssertEqual(widths, [400, 400])
        }
    }

    func testDraggingAHandleResizesAndRemembers() throws {
        try withState { state, _ in
            let popover = TaskPopoverViewController(appState: state, onRequestClose: {})
            var resizing: [Bool] = []
            popover.onResizingChanged = { resizing.append($0) }
            let window = NSWindow(
                contentRect: NSRect(x: 300, y: 300, width: 320, height: 480), styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentViewController = popover
            defer { window.close() }
            let bounds = NSRect(x: 0, y: 0, width: 4000, height: 4000)
            popover.resizeSurroundings = { [weak window] in (window?.frame.midX ?? 0, bounds) }
            // The window took the popover's size only now, and moved for it.
            window.layoutIfNeeded()
            window.setFrameOrigin(NSPoint(x: 300, y: 300))
            XCTAssertEqual(window.frame, NSRect(x: 300, y: 300, width: 320, height: 480))
            let handles = popover.view.subviews.compactMap { $0 as? PopoverResizeHandle }
            XCTAssertEqual(handles.count, 5)
            let corner = try XCTUnwrap(handles.first { $0.edge == .bottomRight })
            corner.onBegin(NSPoint(x: 620, y: 300))
            corner.onDrag(NSPoint(x: 660, y: 250))
            XCTAssertNil(state.popoverSize(sideBySide: false))
            corner.onEnd()
            XCTAssertEqual(popover.preferredContentSize, NSSize(width: 400, height: 530))
            XCTAssertEqual(state.popoverSize(sideBySide: false), CGSize(width: 400, height: 530))
            XCTAssertEqual(resizing, [true, false])
        }
    }

    func testResettingWhileOpenBringsTheUsualSizeBack() async throws {
        let (state, tearDown) = try makeState()
        defer { tearDown() }
        state.setPopoverSize(CGSize(width: 500, height: 700), sideBySide: false)
        XCTAssertTrue(state.hasCustomPopoverSize)
        let popover = TaskPopoverViewController(appState: state, onRequestClose: {})
        _ = popover.view
        XCTAssertEqual(popover.preferredContentSize, NSSize(width: 500, height: 700))
        state.resetPopoverSizes()
        for _ in 0..<100 where popover.preferredContentSize.width != 320 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(popover.preferredContentSize, NSSize(width: 320, height: 480))
        XCTAssertFalse(state.hasCustomPopoverSize)
    }

    func testDraggingBackToTheUsualSizeLeavesNothingToReset() throws {
        try withState { state, _ in
            state.setPopoverSize(CGSize(width: 400, height: 480), sideBySide: false)
            let popover = TaskPopoverViewController(appState: state, onRequestClose: {})
            let window = show(popover, size: NSSize(width: 400, height: 480))
            defer { window.close() }
            let side = try XCTUnwrap(popover.view.subviews.compactMap { $0 as? PopoverResizeHandle }.first { $0.edge == .right })
            side.onBegin(NSPoint(x: 700, y: 400))
            side.onDrag(NSPoint(x: 500, y: 400))
            side.onEnd()
            XCTAssertEqual(popover.preferredContentSize, NSSize(width: 320, height: 480))
            XCTAssertFalse(state.hasCustomPopoverSize)
        }
    }

    func testSwitchingLayoutsKeepsEachWidthAndTheHeight() async throws {
        let (state, tearDown) = try makeState()
        defer { tearDown() }
        state.setPopoverSize(CGSize(width: 420, height: 560), sideBySide: false)
        state.setPopoverSize(CGSize(width: 901, height: 640), sideBySide: true)
        let popover = TaskPopoverViewController(appState: state, onRequestClose: {})
        _ = popover.view
        for (isSideBySide, size) in [
            (true, NSSize(width: 901, height: 640)), (false, NSSize(width: 420, height: 640)), (true, NSSize(width: 901, height: 640))
        ] {
            state.sideBySideListsEnabled = isSideBySide
            for _ in 0..<100 where popover.preferredContentSize != size {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(popover.preferredContentSize, size)
        }
    }

    /// The error strip and a question at a bigger size: the total stays the
    /// dragged one, and both span the whole width.
    func testTheStripAndTheQuestionFillABiggerPopover() throws {
        try withState { state, _ in
            state.setPopoverSize(CGSize(width: 520, height: 640), sideBySide: false)
            state.errorMessage = "The request timed out."
            let popover = TaskPopoverViewController(appState: state, onRequestClose: {})
            let window = show(popover, size: NSSize(width: 520, height: 640))
            defer { window.close() }
            _ = state.alerts.present(InAppAlert(
                icon: .warning,
                title: "Delete it?", message: "", buttons: [.cancel]
            )) { _ in }
            window.layoutIfNeeded()
            let list = try XCTUnwrap(popover.children.first?.view)
            XCTAssertEqual(list.frame.width, 520, accuracy: 0.5)
            XCTAssertLessThanOrEqual(list.frame.height, 640 - TaskMenuMetrics.errorStripHeight)
            XCTAssertEqual(popover.view.frame.width, 520, accuracy: 0.5)
            XCTAssertEqual(popover.view.frame.height, 640, accuracy: 1.5)
            let overlay = try XCTUnwrap(popover.view.subviews.compactMap { $0 as? AlertOverlayView }.first)
            XCTAssertEqual(overlay.frame, popover.view.bounds)
            // On top, so no edge can be dragged from under the question.
            XCTAssertTrue(popover.view.subviews.last === overlay)
        }
    }

    func testTheRowsFollowANarrowerList() throws {
        try withState { state, _ in
            state.tasks = [TaskItem(
                id: "a", title: "Water the plants", notes: nil, status: .needsAction,
                due: nil, selfLink: nil, parent: nil, position: nil, updated: nil
            )]
            state.setPopoverSize(CGSize(width: 620, height: 480), sideBySide: false)
            let popover = TaskPopoverViewController(appState: state, onRequestClose: {})
            let window = show(popover, size: NSSize(width: 620, height: 480))
            defer { window.close() }
            let outline = try XCTUnwrap(Self.outline(in: popover.view))
            for width in [620, 400, 320] as [CGFloat] {
                state.setPopoverSize(CGSize(width: width, height: 480), sideBySide: false)
                popover.fitToScreen()
                window.layoutIfNeeded()
                XCTAssertLessThanOrEqual(outline.frame.width, width)
                var rows = 0
                outline.enumerateAvailableRowViews { rowView, _ in
                    guard let cell = rowView.view(atColumn: 0) as? NSView else { return }
                    rows += 1
                    XCTAssertEqual(cell.frame.width, outline.bounds.width, accuracy: 0.5)
                }
                XCTAssertGreaterThan(rows, 0)
            }
        }
    }

    /// The title is cut off, never the date, with and without a flag: a title
    /// far too long, and ones that only just don't fit.
    func testDatesStayWholeInANarrowerList() throws {
        try withState { state, _ in
            let titles = [
                "Compare the quotes for repainting the kitchen and the hallway before the end of the month",
                "Read https://example.com",
                "Compare the quotes"
            ]
            state.tasks = titles.enumerated().flatMap { index, title in
                [nil, TaskDeadline(year: 2031, month: 12, day: 31)].map { deadline in
                    let id = "\(index)\(deadline == nil ? "" : "-flag")"
                    return TaskItem(
                        id: id, title: title, notes: nil, status: .needsAction, due: "2031-12-30T00:00:00.000Z",
                        selfLink: nil, parent: nil, position: id, updated: nil, deadline: deadline
                    )
                }
            }
            state.setPopoverSize(CGSize(width: 620, height: 480), sideBySide: false)
            let popover = TaskPopoverViewController(appState: state, onRequestClose: {})
            let window = show(popover, size: NSSize(width: 620, height: 480))
            defer { window.close() }
            let widths = Array(stride(from: 320, through: 620, by: 20)).map { CGFloat($0) }
            for width in widths + widths.reversed() {
                state.setPopoverSize(CGSize(width: width, height: 480), sideBySide: false)
                popover.fitToScreen()
                window.layoutIfNeeded()
                window.displayIfNeeded()
                let dates = Self.descendants(NSTextField.self, in: popover.view).filter { $0.identifier?.rawValue == "rowDate" }
                XCTAssertEqual(dates.count, state.tasks.count)
                for date in dates {
                    XCTAssertGreaterThanOrEqual(date.frame.width, (date.cell?.cellSize.width ?? 0) - 1, "\(date.stringValue) at \(width)")
                }
            }
        }
    }

    private static func outline(in view: NSView) -> NSOutlineView? {
        (view as? NSOutlineView) ?? view.subviews.lazy.compactMap { outline(in: $0) }.first
    }

    private func show(_ popover: TaskPopoverViewController, size: NSSize) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: 300, y: 300), size: size), styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = popover
        window.layoutIfNeeded()
        return window
    }

    func testTheSignInScreenKeepsItsSize() throws {
        try withState { state, _ in
            state.isSignedIn = false
            state.setPopoverSize(CGSize(width: 500, height: 700), sideBySide: false)
            let popover = TaskPopoverViewController(appState: state, onRequestClose: {})
            _ = popover.view
            XCTAssertEqual(popover.preferredContentSize, NSSize(width: 320, height: 324))
            XCTAssertTrue(popover.view.subviews.compactMap { $0 as? PopoverResizeHandle }.allSatisfy(\.isHidden))
        }
    }

    func testTheEditorsFieldsFollowTheWidth() throws {
        try withState { state, _ in
            let task = TaskItem(
                id: "a", title: "Water the plants", notes: "Both rooms", status: .needsAction,
                due: nil, selfLink: nil, parent: nil, position: nil, updated: nil
            )
            state.tasks = [task]
            state.setPopoverSize(CGSize(width: 520, height: 600), sideBySide: false)
            let popover = TaskPopoverViewController(appState: state, onRequestClose: {})
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 520, height: 600), styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentViewController = popover
            defer { window.close() }
            let pane = try XCTUnwrap(popover.children.first as? TaskListAppKitViewController)
            pane.presentTaskDetail(for: task)
            let editor = try XCTUnwrap(pane.detailController)
            window.layoutIfNeeded()
            XCTAssertEqual(editor.view.frame.width, 520, accuracy: 0.5)
            let circle = try XCTUnwrap(editor.doneCircle)
            XCTAssertEqual(editor.titleField.frame.maxX - circle.frame.minX, 520 - 24, accuracy: 0.5)
            let notes = try XCTUnwrap(editor.notesTextView.enclosingScrollView)
            XCTAssertEqual(notes.frame.width, 520 - 24, accuracy: 0.5)
            XCTAssertEqual(editor.notesTextView.frame.width, notes.contentSize.width, accuracy: 0.5)
            let subtasks = try XCTUnwrap(editor.subtaskListStack.enclosingScrollView)
            XCTAssertEqual(subtasks.frame.width, 520 - 24, accuracy: 0.5)

            // Wider in one step, as at the end of a drag.
            state.setPopoverSize(CGSize(width: 620, height: 600), sideBySide: false)
            popover.fitToScreen()
            window.layoutIfNeeded()
            XCTAssertEqual(subtasks.frame.width, 620 - 24, accuracy: 0.5)
            XCTAssertEqual(editor.subtaskListStack.frame.width, subtasks.contentSize.width, accuracy: 0.5)
            XCTAssertEqual(editor.notesTextView.frame.width, notes.contentSize.width, accuracy: 0.5)
        }
    }

    /// Both lists keep their add field and their open editor, the second one
    /// also while it is hidden.
    func testSwitchingBetweenOneAndTwoListsKeepsWhatIsTyped() async throws {
        let (state, tearDown) = try await makeDemoState()
        defer { tearDown() }
        let popover = TaskPopoverViewController(appState: state, onRequestClose: {})
        let window = show(popover, size: NSSize(width: 320, height: 480))
        defer { window.close() }
        window.orderFront(nil)
        await settle()
        let first = try XCTUnwrap(popover.children.first as? TaskListAppKitViewController)
        // Still being typed as the layout changes.
        let field = try addField(of: first)
        XCTAssertTrue(window.makeFirstResponder(field))
        let typing = try XCTUnwrap(field.currentEditor() as? NSTextView)
        typing.insertText("Buy milk", replacementRange: typing.selectedRange())

        state.sideBySideListsEnabled = true
        await settle()
        XCTAssertEqual(popover.children.count, 2)
        XCTAssertTrue(popover.children.first === first)
        XCTAssertEqual(try addField(of: first).stringValue, "Buy milk")
        XCTAssertEqual(try addField(of: first).currentEditor()?.selectedRange, NSRange(location: 8, length: 0), "typing goes on")
        let second = try XCTUnwrap(popover.children.last as? TaskListAppKitViewController)
        second.prefersReducedMotion = { true }
        try addField(of: second).stringValue = "Call Sam"
        second.presentTaskDetail(for: try XCTUnwrap(state.secondaryPane.tasks.first))
        let editor = try XCTUnwrap(second.detailController)
        editor.titleField.stringValue = "Half typed"

        state.sideBySideListsEnabled = false
        await settle()
        XCTAssertEqual(popover.children.count, 1)
        XCTAssertTrue(popover.children.first === first)
        XCTAssertEqual(first.view.frame.size.width, 320, accuracy: 0.5)
        XCTAssertEqual(try addField(of: first).stringValue, "Buy milk")

        state.sideBySideListsEnabled = true
        await settle()
        XCTAssertTrue(popover.children.last === second)
        XCTAssertEqual(try addField(of: second).stringValue, "Call Sam")
        XCTAssertTrue(second.detailController === editor)
        XCTAssertEqual(editor.titleField.stringValue, "Half typed")
        XCTAssertEqual(first.view.frame.width, second.view.frame.width, accuracy: 0.5)
        XCTAssertEqual(first.view.frame.height, second.view.frame.height, accuracy: 0.5)
    }

    func testLeavingDemoModeKeepsNoList() async throws {
        let (state, tearDown) = try await makeDemoState()
        defer { tearDown() }
        let popover = TaskPopoverViewController(appState: state, onRequestClose: {})
        let window = show(popover, size: NSSize(width: 320, height: 480))
        defer { window.close() }
        let first = try XCTUnwrap(popover.children.first)
        state.exitDemoMode()
        await settle()
        XCTAssertTrue(popover.children.isEmpty)
        state.enterDemoMode()
        for _ in 0..<100 where popover.children.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(try XCTUnwrap(popover.children.first) === first)
    }

    /// Opened again with a task open, the keyboard is back in its editor.
    func testReopeningWithATaskOpenPutsTheKeyboardBackInIt() async throws {
        let (state, tearDown) = try await makeDemoState()
        defer { tearDown() }
        let popover = TaskPopoverViewController(appState: state, onRequestClose: {})
        let window = show(popover, size: NSSize(width: 320, height: 480))
        defer { window.close() }
        window.orderFront(nil)
        await settle()
        func reopen() async {
            window.orderOut(nil)
            window.contentViewController = nil
            await settle()
            window.contentViewController = popover
            window.orderFront(nil)
            await settle()
        }
        let list = try XCTUnwrap(popover.children.first as? TaskListAppKitViewController)
        list.prefersReducedMotion = { true }
        let task = try XCTUnwrap(state.tasks.first { $0.notes?.isEmpty == false && $0.parent == nil && !$0.isCompleted })
        list.presentTaskDetail(for: task)
        let editor = try XCTUnwrap(list.detailController)
        editor.setNotesMode(.edit, focus: true)
        editor.notesTextView.setSelectedRange(NSRange(location: 3, length: 2))
        await reopen()
        XCTAssertTrue(window.firstResponder === editor.notesTextView)
        XCTAssertEqual(editor.notesTextView.selectedRange(), NSRange(location: 3, length: 2))

        XCTAssertTrue(window.makeFirstResponder(editor.titleField))
        editor.titleField.currentEditor()?.selectedRange = NSRange(location: 2, length: 0)
        await reopen()
        XCTAssertEqual(editor.titleField.currentEditor()?.selectedRange, NSRange(location: 2, length: 0))

        // No field had it: the editor itself, so Escape goes back.
        window.makeFirstResponder(nil)
        await reopen()
        XCTAssertTrue(window.firstResponder === editor.view)

        // On the list it is the add field, as before.
        editor.cancelOperation(nil)
        XCTAssertNil(list.detailController)
        await reopen()
        XCTAssertNotNil(try addField(of: list).currentEditor())
    }

    private func addField(of list: TaskListAppKitViewController) throws -> NSTextField {
        let add = try XCTUnwrap(Self.descendants(TaskQuickAddView.self, in: list.view).first)
        return try XCTUnwrap(Self.descendants(TaskMenuTextField.self, in: add).first)
    }

    private static func descendants<View: NSView>(_ type: View.Type, in view: NSView) -> [View] {
        [view as? View].compactMap { $0 } + view.subviews.flatMap { descendants(type, in: $0) }
    }

    private func settle() async {
        for _ in 0..<50 {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    /// Demo mode's lists and tasks, over defaults of its own.
    private func makeDemoState() async throws -> (AppState, tearDown: () -> Void) {
        let (state, tearDown) = try makeState()
        state.isSignedIn = false
        state.taskLists = []
        state.selectedListId = nil
        state.enterDemoMode()
        for _ in 0..<100 where state.tasks.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(state.tasks.isEmpty)
        return (state, tearDown)
    }

    /// Signed in with one empty list, over defaults of its own.
    private func withState(stored: [String: [Double]] = [:], _ body: (AppState, () -> AppState) throws -> Void) throws {
        let (state, remake, tearDown) = try makeStates(stored: stored)
        defer { tearDown() }
        try body(state, remake)
    }

    private func makeState() throws -> (AppState, tearDown: () -> Void) {
        let (state, _, tearDown) = try makeStates()
        return (state, tearDown)
    }

    private func makeStates(stored: [String: [Double]] = [:]) throws -> (AppState, remake: () -> AppState, tearDown: () -> Void) {
        let suiteName = "dev.crazytan.TaskMenu.tests.popoverSize.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        stored.forEach { defaults.set($1, forKey: $0) }
        func makeState() -> AppState {
            let state = AppState(
                authService: GoogleAuthService(keychain: InMemoryKeychainService()),
                // Google's own API, without tokens, would sign out on a refresh.
                api: DemoTasksAPI(),
                userDefaults: defaults,
                dueDateNotificationService: TestDueDateNotificationService()
            )
            state.isSignedIn = true
            state.hasCompletedInitialTaskLoad = true
            state.taskLists = [TaskList(id: "one", title: "One", selfLink: nil, updated: nil)]
            state.selectedListId = "one"
            return state
        }
        return (makeState(), makeState, { defaults.removePersistentDomain(forName: suiteName) })
    }
}
