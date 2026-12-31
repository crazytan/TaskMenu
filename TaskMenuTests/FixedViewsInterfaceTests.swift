import AppKit
import XCTest
@testable import TaskMenu

/// Today, Scheduled, All and Completed on screen: the picker's rows and
/// numbers, the headings and list names, and what a view hides.
@MainActor
final class FixedViewsInterfaceTests: SeveralAccountsTestCase {
    private var window: NSWindow?

    override func tearDown() async throws {
        window?.close()
        window = nil
        try await super.tearDown()
    }

    /// The list page of two accounts, with a task for today in each.
    private func makePage(showing view: FixedView? = nil) async throws -> (AppState, TaskListAppKitViewController) {
        for (server, taskID, listID) in [(api, "t2", "list1"), (secondAPI, "p1", "list3")] {
            await server?.changeElsewhere(taskID, in: listID) { $0.dueDate = Date() }
        }
        let state = await makeLoadedState()
        if let view { await state.selectView(view.id) }
        let page = TaskListAppKitViewController(
            appState: state, pane: state.primaryPane, onOpenSettings: {}, onRequestClose: {}
        )
        let host = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 480),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        host.isReleasedWhenClosed = false
        host.contentViewController = page
        host.setContentSize(NSSize(width: 320, height: 480))
        host.contentView?.layoutSubtreeIfNeeded()
        window = host
        return (state, page)
    }

    private func subviews<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        view.subviews.flatMap { [$0 as? T].compactMap { $0 } + subviews(type, in: $0) }
    }

    /// Every row's text, top to bottom.
    private func rowTexts(_ page: TaskListAppKitViewController) throws -> [[String]] {
        let outline = try XCTUnwrap(subviews(TaskListOutlineView.self, in: page.view).first)
        return (0..<outline.numberOfRows).map { row in
            guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) else { return [] }
            return subviews(NSTextField.self, in: cell).map(\.stringValue)
        }
    }

    func testThePickerStartsWithTheViewsAndTheirCounts() async throws {
        let (state, page) = try await makePage()
        await state.refreshPickerCounts()
        let menu = try XCTUnwrap(page.listPickerMenu)
        menu.delegate?.menuNeedsUpdate?(menu)

        XCTAssertEqual(menu.items.prefix(4).map(\.title), ["Today", "Scheduled", "All", "Completed"])
        XCTAssertTrue(menu.items[4].isSeparatorItem)
        XCTAssertEqual(menu.items.prefix(4).map { $0.badge?.itemCount }, [2, 2, 8, nil])
        XCTAssertTrue(menu.items.contains { $0.title == "Rename List…" })
    }

    func testChoosingAViewShowsItAndHidesTheListsOwnActions() async throws {
        let (state, page) = try await makePage()
        let item = try XCTUnwrap(page.listPickerMenu?.items.first)
        _ = item.target?.perform(try XCTUnwrap(item.action), with: item)
        await waitUntil { state.fixedView(in: state.primaryPane) == .today }
        await waitUntil { page.listPickerMenu?.items.first?.state == .on }

        let titles = try XCTUnwrap(page.listPickerMenu).items.map(\.title)
        XCTAssertFalse(titles.contains("Rename List…"))
        XCTAssertFalse(titles.contains("Delete List…"))
        let sort = subviews(TaskMenuActionButton.self, in: page.view).first { $0.accessibilityLabel() == "Sort tasks" }
        XCTAssertEqual(sort?.isHiddenOrHasHiddenAncestor, true)
        XCTAssertEqual(page.quickAddPlaceholder, "Add a task to Inbox")
        XCTAssertFalse(page.isQuickAddHidden)
    }

    func testTodayNamesEachTasksListUnderItsTitle() async throws {
        let (_, page) = try await makePage(showing: .today)

        let rows = try rowTexts(page)

        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows[0], ["Today"])
        XCTAssertTrue(rows[1].contains("Call Sam") && rows[1].contains("Inbox"))
        XCTAssertTrue(rows[2].contains("Draft plan") && rows[2].contains("Projects"))
    }

    func testAllIsGroupedByList() async throws {
        let (_, page) = try await makePage(showing: .all)

        let headings = try rowTexts(page).filter { $0.count == 1 && $0[0].contains("·") }.flatMap { $0 }

        XCTAssertEqual(headings, [
            "Inbox · first@example.com", "Work · first@example.com",
            "Projects · second@example.com", "Team · second@example.com"
        ])
    }

    func testHeadingsAndListNamesFollowTheTextSize() async throws {
        let (state, page) = try await makePage(showing: .today)
        let outline = try XCTUnwrap(subviews(TaskListOutlineView.self, in: page.view).first)
        XCTAssertEqual((0..<2).map { outline.rect(ofRow: $0).height }, [28, 45])

        state.setTextSize(1.5)
        await waitUntil { outline.rect(ofRow: 0).height == 42 }

        XCTAssertEqual((0..<2).map { outline.rect(ofRow: $0).height }, [42, 68])
        let heading = try XCTUnwrap(outline.view(atColumn: 0, row: 0, makeIfNecessary: true))
        XCTAssertEqual(subviews(NSTextField.self, in: heading).first?.font?.pointSize ?? 0, 16.5, accuracy: 0.01)
        let row = try XCTUnwrap(outline.view(atColumn: 0, row: 1, makeIfNecessary: true))
        let listName = try XCTUnwrap(subviews(NSTextField.self, in: row).first { $0.stringValue == "Inbox" })
        let font = listName.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        XCTAssertEqual(font?.pointSize ?? 0, 17.25, accuracy: 0.01)
    }

    func testANewTextSizeKeepsASubtaskBeingTypedInAll() async throws {
        let (state, page) = try await makePage(showing: .all)
        let content = try XCTUnwrap(subviews(TaskListContentView.self, in: page.view).first)
        let parent = try XCTUnwrap(state.tasks.first { $0.id == "t2" })
        func field() -> NSTextField? {
            _ = try? rowTexts(page)
            return subviews(NSTextField.self, in: content).first { $0.accessibilityLabel() == "Add subtask" }
        }
        content.onBeginAddSubtask?(parent)
        await waitUntil { field() != nil }
        try XCTUnwrap(field()).stringValue = "Half a subt"

        state.setTextSize(1.5)
        await waitUntil { field()?.font?.pointSize == 18.75 }

        XCTAssertEqual(field()?.stringValue, "Half a subt")
    }

    func testCompletedHasNoAddField() async throws {
        await api.completeElsewhere("t3", in: "list1")
        let (_, page) = try await makePage(showing: .completed)

        XCTAssertTrue(page.isQuickAddHidden)
        XCTAssertEqual(try rowTexts(page).count, 1)
    }

    func testTheEditorShowsSubtasksTheViewHides() async throws {
        await api.changeElsewhere("t1", in: "list1") { $0.dueDate = Date() }
        let (state, page) = try await makePage(showing: .today)
        let parent = try XCTUnwrap(state.tasks.first { $0.id == "t1" })
        XCTAssertFalse(state.tasks.contains { $0.id == "t1a" })

        page.prefersReducedMotion = { true }
        page.presentTaskDetail(for: parent)

        let editor = try XCTUnwrap(page.detailController)
        let texts = subviews(NSTextField.self, in: editor.view).map(\.stringValue)
            + subviews(NSButton.self, in: editor.view).map(\.title)
        XCTAssertTrue(texts.contains("Whole milk"))
        let added = await state.addSubtask(title: "Skimmed", parentId: "t1")
        XCTAssertEqual(added?.parent, "t1")
        XCTAssertEqual(state.tasks(in: "list1").first { $0.title == "Skimmed" }?.parent, "t1")
    }
}
