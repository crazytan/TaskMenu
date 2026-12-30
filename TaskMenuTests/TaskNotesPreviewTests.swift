import AppKit
import XCTest
@testable import TaskMenu

/// The grey notes preview under a task's title: the preview text, how many
/// lines a row gives it, the row height that follows, the Settings switch
/// that turns it off, and the rendered list rows.
@MainActor
final class TaskNotesPreviewTests: XCTestCase {
    private var userDefaults: UserDefaults!
    private var suiteName: String!

    override func setUp() async throws {
        suiteName = "dev.crazytan.TaskMenu.tests.notespreview.\(UUID().uuidString)"
        userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        userDefaults.removePersistentDomain(forName: suiteName)
    }

    override func tearDown() async throws {
        userDefaults.removePersistentDomain(forName: suiteName)
        userDefaults = nil
        suiteName = nil
    }

    // MARK: - Preview text

    func testPreviewCollapsesLineBreaksAndRunsOfSpaces() {
        let task = makeTask(id: "1", notes: "  Window seat.\n\nCheck the   bag\tallowance\r\nbefore paying.  ")
        XCTAssertEqual(taskNotesPreview(for: task), "Window seat. Check the bag allowance before paying.")
    }

    func testPreviewIsNilWithoutNotes() {
        XCTAssertNil(taskNotesPreview(for: makeTask(id: "1", notes: nil)))
        XCTAssertNil(taskNotesPreview(for: makeTask(id: "2", notes: " \n\t ")))
    }

    /// Notes can run to kilobytes; the preview keeps only a bounded prefix,
    /// collapsed the same way, instead of splitting the whole string.
    func testLongNotesGiveABoundedPreviewOfTheFirstWords() throws {
        let filler = String(repeating: "lorem ipsum\n\n dolor   sit amet ", count: 300)
        let notes = "Pack the passport and\ncharger. " + filler + "END-MARKER"
        XCTAssertGreaterThan(notes.utf8.count, 8_000)

        let preview = try XCTUnwrap(taskNotesPreview(for: makeTask(id: "1", notes: notes)))

        XCTAssertTrue(preview.hasPrefix("Pack the passport and charger. lorem ipsum dolor sit amet lorem"))
        XCTAssertLessThanOrEqual(preview.count, taskNotesPreviewCharacterLimit)
        XCTAssertGreaterThanOrEqual(preview.count, taskNotesPreviewCharacterLimit - 1)
        XCTAssertFalse(preview.hasSuffix(" "))
        XCTAssertFalse(preview.contains("END-MARKER"))
        XCTAssertFalse(preview.contains("\n"))
        XCTAssertFalse(preview.contains("  "))
    }

    func testPreviewLimitNeverEndsOnAnAddedSpace() {
        let task = makeTask(id: "1", notes: "abc   def")
        XCTAssertEqual(taskNotesPreview(for: task, limit: 3), "abc")
        XCTAssertEqual(taskNotesPreview(for: task, limit: 4), "abc")
        XCTAssertEqual(taskNotesPreview(for: task, limit: 5), "abc d")
    }

    // MARK: - Lines and row height

    func testLineCountFollowsNotesAndMaximum() {
        let withNotes = makeTask(id: "1", notes: "Bring the form")
        let withoutNotes = makeTask(id: "2", notes: nil)

        XCTAssertEqual(TaskRowNotesPreviewLayout.lineCount(for: withNotes, maxLines: 1), 1)
        XCTAssertEqual(TaskRowNotesPreviewLayout.lineCount(for: withNotes, maxLines: 0), 0)
        XCTAssertEqual(TaskRowNotesPreviewLayout.lineCount(for: withoutNotes, maxLines: 1), 0)
    }

    func testCompletedTasksKeepTheirPreview() {
        let done = makeTask(id: "1", notes: "Receipt in the drawer", status: .completed)
        XCTAssertEqual(TaskRowNotesPreviewLayout.lineCount(for: done, maxLines: 1), 1)
    }

    func testRowWithoutPreviewKeepsTodaysHeight() {
        XCTAssertEqual(TaskRowNotesPreviewLayout.rowHeight(previewLines: 0), 34)
    }

