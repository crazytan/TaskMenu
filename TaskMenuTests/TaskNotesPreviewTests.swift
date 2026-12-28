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

    /// Layout-helper arithmetic only: the list shows at most one preview
    /// line today, so two lines is never rendered; this pins the formula
    /// `rowHeight(previewLines:)` would apply if that changed.
    func testRowHeightHelperAddsOneLineHeightPerPreviewLine() {
        let one = TaskRowNotesPreviewLayout.rowHeight(previewLines: 1)
        let two = TaskRowNotesPreviewLayout.rowHeight(previewLines: 2)
        XCTAssertGreaterThan(one, 34)
        XCTAssertEqual(two - one, TaskRowNotesPreviewLayout.lineHeight, accuracy: 0.001)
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

    private func makeHostedContentView() -> TaskListContentView {
        let content = TaskListContentView()
        let host = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        host.contentView?.addSubview(content)
        content.frame = NSRect(x: 0, y: 0, width: 360, height: 400)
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
