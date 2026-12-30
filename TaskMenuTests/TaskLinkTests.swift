import AppKit
import XCTest
@testable import TaskMenu

/// Clickable links in task titles (task list) and notes (task editor).
final class TaskLinkTests: XCTestCase {
    fileprivate func makeTask(id: String, title: String, notes: String? = nil, status: TaskItem.TaskStatus = .needsAction) -> TaskItem {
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
    fileprivate func makeIsolatedAppState() -> AppState {
        let suiteName = "dev.crazytan.TaskMenu.tests.tasklinks.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName) ?? .standard
        userDefaults.removePersistentDomain(forName: suiteName)
        return AppState(userDefaults: userDefaults)
    }

    /// Names Claude as the app for `claude:` links only.
    fileprivate static let claudeResolver = TaskAppLinkResolver { url in
        url.scheme?.lowercased() == "claude" ? "Claude" : nil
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

    /// `NSDataDetector` picks the scheme for a `www.` address: `http` through
    /// macOS 26, `https` from macOS 27. Either is a web link.
    func testWWWAddressBecomesAWebLink() {
        let links = taskTextLinks(in: "Check www.example.com today")
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links.first?.url.host, "www.example.com")
        XCTAssertTrue(["http", "https"].contains(links.first?.url.scheme ?? ""), "scheme was \(String(describing: links.first?.url.scheme))")
    }

    func testRepeatedDetectionGivesTheSameLinks() {
        let text = "Read https://example.com and mail a@example.com"
        let first = taskTextLinks(in: text)
        XCTAssertEqual(first.count, 2)
        for _ in 0..<5 {
            XCTAssertEqual(taskTextLinks(in: text), first)
        }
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
        let harness = try LinkRowHarness(test: self)
        let label = try XCTUnwrap(harness.label)

        let region = try XCTUnwrap(label.linkRegions().first, "the title's link should have a clickable area")
        XCTAssertEqual(region.url, URL(string: "https://example.com/a"))
        XCTAssertNil(label.linkURL(at: NSPoint(x: label.bounds.minX + 4, y: label.bounds.midY)), "\"Docs\" is not a link")

        let point = try harness.linkPoint()
        harness.script(.leftMouseUp, at: point)
        harness.outline.mouseDown(with: harness.event(.leftMouseDown, at: point))

        XCTAssertEqual(harness.openedURLs, [URL(string: "https://example.com/a")], "opens on mouse-up, once")
        XCTAssertTrue(harness.confirmations.isEmpty, "a web link opens without asking")
        XCTAssertTrue(harness.openedTaskIDs.isEmpty)
        XCTAssertTrue(harness.handedToOutline.isEmpty, "a link click is not passed to the outline view")
        XCTAssertEqual(harness.outline.selectedRow, -1)
    }

    /// Red, orange or link blue on the blue of a selected row can't be read.
    @MainActor
    func testDatesFlagsAndLinksAreReadableOnASelectedRow() throws {
        var task = makeTask(id: "late", title: "Read https://example.com", notes: "See https://example.org")
        task.dueDate = Calendar.current.date(byAdding: .day, value: -3, to: Date())
        task.deadlineDate = Calendar.current.date(byAdding: .day, value: -1, to: Date())
        let state = makeIsolatedAppState()
        state.tasks = [task]
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let content = TaskListContentView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        window.contentView?.addSubview(content)
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
        let outline = try XCTUnwrap(findView(ofType: NSOutlineView.self, in: content))
        let row = try XCTUnwrap(outline.view(atColumn: 0, row: 0, makeIfNecessary: true) as? NSTableCellView)
        func all<View: NSView>(_ type: View.Type, in view: NSView) -> [View] {
            [view as? View].compactMap { $0 } + view.subviews.flatMap { all(type, in: $0) }
        }
        func colors() -> [NSColor?] {
            let labels = all(NSTextField.self, in: row)
            let title = labels.first { $0.stringValue.hasPrefix("Read") }
            let notes = labels.first { $0.stringValue.hasPrefix("See") }
            return [
                labels.first { $0.identifier?.rawValue == "rowDate" }?.textColor,
                all(NSImageView.self, in: row).first { $0.identifier?.rawValue == "deadlineFlag" }?.contentTintColor,
                title?.attributedStringValue.attribute(.foregroundColor, at: 10, effectiveRange: nil) as? NSColor,
                notes?.attributedStringValue.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
            ]
        }
        let before = colors()
        XCTAssertFalse(before.contains(nil))
        XCTAssertFalse(before.contains(.alternateSelectedControlTextColor))
        row.backgroundStyle = .emphasized
        XCTAssertEqual(colors(), Array(repeating: .alternateSelectedControlTextColor, count: 4))
        row.backgroundStyle = .normal
        XCTAssertEqual(colors(), before)
    }

    /// A little jitter between mouse-down and mouse-up is still a click.
    @MainActor
    func testClickWithJitterBelowDragThresholdStillOpensLink() throws {
        let harness = try LinkRowHarness(test: self)
        let point = try harness.linkPoint()
        let nudged = NSPoint(x: point.x + 2, y: point.y + 1)
        harness.script(.leftMouseDragged, at: nudged)
        harness.script(.leftMouseUp, at: nudged)
        harness.outline.mouseDown(with: harness.event(.leftMouseDown, at: point))

        XCTAssertEqual(harness.openedURLs, [URL(string: "https://example.com/a")])
        XCTAssertTrue(harness.openedTaskIDs.isEmpty)
        XCTAssertTrue(harness.handedToOutline.isEmpty)
        XCTAssertEqual(harness.outline.selectedRow, -1)
    }

    /// Pressing on link text and dragging past the threshold hands the
    /// original mouse-down to the outline view (whose own tracking starts the
    /// reorder drag), and the link is not opened.
    @MainActor
    func testDragFromTitleLinkHandsPressToOutlineWithoutOpeningLink() throws {
        let harness = try LinkRowHarness(test: self)
        let point = try harness.linkPoint()
        let far = NSPoint(x: point.x, y: point.y - 3 * TaskTitleLinkPress.dragThreshold)
        harness.script(.leftMouseDragged, at: far)
        harness.script(.leftMouseUp, at: far)
        let mouseDown = harness.event(.leftMouseDown, at: point)
        harness.outline.mouseDown(with: mouseDown)

        XCTAssertTrue(harness.openedURLs.isEmpty, "dragging must not open the link")
        XCTAssertEqual(harness.handedToOutline.count, 1, "the press goes to the outline view once")
        XCTAssertEqual(harness.handedToOutline.first?.type, .leftMouseDown, "with the original mouse-down")
        XCTAssertEqual(harness.handedToOutline.first?.locationInWindow, point)
        XCTAssertEqual(harness.remainingScriptedEvents, 1, "tracking stops at the drag; the outline view takes over")
    }

    /// The second click of a double-click on link text neither reaches the
    /// row action (which would open the editor) nor opens the link again.
    @MainActor
    func testDoubleClickOnTitleLinkDoesNotOpenTaskEditor() throws {
        let harness = try LinkRowHarness(test: self)
        let point = try harness.linkPoint()

        harness.script(.leftMouseUp, at: point)
        harness.outline.mouseDown(with: harness.event(.leftMouseDown, at: point, clickCount: 1))
        harness.outline.mouseDown(with: harness.event(.leftMouseDown, at: point, clickCount: 2))

        XCTAssertEqual(harness.openedURLs, [URL(string: "https://example.com/a")], "the link opens once")
        XCTAssertTrue(harness.openedTaskIDs.isEmpty, "a double-click on a link must not open the editor")
        XCTAssertTrue(harness.handedToOutline.isEmpty, "the second click never reaches the outline view's row action")
        XCTAssertEqual(harness.outline.selectedRow, -1)
    }

    /// Presses off the link text, and modified presses on it, are not link
    /// presses: `mouseDown` hands them to `NSOutlineView` untouched, so the row
    /// keeps its usual select/open/drag behavior.
    @MainActor
    func testClicksOffTheLinkOrWithModifiersKeepRowBehavior() throws {
        let harness = try LinkRowHarness(test: self)
        let outline = try XCTUnwrap(harness.outline as? TaskListOutlineView)
        let label = try XCTUnwrap(harness.label)
        let linkPoint = try harness.linkPoint()
        let wordPoint = label.convert(NSPoint(x: label.bounds.minX + 4, y: label.bounds.midY), to: nil)
        XCTAssertEqual(outline.row(at: outline.convert(wordPoint, from: nil)), 0)

        XCTAssertEqual(outline.linkURL(for: harness.event(.leftMouseDown, at: linkPoint)), URL(string: "https://example.com/a"))
        XCTAssertNil(outline.linkURL(for: harness.event(.leftMouseDown, at: wordPoint)), "\"Docs\" belongs to the row")
        for modifier: NSEvent.ModifierFlags in [.command, .shift, .option, .control] {
            XCTAssertNil(
                outline.linkURL(for: harness.event(.leftMouseDown, at: linkPoint, modifierFlags: modifier)),
                "a modified click on a link keeps the row behavior"
            )
        }

        // End to end: both presses go straight to the outline view, and the
        // link tracking loop never runs (it would consume the scripted mouse-up).
        harness.script(.leftMouseUp, at: linkPoint)
        outline.mouseDown(with: harness.event(.leftMouseDown, at: wordPoint))
        outline.mouseDown(with: harness.event(.leftMouseDown, at: linkPoint, modifierFlags: .command))
        XCTAssertEqual(harness.handedToOutline.map(\.locationInWindow), [wordPoint, linkPoint])
        XCTAssertEqual(harness.remainingScriptedEvents, 1)
        XCTAssertTrue(harness.openedURLs.isEmpty)
    }

    func testLinkPressOutcomeHonorsDragThreshold() {
        let start = NSPoint(x: 100, y: 100)
        let threshold = TaskTitleLinkPress.dragThreshold
        XCTAssertEqual(TaskTitleLinkPress.outcome(of: .leftMouseUp, at: start, pressedAt: start), .openLink)
        XCTAssertEqual(
            TaskTitleLinkPress.outcome(of: .leftMouseDragged, at: NSPoint(x: 100 + threshold, y: 100 - threshold), pressedAt: start),
            .keepTracking
        )
        XCTAssertEqual(
            TaskTitleLinkPress.outcome(of: .leftMouseDragged, at: NSPoint(x: 100 + threshold + 1, y: 100), pressedAt: start),
            .beginRowDrag
        )
        XCTAssertEqual(
            TaskTitleLinkPress.outcome(of: .leftMouseDragged, at: NSPoint(x: 100, y: 100 - threshold - 1), pressedAt: start),
            .beginRowDrag
        )
    }

    // MARK: - Task editor notes

    @MainActor
    func testNotesShowLinksAndOpenThemOnClick() throws {
        let task = makeTask(id: "1", title: "Task", notes: "Spec at https://example.com/spec")
        let state = makeIsolatedAppState()
        state.tasks = [task]
        let controller = TaskDetailAppKitViewController(appState: state, task: task, onDismiss: {})
        _ = controller.view
        let links = LinkOpenRecorder(confirmAnswer: false)
        controller.linkOpener = links.opener(appResolver: Self.claudeResolver)

        let notes = try XCTUnwrap(findNotesTextView(in: controller.view))
        let storage = try XCTUnwrap(notes.textStorage)
        let linkStart = (notes.string as NSString).range(of: "https://").location
        XCTAssertEqual(storage.attribute(.link, at: linkStart, effectiveRange: nil) as? URL, URL(string: "https://example.com/spec"))
        XCTAssertNil(storage.attribute(.link, at: 0, effectiveRange: nil))
        XCTAssertEqual(notes.string, "Spec at https://example.com/spec", "the notes text itself is unchanged")

        let handled = controller.textView(notes, clickedOnLink: URL(string: "https://example.com/spec") as Any, at: linkStart)
        XCTAssertTrue(handled)
        XCTAssertEqual(links.openedURLs, [URL(string: "https://example.com/spec")])
        XCTAssertTrue(links.confirmations.isEmpty, "a web link opens without asking")
    }

    @MainActor
    func testEditedNotesPickUpNewLinksAndDropRemovedOnes() throws {
        let task = makeTask(id: "1", title: "Task", notes: "Old https://old.example.com")
        let state = makeIsolatedAppState()
        state.tasks = [task]
        let controller = TaskDetailAppKitViewController(appState: state, task: task, onDismiss: {})
        _ = controller.view

        // Typing happens in Edit; notes with text open in View (#42).
        controller.setNotesMode(.edit, focus: false)
        let notes = try XCTUnwrap(findNotesTextView(in: controller.view))
        notes.string = "Now see https://new.example.com"
        controller.textDidChange(Notification(name: NSText.didChangeNotification, object: notes))

        let storage = try XCTUnwrap(notes.textStorage)
        let linkStart = (notes.string as NSString).range(of: "https://").location
        XCTAssertEqual(storage.attribute(.link, at: linkStart, effectiveRange: nil) as? URL, URL(string: "https://new.example.com"))
        XCTAssertNil(storage.attribute(.link, at: 0, effectiveRange: nil))
        XCTAssertNil(notes.typingAttributes[.link], "typing after a link must not extend it")
    }

    // MARK: - App links ask first (#36 review)

    private let claudeURL = URL(string: "claude://resume/1")!

    /// Clicks the title link of a one-row list whose title holds `claude://resume/1`.
    @MainActor
    private func clickAppLinkInTitle(confirm: Bool) throws -> LinkRowHarness {
        let harness = try LinkRowHarness(test: self, title: "Resume claude://resume/1", confirmAnswer: confirm)
        let point = try harness.linkPoint()
        harness.script(.leftMouseUp, at: point)
        harness.outline.mouseDown(with: harness.event(.leftMouseDown, at: point))
        XCTAssertTrue(harness.openedTaskIDs.isEmpty, "a link click never opens the task")
        XCTAssertTrue(harness.handedToOutline.isEmpty)
        return harness
    }

    @MainActor
    func testAppLinkInTitleAsksFirstAndOpensAfterConfirming() throws {
        let harness = try clickAppLinkInTitle(confirm: true)
        XCTAssertEqual(harness.confirmations, [TaskAppLinkConfirmation(appName: "Claude", url: claudeURL)])
        XCTAssertEqual(harness.openedURLs, [claudeURL])
    }

    @MainActor
    func testCancellingAnAppLinkInTitleOpensNothing() throws {
        let harness = try clickAppLinkInTitle(confirm: false)
        XCTAssertEqual(harness.confirmations.count, 1)
        XCTAssertTrue(harness.openedURLs.isEmpty)
    }

    @MainActor
    func testRowVoiceOverActionForAnAppLinkAsksFirst() throws {
        let harness = try LinkRowHarness(test: self, title: "Resume claude://resume/1", confirmAnswer: false)
        let cell = try XCTUnwrap(harness.outline.view(atColumn: 0, row: 0, makeIfNecessary: false))
        let action = try XCTUnwrap(cell.accessibilityCustomActions()?.first)
        XCTAssertEqual(action.name, "Open claude://resume/1")

        _ = action.handler?()
        XCTAssertEqual(harness.confirmations, [TaskAppLinkConfirmation(appName: "Claude", url: claudeURL)])
        XCTAssertTrue(harness.openedURLs.isEmpty, "Cancel opens nothing")

        harness.links.confirmAnswer = true
        _ = action.handler?()
        XCTAssertEqual(harness.openedURLs, [claudeURL])
    }

    @MainActor
    func testRowVoiceOverActionForAWebLinkOpensWithoutAsking() throws {
        let harness = try LinkRowHarness(test: self, confirmAnswer: false)
        let cell = try XCTUnwrap(harness.outline.view(atColumn: 0, row: 0, makeIfNecessary: false))
        let action = try XCTUnwrap(cell.accessibilityCustomActions()?.first)

        _ = action.handler?()
        XCTAssertTrue(harness.confirmations.isEmpty)
        XCTAssertEqual(harness.openedURLs, [URL(string: "https://example.com/a")])
    }

    /// The editor's notes with an app link, a web link and an email address.
    @MainActor
    /// Keep the returned controller alive: it is the notes view's (weak)
    /// delegate, and without it `NSTextView` would open links itself.
    private func notesWithAppLink(confirm: Bool) throws -> (TaskDetailAppKitViewController, NSTextView, LinkOpenRecorder) {
        let task = makeTask(id: "1", title: "Task", notes: "Resume claude://resume/1, see https://example.com or a@example.com")
        let state = makeIsolatedAppState()
        state.tasks = [task]
        let controller = TaskDetailAppKitViewController(appState: state, task: task, onDismiss: {})
        let links = LinkOpenRecorder(confirmAnswer: confirm)
        controller.linkOpener = links.opener(appResolver: Self.claudeResolver)
        _ = controller.view
        return (controller, try XCTUnwrap(findNotesTextView(in: controller.view)), links)
    }

    /// The notes ask once the click has been handled; runs the run loop until then.
    @MainActor
    private func waitForConfirmation(_ links: LinkOpenRecorder) {
        let deadline = Date().addingTimeInterval(10)
        while links.confirmations.isEmpty, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    /// The question takes keyboard focus, so it waits until the text view has
    /// finished with the click.
    @MainActor
    func testAppLinkInNotesAsksOnlyAfterTheClickIsHandled() throws {
        let (controller, notes, links) = try notesWithAppLink(confirm: false)

        notes.clicked(onLink: claudeURL, at: (notes.string as NSString).range(of: "claude://").location)
        XCTAssertTrue(links.confirmations.isEmpty, "not while the click is being handled")

        waitForConfirmation(links)
        XCTAssertEqual(links.confirmations.count, 1)
        XCTAssertTrue(links.openedURLs.isEmpty)
        withExtendedLifetime(controller) {}
    }

    /// `clicked(onLink:at:)` is the path both a mouse click and VoiceOver's
    /// press on a link take in `NSTextView`; it ends in the editor's delegate.
    @MainActor
    func testAppLinkInNotesAsksFirstAndOpensAfterConfirming() throws {
        let (controller, notes, links) = try notesWithAppLink(confirm: true)
        let start = (notes.string as NSString).range(of: "claude://").location
        XCTAssertEqual(notes.textStorage?.attribute(.link, at: start, effectiveRange: nil) as? URL, claudeURL)

        notes.clicked(onLink: claudeURL, at: start)
        waitForConfirmation(links)
        XCTAssertEqual(links.confirmations, [TaskAppLinkConfirmation(appName: "Claude", url: claudeURL)])
        XCTAssertEqual(links.openedURLs, [claudeURL])
        withExtendedLifetime(controller) {}
    }

    @MainActor
    func testCancellingAnAppLinkInNotesOpensNothing() throws {
        let (controller, notes, links) = try notesWithAppLink(confirm: false)
        let start = (notes.string as NSString).range(of: "claude://").location

        notes.clicked(onLink: claudeURL, at: start)
        waitForConfirmation(links)
        XCTAssertEqual(links.confirmations.count, 1)
        XCTAssertTrue(links.openedURLs.isEmpty, "Cancel opens nothing, and NSTextView does not open it either")
        withExtendedLifetime(controller) {}
    }

    @MainActor
    func testWebAndMailLinksInNotesOpenWithoutAsking() throws {
        let (controller, notes, links) = try notesWithAppLink(confirm: false)
        let web = URL(string: "https://example.com")!
        let mail = URL(string: "mailto:a@example.com")!

        notes.clicked(onLink: web, at: (notes.string as NSString).range(of: "https://").location)
        notes.clicked(onLink: mail, at: (notes.string as NSString).range(of: "a@example").location)
        XCTAssertTrue(links.confirmations.isEmpty)
        XCTAssertEqual(links.openedURLs, [web, mail])
        withExtendedLifetime(controller) {}
    }

    @MainActor
    func testOnlyWebAndMailLinksSkipTheConfirmation() {
        for text in ["https://example.com", "HTTP://example.com", "mailto:a@example.com"] {
            XCTAssertFalse(TaskLinkOpener.isAppLink(URL(string: text)!), text)
        }
        for text in ["claude://resume/1", "slack://channel?id=C1", "zoommtg://zoom.us/join", "foo:bar"] {
            XCTAssertTrue(TaskLinkOpener.isAppLink(URL(string: text)!), text)
        }
    }

    @MainActor
    func testAnAppLinkWithNoNamedAppStillAsksAndNamesItsScheme() {
        let links = LinkOpenRecorder(confirmAnswer: false)
        let opener = links.opener(appResolver: TaskAppLinkResolver { _ in nil })
        opener.open(URL(string: "slack://channel?id=C1")!)
        XCTAssertEqual(links.confirmations.map(\.appName), ["slack"])
        XCTAssertTrue(links.openedURLs.isEmpty)
    }

    @MainActor
    func testTheConfirmationNamesTheAppShowsTheFullURLAndOffersCancelFirst() {
        let url = URL(string: "claude://claude.ai/code/session_01AbC?prompt=Run%20the%20tests&x=1")!
        let alert = TaskAppLinkConfirmation(appName: "Claude", url: url).alert

        XCTAssertEqual(alert.title, "Open this link in Claude?")
        XCTAssertEqual(alert.message, url.absoluteString)
        XCTAssertEqual(alert.icon, .application(opening: url))
        XCTAssertEqual(alert.buttons, [.cancel, .init(title: "Open", role: .regular)])
    }

    /// The real opener asks through the alert service, and only its "Open"
    /// button opens the link.
    @MainActor
    func testTheSystemOpenerAsksThroughTheAlertService() throws {
        for (role, opens) in [(InAppAlert.Button.Role.cancel, false), (.regular, true)] {
            let alerts = AlertService()
            var opener = TaskLinkOpener.system(alerts: alerts)
            opener.appResolver = Self.claudeResolver
            var opened: [URL] = []
            opener.openURL = { opened.append($0) }

            opener.open(claudeURL)
            XCTAssertTrue(opened.isEmpty, "nothing opens before the answer")
            let alert = try XCTUnwrap(alerts.current)
            XCTAssertEqual(alert, TaskAppLinkConfirmation(appName: "Claude", url: claudeURL).alert)
            alerts.answer(try XCTUnwrap(alert.buttons.first { $0.role == role }))
            XCTAssertEqual(opened, opens ? [claudeURL] : [])
        }
    }

    /// The editor and the list ask through their app state's service, the one
    /// the popover draws.
    @MainActor
    func testTheEditorAsksThroughTheAppStatesAlertService() throws {
        let task = makeTask(id: "1", title: "Task", notes: "Resume claude://resume/1")
        let state = makeIsolatedAppState()
        state.tasks = [task]
        let controller = TaskDetailAppKitViewController(appState: state, task: task, onDismiss: {})
        _ = controller.view
        controller.linkOpener.appResolver = Self.claudeResolver
        controller.linkOpener.openURL = { _ in XCTFail("opened without an answer") }

        controller.linkOpener.open(claudeURL)
        XCTAssertEqual(state.alerts.current?.title, "Open this link in Claude?")
        state.alerts.cancel()
        XCTAssertNil(state.alerts.current)
    }

    // MARK: - Helpers

    /// A one-row task list ("Docs https://example.com/a") hosted in a window,
    /// with link and task-open callbacks recorded.
    @MainActor
    private final class LinkRowHarness {
        let window: NSWindow
        let content = TaskListContentView()
        let outline: NSOutlineView
        let label: TaskTitleLinkLabel?
        /// Opened links and asked app-link confirmations, instead of opening.
        let links: LinkOpenRecorder
        var openedURLs: [URL] { links.openedURLs }
        var confirmations: [TaskAppLinkConfirmation] { links.confirmations }
        var openedTaskIDs: [String] = []
        /// Presses `TaskListOutlineView` handed to `NSOutlineView`.
        var handedToOutline: [NSEvent] = []
        private var scriptedEvents: [NSEvent] = []
        var remainingScriptedEvents: Int { scriptedEvents.count }

        /// `title` is the only task's title; `claude:` links resolve to
        /// "Claude" so the test does not depend on installed apps.
        init(test: TaskLinkTests, title: String = "Docs https://example.com/a", confirmAnswer: Bool = true) throws {
            links = LinkOpenRecorder(confirmAnswer: confirmAnswer)
            let state = test.makeIsolatedAppState()
            state.tasks = [test.makeTask(id: "1", title: title)]
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 360, height: 400),
                styleMask: [.titled],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            test.addTeardownBlock { @MainActor [window] in window.close() }
            let container = try XCTUnwrap(window.contentView)
            container.addSubview(content)
            // The content view lays itself out with constraints, so a plain
            // frame would collapse to zero at the first layout pass.
            TaskMenuAppKit.pin(content, to: container)
            // Set before rendering: the rows find app links with its resolver.
            content.linkOpener = links.opener(appResolver: TaskLinkTests.claudeResolver)
            content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])
            outline = try XCTUnwrap(test.findView(ofType: NSOutlineView.self, in: content))
            // Settle layout and draw once so the row's cell sits at its final
            // place before any point is converted; otherwise a freshly made
            // cell can report window coordinates that no longer hit the row.
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            outline.scrollRowToVisible(0)
            window.displayIfNeeded()

            let cell = try XCTUnwrap(outline.view(atColumn: 0, row: 0, makeIfNecessary: false))
            cell.layoutSubtreeIfNeeded()
            label = test.findView(ofType: TaskTitleLinkLabel.self, in: cell)

            content.onOpenTask = { [unowned self] in openedTaskIDs.append($0.id) }
            // Script the tracking loop's events and record hand-offs instead of
            // using the real event queue and NSOutlineView's own tracking:
            // posted events depend on the window server (they arrive with
            // different coordinates on a headless CI runner) and anything left
            // unconsumed leaks into later tests.
            let trackingOutline = try XCTUnwrap(outline as? TaskListOutlineView)
            trackingOutline.linkTrackingEventSource = { [unowned self] in
                scriptedEvents.isEmpty ? nil : scriptedEvents.removeFirst()
            }
            trackingOutline.outlineMouseDownOverride = { [unowned self] in handedToOutline.append($0) }
        }