    func testRowHeightHelperAddsOneLineHeightPerPreviewLine() {
        let one = TaskRowNotesPreviewLayout.rowHeight(previewLines: 1)
        let two = TaskRowNotesPreviewLayout.rowHeight(previewLines: 2)
        XCTAssertGreaterThan(one, 34)
        XCTAssertEqual(two - one, TaskRowNotesPreviewLayout.lineHeight, accuracy: 0.001)
    }

    func testWiderListsAllowMoreLines() {
        let limits: [(CGFloat, Int)] = [(0, 1), (320, 1), (399, 1), (400, 2), (559, 2), (560, 3), (2000, 3)]
        for (width, lines) in limits {
            XCTAssertEqual(TaskRowNotesPreviewLayout.maxLines(listWidth: width), lines, "\(width)")
        }
    }

    // MARK: - Lines and list width

    func testRowsTakeOnlyTheLinesTheirNotesNeed() throws {
        let state = makeState()
        state.tasks = [
            makeTask(id: "long", notes: longNotes, position: "1"),
            makeTask(id: "short", notes: "Bring the form", position: "2"),
            makeTask(id: "none", notes: nil, position: "3")
        ]
        let content = makeHostedContentView(width: 580)
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        let outline = try XCTUnwrap(findOutlineView(in: content))

        XCTAssertEqual(rowHeights(outline), [3, 1, 0].map { TaskRowNotesPreviewLayout.rowHeight(previewLines: $0) })
    }

    func testRowsFollowTheListsWidth() throws {
        let state = makeState()
        state.tasks = [makeTask(id: "long", notes: longNotes, position: "1")]
        let content = makeHostedContentView(width: 320)
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        let outline = try XCTUnwrap(findOutlineView(in: content))

        for (width, lines) in [(320, 1), (440, 2), (580, 3), (440, 2), (320, 1)] as [(CGFloat, Int)] {
            resize(content, width: width)
            XCTAssertEqual(rowHeights(outline), [TaskRowNotesPreviewLayout.rowHeight(previewLines: lines)], "\(width)")
            let cell = try XCTUnwrap(outline.view(atColumn: 0, row: 0, makeIfNecessary: true))
            let label = try XCTUnwrap(notesLabel(in: cell))
            XCTAssertEqual(label.maximumNumberOfLines, lines, "\(width)")
            cell.layoutSubtreeIfNeeded()
            XCTAssertTrue(cell.bounds.contains(label.frame), "the notes leave the row at \(width)")
        }
    }

