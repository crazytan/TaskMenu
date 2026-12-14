import AppKit
import XCTest
@testable import TaskMenu

/// Clickable links in task titles (task list) and notes (task editor).
final class TaskLinkTests: XCTestCase {
    private func makeTask(id: String, title: String, notes: String? = nil, status: TaskItem.TaskStatus = .needsAction) -> TaskItem {
        TaskItem(
            id: id,
            title: title,
            notes: notes,
            status: status,
            due: nil,
            selfLink: nil,
            parent: nil,
            position: nil,
            updated: nil
        )
    }

    @MainActor
    private func makeIsolatedAppState() -> AppState {
        let suiteName = "dev.crazytan.TaskMenu.tests.tasklinks.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName) ?? .standard
        userDefaults.removePersistentDomain(forName: suiteName)
        return AppState(userDefaults: userDefaults)
    }

    // MARK: - Detection

    func testDetectsHTTPAndHTTPSLinksWithTheirRanges() throws {
        let text = "Read https://example.com/docs?x=1 and http://example.org"
        let links = taskTextLinks(in: text)

        XCTAssertEqual(links.map(\.url.absoluteString), ["https://example.com/docs?x=1", "http://example.org"])
        let first = try XCTUnwrap(links.first)
        XCTAssertEqual((text as NSString).substring(with: first.range), "https://example.com/docs?x=1")
    }

    func testTrailingPunctuationStaysOutOfTheLink() {
        let links = taskTextLinks(in: "See the plan (https://example.com/plan).")
        XCTAssertEqual(links.map(\.url.absoluteString), ["https://example.com/plan"])
    }