        /// The middle of the title's link, in window coordinates.
        func linkPoint() throws -> NSPoint {
            let label = try XCTUnwrap(label)
            let region = try XCTUnwrap(label.linkRegions().first)
            let point = label.convert(NSPoint(x: region.rect.midX, y: region.rect.midY), to: nil)
            XCTAssertEqual(outline.row(at: outline.convert(point, from: nil)), 0, "the link point should hit the task row")
            return point
        }

        func event(
            _ type: NSEvent.EventType,
            at point: NSPoint,
            clickCount: Int = 1,
            modifierFlags: NSEvent.ModifierFlags = []
        ) -> NSEvent {
            NSEvent.mouseEvent(
                with: type,
                location: point,
                modifierFlags: modifierFlags,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: clickCount,
                pressure: type == .leftMouseUp ? 0 : 1
            )!
        }

        /// Adds an event for the link tracking loop that `mouseDown` runs.
        func script(_ type: NSEvent.EventType, at point: NSPoint, modifierFlags: NSEvent.ModifierFlags = []) {
            scriptedEvents.append(event(type, at: point, modifierFlags: modifierFlags))
        }
    }

    @MainActor
    fileprivate func findView<T: NSView>(ofType type: T.Type, in view: NSView) -> T? {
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

/// Stands in for the question and `NSWorkspace` in link tests: records each
/// app-link confirmation (answered with `confirmAnswer`) and each opened URL.
@MainActor
final class LinkOpenRecorder {
    var confirmAnswer: Bool
    private(set) var confirmations: [TaskAppLinkConfirmation] = []
    private(set) var openedURLs: [URL] = []

    init(confirmAnswer: Bool) {
        self.confirmAnswer = confirmAnswer
    }

    func opener(appResolver: TaskAppLinkResolver) -> TaskLinkOpener {
        TaskLinkOpener(
            appResolver: appResolver,
            confirmAppLink: { [unowned self] confirmation, answer in
                confirmations.append(confirmation)
                answer(confirmAnswer)
            },
            openURL: { [unowned self] url in openedURLs.append(url) }
        )
    }
}
