import XCTest
@testable import TaskMenu

/// The per-task "Waiting to sync" marker: which tasks and lists still have
/// a change on its way to Google, across the temporary-to-real id swap, and
/// how the row and the list picker show it.
@MainActor
final class PendingMarkerTests: OfflineEditTestCase {
    private func rename(_ id: String, to title: String, in state: AppState) async throws {
        var task = try XCTUnwrap(liveTask(id, in: state))
        task.title = title
        await state.updateTask(task)
    }

    // MARK: AppState

    func testAQueuedEditMarksOnlyItsTask() async throws {
        let state = await makeOfflineState()

        try await rename("t3", to: "Book flights to Lisbon", in: state)

        XCTAssertTrue(state.isPending(taskID: "t3"))
        XCTAssertFalse(state.isPending(taskID: "t1"))
        XCTAssertFalse(state.isPending(taskID: "t2"))
    }

    func testTheMarkerClearsWhenGoogleConfirms() async throws {
        let state = await makeOfflineState()
        try await rename("t3", to: "Book flights to Lisbon", in: state)

        await goOnline(state)

        XCTAssertFalse(state.isPending(taskID: "t3"))
    }

    func testATaskCreatedOfflineKeepsItsMarkerUnderItsRealID() async throws {
        let state = await makeOfflineState()
        let createdResult = await state.addTask(title: "Water plants")
        let created = try XCTUnwrap(createdResult)
        await state.moveTask(try XCTUnwrap(liveTask(created.id, in: state)), toParent: nil, after: "t1")
        XCTAssertTrue(state.isPending(taskID: created.id))

        await api.pause(beforeWrite: 2)
        await api.setOffline(false)
        monitor.send(true)
        await waitUntil { [api] in await api!.isPaused }

        XCTAssertTrue(state.isPending(taskID: "srv-1"), "the move is still on its way")
        XCTAssertFalse(state.isPending(taskID: created.id), "the temporary id is gone")

        await api.resume()
        await state.waitForPendingEditSync()
        XCTAssertFalse(state.isPending(taskID: "srv-1"))
    }

    func testAListCreatedOfflineIsPendingUntilGoogleCreatesIt() async throws {
        let state = await makeOfflineState()
        let listResult = await state.createTaskList(title: "Groceries")
        let list = try XCTUnwrap(listResult)
        _ = await state.addTask(title: "Eggs")

        XCTAssertTrue(state.isPending(listID: list.id))
        XCTAssertFalse(state.isPending(listID: "list1"))

        await api.pause(beforeWrite: 2)
        await api.setOffline(false)
        monitor.send(true)
        await waitUntil { [api] in await api!.isPaused }

        XCTAssertFalse(state.isPending(listID: "srv-list-1"), "the list exists; only its task waits")
        XCTAssertFalse(state.isPending(listID: list.id))

        await api.resume()
        await state.waitForPendingEditSync()
        XCTAssertFalse(state.isPending(listID: "srv-list-1"))
    }

    func testAConflictIsNotShownAsPending() async throws {
        let state = await makeOfflineState()
        try await rename("t1", to: "Buy oat milk", in: state)
        await api.editElsewhere("t1", in: "list1", title: "Buy soy milk")

        await goOnline(state)

        XCTAssertEqual(state.pendingEditConflicts.count, 1)
        XCTAssertFalse(state.isPending(taskID: "t1"), "Review shows it instead")
    }

    // MARK: Views

    private func hostedContentView() -> TaskListContentView {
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

    private func descendants(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap(descendants)
    }

    private func outline(in view: NSView) -> NSOutlineView? {
        descendants(of: view).compactMap { $0 as? NSOutlineView }.first
    }

    /// Each row's title, and whether it carries the "Waiting to sync" marker.
    private func rows(in outline: NSOutlineView) -> [(title: String, isMarked: Bool)] {
        (0..<outline.numberOfRows).compactMap { row in
            guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: true) else { return nil }
            let views = descendants(of: cell)
            let title = views.compactMap { $0 as? NSTextField }.first { !$0.stringValue.isEmpty }?.stringValue ?? ""
            let isMarked = views.contains {
                $0 is NSImageView && $0.accessibilityLabel() == PendingEditPresentation.pendingMarkerLabel
            }
            return (title, isMarked)
        }
    }

    func testAPendingRowShowsTheWaitingToSyncMarker() async throws {
        let state = await makeOfflineState()
        try await rename("t3", to: "Book flights to Lisbon", in: state)
        let content = hostedContentView()

        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])

        let renderedRows = rows(in: try XCTUnwrap(outline(in: content)))
        XCTAssertEqual(renderedRows.first { $0.title == "Book flights to Lisbon" }?.isMarked, true)
        XCTAssertEqual(renderedRows.first { $0.title == "Buy milk" }?.isMarked, false)
        XCTAssertEqual(renderedRows.first { $0.title == "Call Sam" }?.isMarked, false)
    }

    func testTheRowMarkerGoesAwayOnceSynced() async throws {
        let state = await makeOfflineState()
        try await rename("t3", to: "Book flights to Lisbon", in: state)
        let content = hostedContentView()
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])

        await goOnline(state)
        content.render(appState: state, showCompleted: false, expandedCompletedSubtaskParentIDs: [])

        let renderedRows = rows(in: try XCTUnwrap(outline(in: content)))
        XCTAssertEqual(renderedRows.first { $0.title == "Book flights to Lisbon" }?.isMarked, false)
    }

    func testTheListPickerMarksAListCreatedOffline() throws {
        let header = TaskListHeaderView()
        let host = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 60),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        host.contentView?.addSubview(header)
        header.frame = NSRect(x: 0, y: 0, width: 320, height: 40)

        header.render(
            listTitle: "Inbox",
            taskLists: [Self.list("list1", "Inbox"), Self.list("local-1", "Groceries")],
            selectedListID: "list1",
            sortOrder: .myOrder,
            isLoading: false,
            pendingListIDs: ["local-1"]
        )

        let popup = try XCTUnwrap(descendants(of: header).compactMap { $0 as? NSPopUpButton }.first)
        let items = try XCTUnwrap(popup.menu?.items)
        let groceries = try XCTUnwrap(items.first { $0.title == "Groceries" })
        let inbox = try XCTUnwrap(items.first { $0.title == "Inbox" })
        XCTAssertEqual(groceries.image?.accessibilityDescription, PendingEditPresentation.pendingMarkerLabel)
        XCTAssertNil(inbox.image)
        #if compiler(>=6.4)
        if #available(macOS 27.0, *) {
            XCTAssertEqual(groceries.preferredImageVisibility, .visible, "Hidden by default since macOS 27")
        }
        #endif
    }

    func testTheMarkerUsesTheAgreedSymbolAndLabel() {
        XCTAssertEqual(PendingEditPresentation.pendingMarkerSymbol, "icloud.and.arrow.up")
        XCTAssertEqual(PendingEditPresentation.pendingMarkerLabel, "Waiting to sync")
        XCTAssertNotNil(NSImage(systemSymbolName: PendingEditPresentation.pendingMarkerSymbol, accessibilityDescription: nil))
    }
}