    func testWWWAddressBecomesAnHTTPLink() {
        let links = taskTextLinks(in: "Check www.example.com today")
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links.first?.url.host, "www.example.com")
        XCTAssertEqual(links.first?.url.scheme, "http")
    }

    func testEmailAddressBecomesAMailtoLink() {
        let links = taskTextLinks(in: "Ask support@example.com")
        XCTAssertEqual(links.map(\.url.absoluteString), ["mailto:support@example.com"])
    }

    /// File names and bare domains look like links to `NSDataDetector`, but in a
    /// task title they are usually just words.
    func testBareDomainsAndFileNamesAreNotLinks() {
        XCTAssertTrue(taskTextLinks(in: "Update README.md and notes.txt").isEmpty)
        XCTAssertTrue(taskTextLinks(in: "Renew example.com").isEmpty)
    }

    func testOtherSchemesAndPlainTextAreNotLinks() {
        XCTAssertTrue(taskTextLinks(in: "Upload to ftp://files.example.com").isEmpty)
        XCTAssertTrue(taskTextLinks(in: "Buy milk").isEmpty)
        XCTAssertTrue(taskTextLinks(in: "").isEmpty)
    }

    func testRangesAreUTF16OffsetsAfterEmoji() throws {
        let text = "🎉 Party https://example.com"
        let link = try XCTUnwrap(taskTextLinks(in: text).first)
        XCTAssertEqual((text as NSString).substring(with: link.range), "https://example.com")
    }

    // MARK: - Task-list title

    @MainActor
    func testTitleMarksOnlyTheLinkTextAndKeepsTheStringUnchanged() throws {
        let title = "Read https://example.com now"
        let attributed = TaskLinkText.attributedTitle(
            title,
            font: .systemFont(ofSize: 13),
            color: .labelColor,
            isCompleted: false
        )
        XCTAssertEqual(attributed.string, title)

        let linkStart = (title as NSString).range(of: "https://example.com").location
        XCTAssertEqual(
            attributed.attribute(.taskLinkURL, at: linkStart, effectiveRange: nil) as? URL,
            URL(string: "https://example.com")
        )
        XCTAssertEqual(attributed.attribute(.foregroundColor, at: linkStart, effectiveRange: nil) as? NSColor, .linkColor)
        XCTAssertNotNil(attributed.attribute(.underlineStyle, at: linkStart, effectiveRange: nil))
        XCTAssertNil(attributed.attribute(.taskLinkURL, at: 0, effectiveRange: nil), "\"Read\" is not part of the link")
        XCTAssertEqual(attributed.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, .labelColor)
    }

    @MainActor
    func testCompletedTitleKeepsStrikethroughAcrossTheLink() throws {
        let title = "Done https://example.com"
        let attributed = TaskLinkText.attributedTitle(
            title,
            font: .systemFont(ofSize: 13),
            color: .tertiaryLabelColor,
            isCompleted: true
        )
        let linkStart = (title as NSString).range(of: "https://").location
        XCTAssertNotNil(attributed.attribute(.strikethroughStyle, at: 0, effectiveRange: nil))
        XCTAssertNotNil(attributed.attribute(.strikethroughStyle, at: linkStart, effectiveRange: nil))
        XCTAssertNotNil(attributed.attribute(.taskLinkURL, at: linkStart, effectiveRange: nil))
    }

    /// Clicking the link part of a row's title opens the link and does not open
    /// the task; the rest of the row still belongs to the row.
    @MainActor
    func testClickOnTitleLinkOpensLinkInsteadOfTask() throws {
        let state = makeIsolatedAppState()
        state.tasks = [makeTask(id: "1", title: "Docs https://example.com/a")]

        let content = TaskListContentView()
        let host = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        host.contentView?.addSubview(content)
        content.frame = NSRect(x: 0, y: 0, width: 360, height: 400)

        var openedURLs: [URL] = []
        var openedTaskIDs: [String] = []
        content.onOpenLink = { openedURLs.append($0) }
        content.onOpenTask = { openedTaskIDs.append($0.id) }
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        host.contentView?.layoutSubtreeIfNeeded()

        let outline = try XCTUnwrap(findView(ofType: NSOutlineView.self, in: content))
        let cell = try XCTUnwrap(outline.view(atColumn: 0, row: 0, makeIfNecessary: true))
        cell.layoutSubtreeIfNeeded()
        let label = try XCTUnwrap(findView(ofType: TaskTitleLinkLabel.self, in: cell))

        let region = try XCTUnwrap(label.linkRegions().first, "the title's link should have a clickable area")
        XCTAssertEqual(region.url, URL(string: "https://example.com/a"))
        XCTAssertNil(label.linkURL(at: NSPoint(x: label.bounds.minX + 4, y: label.bounds.midY)), "\"Docs\" is not a link")

        let linkPoint = label.convert(NSPoint(x: region.rect.midX, y: region.rect.midY), to: nil)
        let click = try XCTUnwrap(NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: linkPoint,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: host.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ))
        outline.mouseDown(with: click)

        XCTAssertEqual(openedURLs, [URL(string: "https://example.com/a")])
        XCTAssertTrue(openedTaskIDs.isEmpty)
        XCTAssertEqual(outline.selectedRow, -1)
    }

    // MARK: - Task editor notes

    @MainActor
    func testNotesShowLinksAndOpenThemOnClick() throws {
        let task = makeTask(id: "1", title: "Task", notes: "Spec at https://example.com/spec")
        let state = makeIsolatedAppState()
        state.tasks = [task]
        let controller = TaskDetailAppKitViewController(appState: state, task: task, onDismiss: {})
        _ = controller.view
        var openedURLs: [URL] = []
        controller.onOpenLink = { openedURLs.append($0) }

        let notes = try XCTUnwrap(findNotesTextView(in: controller.view))
        let storage = try XCTUnwrap(notes.textStorage)
        let linkStart = (notes.string as NSString).range(of: "https://").location
        XCTAssertEqual(storage.attribute(.link, at: linkStart, effectiveRange: nil) as? URL, URL(string: "https://example.com/spec"))
        XCTAssertNil(storage.attribute(.link, at: 0, effectiveRange: nil))
        XCTAssertEqual(notes.string, "Spec at https://example.com/spec", "the notes text itself is unchanged")

        let handled = controller.textView(notes, clickedOnLink: URL(string: "https://example.com/spec") as Any, at: linkStart)
        XCTAssertTrue(handled)
        XCTAssertEqual(openedURLs, [URL(string: "https://example.com/spec")])
    }

    @MainActor
    func testEditedNotesPickUpNewLinksAndDropRemovedOnes() throws {
        let task = makeTask(id: "1", title: "Task", notes: "Old https://old.example.com")
        let state = makeIsolatedAppState()
        state.tasks = [task]
        let controller = TaskDetailAppKitViewController(appState: state, task: task, onDismiss: {})
        _ = controller.view

        let notes = try XCTUnwrap(findNotesTextView(in: controller.view))
        notes.string = "Now see https://new.example.com"
        controller.textDidChange(Notification(name: NSText.didChangeNotification, object: notes))

        let storage = try XCTUnwrap(notes.textStorage)
        let linkStart = (notes.string as NSString).range(of: "https://").location
        XCTAssertEqual(storage.attribute(.link, at: linkStart, effectiveRange: nil) as? URL, URL(string: "https://new.example.com"))
        XCTAssertNil(storage.attribute(.link, at: 0, effectiveRange: nil))
        XCTAssertNil(notes.typingAttributes[.link], "typing after a link must not extend it")
    }

    // MARK: - Helpers

    @MainActor
    private func findView<T: NSView>(ofType type: T.Type, in view: NSView) -> T? {
        if let match = view as? T {
            return match
        }
        for subview in view.subviews {
            if let found = findView(ofType: type, in: subview) {
                return found
            }
        }
        return nil
    }

    @MainActor
    private func findNotesTextView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView, textView.accessibilityLabel() == "Notes" {
            return textView
        }
        for subview in view.subviews {
            if let found = findNotesTextView(in: subview) {
                return found
            }
        }
        return nil
    }
}
