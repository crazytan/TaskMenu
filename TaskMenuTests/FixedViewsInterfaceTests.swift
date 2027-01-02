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
    private func makePage(
        showing view: FixedView? = nil, currentDate: @escaping @Sendable () -> Date = { Date() }
    ) async throws -> (AppState, TaskListAppKitViewController) {
        for (server, taskID, listID) in [(api, "t2", "list1"), (secondAPI, "p1", "list3")] {
            await server?.changeElsewhere(taskID, in: listID) { $0.dueDate = Date() }
        }
        let state = makeAccountsState(currentDate: currentDate)
        await state.loadTaskLists()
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

    /// The text under a task's title in a view: its list's name, then its notes.
    private func lineUnderTitle(of title: String, on page: TaskListAppKitViewController) throws -> (
        label: NSTextField, rowHeight: CGFloat
    ) {
        let outline = try XCTUnwrap(subviews(TaskListOutlineView.self, in: page.view).first)
        for row in 0..<outline.numberOfRows {
            guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) else { continue }
            let labels = subviews(NSTextField.self, in: cell)
            guard labels.contains(where: { $0.stringValue == title }) else { continue }
            cell.layoutSubtreeIfNeeded()
            let label = try XCTUnwrap(labels.first { $0.accessibilityLabel()?.hasPrefix("List: ") == true })
            XCTAssertTrue(cell.bounds.contains(label.frame), "\(title): the text leaves the row")
            return (label, outline.rect(ofRow: row).height)
        }
        return try XCTUnwrap(nil, "no row named \(title)")
    }

    private func resize(_ page: TaskListAppKitViewController, width: CGFloat) {
        page.view.window?.setContentSize(NSSize(width: width, height: 480))
        page.view.window?.contentView?.layoutSubtreeIfNeeded()
    }

    private nonisolated static let longNotes = String(repeating: "Ask about the invoice and the delivery date. ", count: 12)

    func testAWideViewShowsMoreOfTheNotesAfterTheListName() async throws {
        await api.changeElsewhere("t2", in: "list1") { $0.notes = Self.longNotes }
        let (_, page) = try await makePage(showing: .today)

        for (width, lines) in [(320, 1), (400, 2), (560, 3), (400, 2), (320, 1)] as [(CGFloat, Int)] {
            resize(page, width: width)

            let long = try lineUnderTitle(of: "Call Sam", on: page)
            XCTAssertEqual(long.label.maximumNumberOfLines, lines, "\(width)")
            XCTAssertEqual(long.rowHeight, TaskRowNotesPreviewLayout.rowHeight(previewLines: lines), "\(width)")
            XCTAssertTrue(long.label.stringValue.hasPrefix("Inbox  –  Ask about the invoice"), "\(width)")

            let short = try lineUnderTitle(of: "Draft plan", on: page)
            XCTAssertEqual(short.label.maximumNumberOfLines, 1, "\(width)")
            XCTAssertEqual(short.rowHeight, TaskRowNotesPreviewLayout.rowHeight(previewLines: 1), "\(width)")
            XCTAssertEqual(short.label.stringValue, "Projects", "\(width)")
        }
    }

    /// The list's name counts when the lines are measured: these notes fit on
    /// one line without it.
    func testTheListNameCountsTowardsTheLines() async throws {
        await api.changeElsewhere("t2", in: "list1") { $0.notes = "Ask" }
        let (state, page) = try await makePage(showing: .today)
        resize(page, width: 560)
        let label = try lineUnderTitle(of: "Call Sam", on: page).label
        let font = try XCTUnwrap(label.attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        var notes = "Ask"
        while (notes + " a").size(withAttributes: [.font: font]).width < label.frame.width - 20 { notes += " a" }
        let longer = notes
        await api.changeElsewhere("t2", in: "list1") { $0.notes = longer }

        await state.refreshTasks()
        await waitUntil { (try? self.lineUnderTitle(of: "Call Sam", on: page).label.maximumNumberOfLines) == 2 }

        let row = try lineUnderTitle(of: "Call Sam", on: page)
        XCTAssertEqual(row.label.maximumNumberOfLines, 2)
        XCTAssertEqual(row.rowHeight, TaskRowNotesPreviewLayout.rowHeight(previewLines: 2))
    }

    func testWithoutNotesPreviewsAViewStillNamesTheLists() async throws {
        await api.changeElsewhere("t2", in: "list1") { $0.notes = Self.longNotes }
        let (state, page) = try await makePage(showing: .today)
        resize(page, width: 560)

        state.notesPreviewEnabled = false
        await waitUntil { (try? self.lineUnderTitle(of: "Call Sam", on: page).label.stringValue) == "Inbox" }

        for width in [560, 400, 320] as [CGFloat] {
            resize(page, width: width)
            let row = try lineUnderTitle(of: "Call Sam", on: page)
            XCTAssertEqual(row.label.stringValue, "Inbox", "\(width)")
            XCTAssertEqual(row.label.toolTip, "Inbox", "\(width)")
            XCTAssertEqual(row.label.maximumNumberOfLines, 1, "\(width)")
            XCTAssertEqual(row.rowHeight, TaskRowNotesPreviewLayout.rowHeight(previewLines: 1), "\(width)")
        }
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

    /// A box ticked in a view is saved in the task's own list, and leaving the
    /// editor for a clicked reminder doesn't take the tick for another
    /// device's change.
    func testTickingABoxInAViewThenLeavingTheEditorSavesBoth() async throws {
        await api.changeElsewhere("t2", in: "list1") { $0.notes = "- [ ] Ship" }
        let (state, page) = try await makePage(showing: .today)
        state.markdownNotesEnabled = true
        page.prefersReducedMotion = { true }
        page.presentTaskDetail(for: try XCTUnwrap(state.tasks.first { $0.id == "t2" }))
        let editor = try XCTUnwrap(page.detailController)

        editor.toggleChecklistItem(atBoxLocation: 2)
        await waitUntil { [api] in await api!.writes.count == 1 }
        await waitUntil { state.tasks(in: "list1").first { $0.id == "t2" }?.notes == "- [x] Ship" }
        editor.titleField.stringValue = "Typed"
        editor.saveIfEdited()
        await waitUntil { [api] in await api!.writes.count == 2 }
        await waitUntil { state.tasks(in: "list1").first { $0.id == "t2" }?.title == "Typed" }

        let saved = state.tasks(in: "list1").first { $0.id == "t2" }
        XCTAssertEqual(saved?.title, "Typed")
        XCTAssertEqual(saved?.notes, "- [x] Ship")
        XCTAssertEqual(state.pendingEditCount, 0)
        XCTAssertTrue(state.pendingEditConflicts.isEmpty)
    }

    /// The second click comes while Google hasn't answered the first.
    func testUntickingABoxRightAwayEndsUnticked() async throws {
        await api.changeElsewhere("t2", in: "list1") { $0.notes = "- [ ] Ship" }
        let (state, page) = try await makePage()
        state.markdownNotesEnabled = true
        page.prefersReducedMotion = { true }
        page.presentTaskDetail(for: try XCTUnwrap(state.tasks.first { $0.id == "t2" }))
        let editor = try XCTUnwrap(page.detailController)
        await api.pause(beforeWrite: 1)

        editor.toggleChecklistItem(atBoxLocation: 2)
        await waitUntil { [api] in await api!.isPaused }
        editor.toggleChecklistItem(atBoxLocation: 2)
        XCTAssertEqual(editor.currentNotesText, "- [ ] Ship")
        try await Task.sleep(for: .milliseconds(50))
        await api.resume()
        await waitUntil { [api] in await api!.writes.count == 2 && state.pendingEditCount == 0 }

        let writes = await api.writes
        XCTAssertEqual(writes.count, 2, "the untick is sent too")
        XCTAssertEqual(state.tasks(in: "list1").first { $0.id == "t2" }?.notes, "- [ ] Ship")
        XCTAssertTrue(state.pendingEditConflicts.isEmpty)
        await state.refreshTasks()
        XCTAssertEqual(state.tasks(in: "list1").first { $0.id == "t2" }?.notes, "- [ ] Ship", "on Google as well")
    }

    /// The tick is already saved, so nothing is left to send.
    func testLeavingTheEditorAfterOnlyATickSendsNothingMore() async throws {
        await api.changeElsewhere("t2", in: "list1") { $0.notes = "- [ ] Ship" }
        let (state, page) = try await makePage(showing: .today)
        state.markdownNotesEnabled = true
        page.prefersReducedMotion = { true }
        page.presentTaskDetail(for: try XCTUnwrap(state.tasks.first { $0.id == "t2" }))
        let editor = try XCTUnwrap(page.detailController)

        editor.toggleChecklistItem(atBoxLocation: 2)
        await waitUntil { [api] in await api!.writes.count == 1 }
        await waitUntil { state.tasks(in: "list1").first { $0.id == "t2" }?.notes == "- [x] Ship" }
        editor.saveIfEdited()
        try await Task.sleep(for: .milliseconds(50))

        let writes = await api.writes
        XCTAssertEqual(writes.count, 1)
    }

    /// Opening the picker fetches once for the lists' counts and the views'.
    func testOnePickerFetchFillsListsAndViews() async throws {
        let (_, page) = try await makePage()
        let menu = try XCTUnwrap(page.listPickerMenu)
        menu.delegate?.menuNeedsUpdate?(menu)
        XCTAssertEqual(menu.items.prefix(4).map { $0.badge?.stringValue }, ["…", "…", "…", nil])

        menu.delegate?.menuWillOpen?(menu)
        await waitUntil { menu.items.first?.badge?.itemCount == 2 }

        XCTAssertEqual(menu.items.prefix(4).map { $0.badge?.itemCount }, [2, 2, 8, nil])
        XCTAssertEqual(menu.items.first { $0.title == "Projects" }?.badge?.itemCount, 2)
        let first = await api.fetches
        let second = await secondAPI.fetches
        XCTAssertEqual((first + second).sorted(), ["list1", "list2", "list3", "list4"])
    }

    func testCompletedDrawsTheLatestAndFindsTheRest() async throws {
        for index in 0..<250 {
            await api.addElsewhere("done \(index)", in: "list1", updated: String(format: "2026-11-01T%02d:%02d:00.000Z", index / 60, index % 60))
        }
        let (state, page) = try await makePage(showing: .completed)

        var rows = try rowTexts(page)
        XCTAssertEqual(rows.count, 201)
        XCTAssertTrue(rows[0].contains("done 249"))
        XCTAssertNotNil(showOlder(page))

        state.primaryPane.searchText = "done 7"
        await waitUntil { (try? self.rowTexts(page))?.count == 11 }
        rows = try rowTexts(page)
        XCTAssertTrue(rows.contains { $0.contains("done 7") }, "older than the ones drawn")
        XCTAssertNil(showOlder(page), "all of them are there")
    }

    private func showOlder(_ page: TaskListAppKitViewController) -> NSButton? {
        _ = try? rowTexts(page)
        return subviews(NSButton.self, in: page.view).first { $0.title == "Show Older" }
    }

    func testShowOlderAddsTwoHundredUntilTheViewIsReopened() async throws {
        for index in 0..<450 {
            await api.addElsewhere("done \(index)", in: "list1", updated: String(format: "2026-11-01T%02d:%02d:00.000Z", index / 60, index % 60))
        }
        let (state, page) = try await makePage(showing: .completed)
        let outline = try XCTUnwrap(subviews(TaskListOutlineView.self, in: page.view).first)
        XCTAssertEqual(outline.numberOfRows, 201)
        outline.scrollRowToVisible(200)
        let offset = outline.visibleRect.minY

        try XCTUnwrap(showOlder(page)).performClick(nil)
        XCTAssertEqual(outline.numberOfRows, 401)
        XCTAssertEqual(outline.visibleRect.minY, offset, accuracy: 1, "the list stays where it was")
        // A change elsewhere keeps them.
        await state.toggleTask(try XCTUnwrap(state.tasks.first { $0.id == "done 449" }))
        await waitUntil { outline.numberOfRows == 401 }
        XCTAssertEqual(outline.numberOfRows, 401)

        try XCTUnwrap(showOlder(page)).performClick(nil)
        let all = state.tasks.count
        XCTAssertGreaterThan(all, 400)
        XCTAssertEqual(outline.numberOfRows, all, "no row to show more")

        await state.selectView(FixedView.today.id)
        await waitUntil { outline.numberOfRows < 200 }
        await state.selectView(FixedView.completed.id)
        await waitUntil { outline.numberOfRows == 201 }
        XCTAssertEqual(outline.numberOfRows, 201)

        // The popover closes and opens again.
        try XCTUnwrap(showOlder(page)).performClick(nil)
        page.viewDidDisappear()
        XCTAssertEqual(outline.numberOfRows, 201)
    }

    func testHeadingsAndRowsChangeAtMidnight() async throws {
        final class Clock: @unchecked Sendable { var now = Date() }
        let clock = Clock()
        let (state, page) = try await makePage(showing: .today, currentDate: { clock.now })
        XCTAssertEqual(try rowTexts(page).first, ["Today"])
        let outline = try XCTUnwrap(subviews(TaskListOutlineView.self, in: page.view).first)
        let row = try XCTUnwrap(outline.view(atColumn: 0, row: 1, makeIfNecessary: true))

        clock.now = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: clock.now))
        state.rebuildViews()

        await waitUntil { (try? self.rowTexts(page))?.first == ["Overdue"] }
        XCTAssertEqual(try rowTexts(page).count, 3)
        XCTAssertFalse(outline.view(atColumn: 0, row: 1, makeIfNecessary: true) === row, "its date reads differently now")
    }

    func testSavingATaskDeletedElsewhereSaysTheSameAsInAList() async throws {
        var messages: [String?] = []
        // The list first: the view would be restored at the next launch.
        for view in [nil, FixedView.today] {
            await api.addElsewhere("gone", in: "list1", updated: "2026-12-01T10:00:00.000Z", isCompleted: false, dueDate: Date())
            let (state, page) = try await makePage(showing: view)
            XCTAssertEqual(state.fixedView(in: state.primaryPane), view)
            page.presentTaskDetail(for: try XCTUnwrap(state.tasks.first { $0.id == "gone" }))
            let editor = try XCTUnwrap(page.detailController)
            await api.deleteElsewhere("gone", in: "list1")
            await state.refreshTasks()

            editor.titleField.stringValue = "Typed"
            editor.saveTask()
            await waitUntil { state.errorMessage != nil }
            messages.append(state.errorMessage)
            window?.close()
        }
        XCTAssertNotNil(messages[0])
        XCTAssertEqual(messages[0], messages[1])
    }

    /// Two views are not the same place, though neither is a list.
    func testARefusedTaskStaysOutOfAnotherView() async throws {
        let (state, page) = try await makePage(showing: .today)
        let quickAdd = try XCTUnwrap(subviews(TaskQuickAddView.self, in: page.view).first)
        await api.failWrite(startingWith: "create list1", with: APIError.serverError(400, "Refused"))
        await api.pause(beforeWrite: 1)
        quickAdd.onCommit?(TaskQuickAddDraft(title: "Pay rent"))
        await waitUntil { [api] in await api!.isPaused }
        await state.selectView(FixedView.all.id)
        await api.resume()
        await waitUntil { state.errorMessage != nil }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(quickAdd.isEmpty)

        await state.selectView(FixedView.today.id)
        await waitUntil { !quickAdd.isEmpty }
    }

    // MARK: - The pause after a click

    private func circle(_ title: String, in page: TaskListAppKitViewController) -> NSButton? {
        subviews(NSButton.self, in: page.view).first { ["Mark \(title) complete", "Mark \(title) incomplete"].contains($0.toolTip ?? "") }
    }

    /// A ticked task leaves Today at once in the model, and an undated
    /// subtask was never in it: undoing must still find both.
    func testASecondClickUndoesInEveryView() async throws {
        await api.addElsewhere("parent", in: "list1", updated: "2026-12-01T10:00:00.000Z", isCompleted: false, dueDate: Date())
        await api.addElsewhere("hidden child", in: "list1", updated: "2026-12-01T10:00:00.000Z", isCompleted: false, parent: "parent")
        await api.addElsewhere("finished", in: "list1", updated: "2026-12-01T10:00:00.000Z")
        for view in FixedView.allCases {
            let (state, page) = try await makePage(showing: view)
            try XCTUnwrap(subviews(TaskListContentView.self, in: page.view).first).settleDelay = 60
            let title = view == .completed ? "finished" : "parent"
            let ids = view == .completed ? ["finished"] : ["parent", "hidden child"]
            let before = state.tasks(in: "list1").filter { ids.contains($0.id) }.map(\.isCompleted)

            try XCTUnwrap(circle(title, in: page)).performClick(nil)
            await waitUntil { state.tasks(in: "list1").filter { ids.contains($0.id) }.map(\.isCompleted) == before.map { !$0 } }
            try XCTUnwrap(circle(title, in: page)).performClick(nil)
            await waitUntil { state.tasks(in: "list1").filter { ids.contains($0.id) }.map(\.isCompleted) == before }
            await state.waitForPendingEditSync()

            XCTAssertEqual(state.tasks(in: "list1").filter { ids.contains($0.id) }.map(\.isCompleted), before, view.name)
            await waitUntil { await self.api.serverTasks(in: "list1").filter { ids.contains($0.id) }.map(\.isCompleted) == before }
            let atGoogle = await api.serverTasks(in: "list1").filter { ids.contains($0.id) }.map(\.isCompleted)
            XCTAssertEqual(atGoogle, before, view.name)
            window?.close()
        }
    }

    func testShowOlderDoesNotWait() async throws {
        for index in 0..<250 {
            await api.addElsewhere("done \(index)", in: "list1", updated: String(format: "2026-11-01T%02d:%02d:00.000Z", index / 60, index % 60))
        }
        let (_, page) = try await makePage(showing: .completed)
        try XCTUnwrap(subviews(TaskListContentView.self, in: page.view).first).settleDelay = 60
        let outline = try XCTUnwrap(subviews(TaskListOutlineView.self, in: page.view).first)
        XCTAssertNotNil(showOlder(page))
        outline.scrollRowToVisible(0)
        try XCTUnwrap(circle("done 249", in: page)).performClick(nil)
        try XCTUnwrap(showOlder(page)).performClick(nil)
        XCTAssertGreaterThan(outline.numberOfRows, 201)
    }

    func testAnotherViewDoesNotWait() async throws {
        await api.addElsewhere("due", in: "list1", updated: "2026-12-01T10:00:00.000Z", isCompleted: false, dueDate: Date())
        await api.addElsewhere("undated", in: "list1", updated: "2026-12-01T10:00:00.000Z", isCompleted: false)
        let (state, page) = try await makePage(showing: .today)
        try XCTUnwrap(subviews(TaskListContentView.self, in: page.view).first).settleDelay = 60
        try XCTUnwrap(circle("due", in: page)).performClick(nil)

        await state.selectView(FixedView.all.id)

        await waitUntil { self.circle("undated", in: page) != nil }
        XCTAssertNotNil(circle("undated", in: page))
        XCTAssertNil(circle("due", in: page))
    }

    // MARK: - Selected tasks

    private func press(_ keyCode: UInt16, _ characters: String, in outline: TaskListOutlineView) throws {
        outline.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: outline.window?.windowNumber ?? 0, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        )))
    }

    /// Today with t2 and "due" of one account, p1 of the other, and a third
    /// task that is already done elsewhere in the list.
    private func makeSelection() async throws -> (AppState, TaskListAppKitViewController, TaskListContentView, TaskListOutlineView) {
        await api.addElsewhere("due", in: "list1", updated: "2026-12-01T10:00:00.000Z", isCompleted: false, dueDate: Date())
        let (state, page) = try await makePage(showing: .today)
        let content = try XCTUnwrap(subviews(TaskListContentView.self, in: page.view).first)
        let outline = try XCTUnwrap(subviews(TaskListOutlineView.self, in: page.view).first)
        window?.makeFirstResponder(outline)
        return (state, page, content, outline)
    }

    private func open(_ state: AppState) -> [String] {
        ["list1", "list3"].flatMap { state.tasks(in: $0) }.filter { !$0.isCompleted && ["t2", "due", "p1"].contains($0.id) }.map(\.id).sorted()
    }

    func testSpaceInAViewWaitsAndASecondSpaceUndoes() async throws {
        let (state, _, content, outline) = try await makeSelection()
        content.settleDelay = 60
        for ids in [["t2"], ["t2", "p1"]] {
            content.selectTasks(withIDs: ids)
            try press(49, " ", in: outline)
            await waitUntil { self.open(state) == ["due", "p1", "t2"].filter { !ids.contains($0) } }
            XCTAssertEqual(open(state), ["due", "p1", "t2"].filter { !ids.contains($0) })
            XCTAssertEqual(Set(content.selectedTasks.map(\.id)), Set(ids), "the rows wait")
            try press(49, " ", in: outline)
            await waitUntil { self.open(state) == ["due", "p1", "t2"] }
            XCTAssertEqual(open(state), ["due", "p1", "t2"])
            await state.waitForPendingEditSync()
        }
    }

    func testSpaceInAViewSelectsTheNextTaskAfterThePause() async throws {
        let (state, _, content, outline) = try await makeSelection()
        content.settleDelay = 0.05
        let shown = (0..<outline.numberOfRows).compactMap { content.task(atRow: $0)?.id }
        content.selectTasks(withIDs: [shown[0]])
        try press(49, " ", in: outline)
        await waitUntil { content.selectedTasks.map(\.id) == [shown[1]] }
        XCTAssertEqual(content.selectedTasks.map(\.id), [shown[1]])
        await state.waitForPendingEditSync()
    }

    /// Undoing brings back only what the first press changed.
    func testUndoLeavesTasksThatWereAlreadyDone() async throws {
        let (state, page) = try await makePage()
        let content = try XCTUnwrap(subviews(TaskListContentView.self, in: page.view).first)
        let outline = try XCTUnwrap(subviews(TaskListOutlineView.self, in: page.view).first)
        await state.toggleTask(try XCTUnwrap(state.tasks.first { $0.id == "t3" }))
        await state.waitForPendingEditSync()
        content.onToggleCompletedSection?()
        await waitUntil { (0..<outline.numberOfRows).contains { content.task(atRow: $0)?.id == "t3" } }
        content.settleDelay = 60
        window?.makeFirstResponder(outline)
        content.selectTasks(withIDs: ["t1", "t2", "t3"])
        XCTAssertEqual(content.selectedTasks.count, 3)

        try press(49, " ", in: outline)
        await waitUntil { state.tasks.allSatisfy(\.isCompleted) }
        XCTAssertTrue(state.tasks.allSatisfy(\.isCompleted))
        try press(49, " ", in: outline)
        await waitUntil { state.tasks.filter(\.isCompleted).map(\.id) == ["t3"] }
        XCTAssertEqual(state.tasks.filter(\.isCompleted).map(\.id), ["t3"], "with the subtask the first press ticked")
    }

    func testDeleteInAViewAsksAndIsDroppedInAnother() async throws {
        let (state, _, content, outline) = try await makeSelection()
        content.selectTasks(withIDs: ["t2", "p1"])
        try press(51, "\u{7f}", in: outline)
        XCTAssertEqual(state.alerts.current?.title, "Delete 2 tasks?")
        await state.selectView(FixedView.scheduled.id)
        state.alerts.answer(.init(title: "Delete", role: .destructive))
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(open(state), ["due", "p1", "t2"])

        await state.selectView(FixedView.today.id)
        await waitUntil { content.selectedTasks.isEmpty && outline.numberOfRows > 0 }
        content.selectTasks(withIDs: ["t2", "p1"])
        try press(51, "\u{7f}", in: outline)
        state.alerts.answer(.init(title: "Delete", role: .destructive))
        await waitUntil { self.open(state) == ["due"] }
        XCTAssertEqual(open(state), ["due"])
        await state.waitForPendingEditSync()
    }

    /// Completed has no add field, before and after several are selected.
    func testTheSelectionBarInCompleted() async throws {
        for id in ["done 1", "done 2"] { await api.addElsewhere(id, in: "list1", updated: "2026-12-01T10:00:00.000Z") }
        let (_, page) = try await makePage(showing: .completed)
        let content = try XCTUnwrap(subviews(TaskListContentView.self, in: page.view).first)
        let bar = try XCTUnwrap(subviews(TaskSelectionBar.self, in: page.view).first)
        XCTAssertTrue(page.isQuickAddHidden)
        XCTAssertTrue(bar.isHiddenOrHasHiddenAncestor)
        content.selectTasks(withIDs: ["done 1", "done 2"])
        XCTAssertFalse(bar.isHiddenOrHasHiddenAncestor)
        content.selectTasks(withIDs: [])
        XCTAssertTrue(bar.isHiddenOrHasHiddenAncestor)
        XCTAssertTrue(page.isQuickAddHidden)
    }

    /// A pinned popover stays open overnight, with nothing to draw it again.
    func testAListNamesTheNewDayAtMidnight() async throws {
        let zone = NSTimeZone.default
        defer { NSTimeZone.default = zone }
        // Starts where it is past 22:00 and goes two hours east, which is the
        // next day. Counted from this Mac's own zone, midnight can be further
        // away than time zones go (18 hours from GMT).
        let hourInGMT = Int(Date().timeIntervalSince1970) / 3600 % 24
        let offset = hourInGMT < 10 ? -2 - hourInGMT : 22 - hourInGMT
        NSTimeZone.default = try XCTUnwrap(TimeZone(secondsFromGMT: offset * 3600))
        let (_, page) = try await makePage()
        XCTAssertTrue(try rowTexts(page).contains { $0.contains("Today") })
        NSTimeZone.default = try XCTUnwrap(TimeZone(secondsFromGMT: (offset + 2) * 3600))

        NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)

        await waitUntil { (try? self.rowTexts(page).contains { $0.contains("Today") }) == false }
        XCTAssertFalse(try rowTexts(page).contains { $0.contains("Today") })
    }
}