    /// The count of lines matches what the label really needs.
    func testMeasuredLinesMatchTheLabel() throws {
        let words = "Photos from the pharmacy, the **old passport** and the form printed on both sides, then ask who signs it."
            .split(separator: " ")
        let state = makeState()
        state.tasks = (1...words.count).map { count in
            makeTask(id: "\(count)", notes: words.prefix(count).joined(separator: " "), position: String(format: "%03d", count))
        }
        let content = makeHostedContentView(width: 560, height: 2000)
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        for scale in [1, 1.5] {
            state.setTextSize(scale)
            content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
            content.layoutSubtreeIfNeeded()
            let outline = try XCTUnwrap(findOutlineView(in: content))
            for row in 0..<outline.numberOfRows {
                let cell = try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: true))
                cell.layoutSubtreeIfNeeded()
                let label = try XCTUnwrap(notesLabel(in: cell))
                let shown = label.maximumNumberOfLines
                label.maximumNumberOfLines = 0
                let needed = try XCTUnwrap(label.cell).cellSize(
                    forBounds: NSRect(x: 0, y: 0, width: label.frame.width, height: 10_000)
                ).height
                let lineHeight = TaskRowNotesPreviewLayout.lineHeight * scale
                XCTAssertEqual(shown, min(Int((needed / lineHeight).rounded()), 3), "row \(row) at \(scale)")
            }
        }
    }

    /// Measured notes are kept between renders, but not across these changes.
    func testTurningMarkdownOffOrResizingTextMeasuresAgain() throws {
        let state = makeState()
        state.tasks = (1...30).map { count in
            makeTask(
                id: "\(count)",
                notes: String(repeating: "**bold** _word_ ", count: count),
                position: String(format: "%03d", count)
            )
        }
        let content = makeHostedContentView(width: 580)
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        let outline = try XCTUnwrap(findOutlineView(in: content))
        let changes: [(AppState) -> Void] = [{ $0.markdownNotesEnabled = false }, { $0.setTextSize(1.5) }]
        for change in changes {
            let before = rowHeights(outline)
            change(state)
            content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
            content.layoutSubtreeIfNeeded()

            let fresh = makeHostedContentView(width: 580)
            fresh.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
            XCTAssertEqual(rowHeights(outline), rowHeights(try XCTUnwrap(findOutlineView(in: fresh))))
            XCTAssertNotEqual(rowHeights(outline), before)
        }
    }

    func testAWideListShowsMoreThanTheOneLineLimit() throws {
        let state = makeState()
        state.tasks = [makeTask(id: "long", notes: String(repeating: "word ", count: 300), position: "1")]
        let content = makeHostedContentView(width: 1600)
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        let outline = try XCTUnwrap(findOutlineView(in: content))
        let cell = try XCTUnwrap(outline.view(atColumn: 0, row: 0, makeIfNecessary: true))

        XCTAssertGreaterThan(try XCTUnwrap(notesLabel(in: cell)).stringValue.count, taskNotesPreviewCharacterLimit)
    }

    func testResizingKeepsAnOpenSubtaskField() throws {
        let state = makeState()
        state.tasks = [makeTask(id: "long", notes: longNotes, position: "1")]
        let content = makeHostedContentView(width: 320)
        content.render(
            appState: state,
            showCompleted: false,
            expandedCompletedSubtaskParentIDs: [],
            addingSubtaskParentID: "long"
        )
        let outline = try XCTUnwrap(findOutlineView(in: content))
        let composer = try XCTUnwrap(outline.view(atColumn: 0, row: 1, makeIfNecessary: true))
        let field = try XCTUnwrap(editableField(in: composer))
        field.stringValue = "Half a subt"

        resize(content, width: 580)

        XCTAssertTrue(outline.view(atColumn: 0, row: 1, makeIfNecessary: true) === composer)
        XCTAssertEqual(field.stringValue, "Half a subt")
        XCTAssertEqual(outline.rect(ofRow: 0).height, TaskRowNotesPreviewLayout.rowHeight(previewLines: 3))
    }

    func testResizingAScrolledListKeepsItsTopRow() throws {
        let state = makeState()
        state.tasks = (0..<40).map {
            makeTask(id: "\($0)", notes: longNotes, position: String(format: "%03d", $0))
        }
        let content = makeHostedContentView(width: 320)
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        let outline = try XCTUnwrap(findOutlineView(in: content))
        content.restoreScrollOffset(NSPoint(x: 0, y: outline.rect(ofRow: 15).minY + 5))

        resize(content, width: 580)

        XCTAssertEqual(outline.rows(in: outline.visibleRect).location, 15)
        XCTAssertEqual(outline.visibleRect.minY - outline.rect(ofRow: 15).minY, 5, accuracy: 1)
    }

    func testNarrowingAListScrolledToItsEndLeavesNoGap() throws {
        // Three and two lines down to one, and three down to two.
        for (wide, narrow) in [(580, 320), (580, 440), (440, 320)] as [(CGFloat, CGFloat)] {
            // The short list is barely taller than the view when wide, so its
            // first row is still the top one at the end.
            for count in [40, 6, 5, 4] {
                let state = makeState()
                state.tasks = (0..<count).map {
                    makeTask(id: "\($0)", notes: longNotes, position: String(format: "%03d", $0))
                }
                let content = makeHostedContentView(width: wide)
                content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
                let outline = try XCTUnwrap(findOutlineView(in: content))
                let clipView = try XCTUnwrap(outline.enclosingScrollView?.contentView)
                outline.scrollRowToVisible(count - 1)

                resize(content, width: narrow)

                let end = max(0, outline.frame.maxY - clipView.bounds.height)
                XCTAssertLessThanOrEqual(
                    content.scrollOffset.y, end + 1,
                    "\(count) tasks, \(wide) to \(narrow) pt: empty space under the last task"
                )
                XCTAssertEqual(
                    outline.frame.maxY,
                    max(clipView.bounds.height, outline.rect(ofRow: count - 1).maxY),
                    accuracy: 20,
                    "the list's height follows its rows"
                )
            }
        }
    }

    // MARK: - Setting

    func testSettingDefaultsOnAndPersists() {
        let state = makeState()
        XCTAssertTrue(state.notesPreviewEnabled)

        state.notesPreviewEnabled = false
        XCTAssertFalse(makeState().notesPreviewEnabled)

        state.notesPreviewEnabled = true
        XCTAssertTrue(makeState().notesPreviewEnabled)
    }

    func testSettingsSwitchFollowsAndDrivesTheSetting() async throws {
        let state = makeState()
        let controller = SettingsWindowController(appState: state)
        defer { controller.window?.close() }
        let contentViewController = try XCTUnwrap(controller.window?.contentViewController)
        contentViewController.loadViewIfNeeded()
        controller.select(.tasks)

        let toggle = try XCTUnwrap(notesSwitch(in: contentViewController.view))
        XCTAssertEqual(toggle.state, .on)

        toggle.state = .off
        XCTAssertTrue(toggle.sendAction(toggle.action, to: toggle.target))
        XCTAssertFalse(state.notesPreviewEnabled)

        state.notesPreviewEnabled = true
        // Settings re-renders on the observation callback; wait for the
        // rebuilt switch rather than for a fixed number of yields.
        await waitUntil("the Settings switch turns back on") {
            self.notesSwitch(in: contentViewController.view)?.state == .on
        }
    }

    // MARK: - Rendered rows

    func testRowsShowPreviewOnlyForTasksWithNotes() throws {
        let state = makeState()
        state.tasks = [
            makeTask(id: "a", title: "Renew passport", notes: "Bring the\nold passport", position: "1"),
            makeTask(id: "b", title: "Call the plumber", notes: nil, position: "2")
        ]
        let content = makeHostedContentView()
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        let outline = try XCTUnwrap(findOutlineView(in: content))

        XCTAssertEqual(outline.rect(ofRow: 0).height, TaskRowNotesPreviewLayout.rowHeight(previewLines: 1))
        XCTAssertEqual(outline.rect(ofRow: 1).height, 34)

        let withNotes = try XCTUnwrap(outline.view(atColumn: 0, row: 0, makeIfNecessary: true))
        XCTAssertTrue(labelTexts(in: withNotes).contains("Bring the old passport"))
        let withoutNotes = try XCTUnwrap(outline.view(atColumn: 0, row: 1, makeIfNecessary: true))
        XCTAssertEqual(labelTexts(in: withoutNotes), ["Call the plumber"])
    }

    func testTurningTheSettingOffHidesPreviewsAndShrinksRows() throws {
        let state = makeState()
        state.tasks = [makeTask(id: "a", title: "Renew passport", notes: "Bring the form", position: "1")]
        let content = makeHostedContentView()
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])

        state.notesPreviewEnabled = false
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        let outline = try XCTUnwrap(findOutlineView(in: content))

        XCTAssertEqual(outline.rect(ofRow: 0).height, 34)
        let cell = try XCTUnwrap(outline.view(atColumn: 0, row: 0, makeIfNecessary: true))
        XCTAssertFalse(labelTexts(in: cell).contains("Bring the form"))
    }

    func testEditingNotesUpdatesTheKeptRow() throws {
        let state = makeState()
        state.tasks = [makeTask(id: "a", title: "Renew passport", notes: nil, position: "1")]
        let content = makeHostedContentView()
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        let outline = try XCTUnwrap(findOutlineView(in: content))
        XCTAssertEqual(outline.rect(ofRow: 0).height, 34)

        // The second render takes the animated diff path, as a real edit does.
        state.tasks = [makeTask(id: "a", title: "Renew passport", notes: "Photos first", position: "1")]
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])

        XCTAssertEqual(outline.rect(ofRow: 0).height, TaskRowNotesPreviewLayout.rowHeight(previewLines: 1))
        let cell = try XCTUnwrap(outline.view(atColumn: 0, row: 0, makeIfNecessary: true))
        XCTAssertTrue(labelTexts(in: cell).contains("Photos first"))
    }

    /// The tooltip shows the notes with their line breaks, so an edit that
    /// only changes line breaks (same collapsed preview) still updates it.
    func testEditingOnlyLineBreaksUpdatesThePreviewTooltip() throws {
        let state = makeState()
        state.tasks = [makeTask(id: "a", title: "Renew passport", notes: "Photos\nForm", position: "1")]
        let content = makeHostedContentView()
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        let outline = try XCTUnwrap(findOutlineView(in: content))
        let before = try XCTUnwrap(outline.view(atColumn: 0, row: 0, makeIfNecessary: true))
        XCTAssertEqual(previewLabel(in: before, text: "Photos Form")?.toolTip, "Photos\nForm")

        // Same collapsed preview, different line breaks; the second render
        // takes the animated diff path, as a real edit does.
        state.tasks = [makeTask(id: "a", title: "Renew passport", notes: "Photos\n\nForm", position: "1")]
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])

        let after = try XCTUnwrap(outline.view(atColumn: 0, row: 0, makeIfNecessary: true))
        XCTAssertEqual(previewLabel(in: after, text: "Photos Form")?.toolTip, "Photos\n\nForm")
    }

    private func previewLabel(in view: NSView, text: String) -> NSTextField? {
        if let field = view as? NSTextField, field.stringValue == text { return field }
        for subview in view.subviews {
            if let found = previewLabel(in: subview, text: text) { return found }
        }
        return nil
    }

    // MARK: - Helpers

    /// Polls `condition` on the main actor until it holds, failing the test
    /// if it still does not after `timeout`.
    private func waitUntil(
        _ description: String,
        timeout: Duration = .seconds(2),
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) async {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out waiting until \(description)", file: file, line: line)
                return
            }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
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
        title: String = "Task",
        notes: String?,
        status: TaskItem.TaskStatus = .needsAction,
        position: String? = nil
    ) -> TaskItem {
        TaskItem(
            id: id,
            title: title,
            notes: notes,
            status: status,
            due: nil,
            selfLink: nil,
            parent: nil,
            position: position,
            updated: nil
        )
    }

    private let longNotes = String(
        repeating: "Photos from the pharmacy, the old passport and the form printed on both sides. ",
        count: 8
    )

    private func resize(_ content: TaskListContentView, width: CGFloat) {
        content.window?.setContentSize(NSSize(width: width, height: content.frame.height))
        content.frame = NSRect(x: 0, y: 0, width: width, height: content.frame.height)
        // Twice: the first pass can change the rows' width.
        content.layoutSubtreeIfNeeded()
        content.layoutSubtreeIfNeeded()
    }

    private func rowHeights(_ outline: NSOutlineView) -> [CGFloat] {
        (0..<outline.numberOfRows).map { outline.rect(ofRow: $0).height }
    }

    private func notesLabel(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.accessibilityLabel()?.hasPrefix("Notes: ") == true { return field }
        for subview in view.subviews {
            if let found = notesLabel(in: subview) { return found }
        }
        return nil
    }

    private func editableField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        for subview in view.subviews {
            if let found = editableField(in: subview) { return found }
        }
        return nil
    }

    private func makeHostedContentView(width: CGFloat = 360, height: CGFloat = 400) -> TaskListContentView {
        let content = TaskListContentView()
        // Placed by frame here, not by the popover's constraints.
        content.translatesAutoresizingMaskIntoConstraints = true
        let host = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        host.contentView?.addSubview(content)
        content.frame = NSRect(x: 0, y: 0, width: width, height: height)
        content.layoutSubtreeIfNeeded()
        return content
    }

    private func findOutlineView(in view: NSView) -> NSOutlineView? {
        if let outline = view as? NSOutlineView { return outline }
        for subview in view.subviews {
            if let found = findOutlineView(in: subview) { return found }
        }
        return nil
    }

    private func labelTexts(in view: NSView) -> [String] {
        var found: [String] = []
        if let label = view as? NSTextField, !label.isEditable, !label.stringValue.isEmpty {
            found.append(label.stringValue)
        }
        for subview in view.subviews {
            found.append(contentsOf: labelTexts(in: subview))
        }
        return found
    }

    private func notesSwitch(in view: NSView) -> NSSwitch? {
        if let toggle = view as? NSSwitch, toggle.accessibilityLabel() == "Show notes in the task list" {
            return toggle
        }
        for subview in view.subviews {
            if let found = notesSwitch(in: subview) { return found }
        }
        return nil
    }
}
