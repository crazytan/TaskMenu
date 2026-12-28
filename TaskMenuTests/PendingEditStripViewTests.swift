import AppKit
import XCTest
@testable import TaskMenu

/// The offline queue's strip in the popover, and the Review flow behind its
/// button, in a window that is never shown.
@MainActor
final class PendingEditStripViewTests: OfflineEditTestCase {
    private var window: NSWindow?

    override func tearDown() async throws {
        window?.close()
        window = nil
        try await super.tearDown()
    }

    private func host(_ state: AppState) -> TaskPopoverViewController {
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
        window.layoutIfNeeded()
        self.window = window
        return popover
    }

    private func allSubviews(of view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap { allSubviews(of: $0) }
    }

    private func button(_ title: String, in popover: TaskPopoverViewController) -> NSButton? {
        allSubviews(of: popover.view).compactMap { $0 as? NSButton }.first { $0.title == title }
    }

    private func label(_ text: String, in popover: TaskPopoverViewController) -> NSTextField? {
        allSubviews(of: popover.view).compactMap { $0 as? NSTextField }.first { $0.stringValue == text }
    }

    private func rename(_ id: String, to title: String, in state: AppState) async throws {
        var task = try XCTUnwrap(liveTask(id, in: state))
        task.title = title
        await state.updateTask(task)
    }

    /// Two renames, both changed on another device meanwhile.
    private func makeTwoConflicts() async throws -> AppState {
        let state = await makeOfflineState()
        try await rename("t2", to: "Call Sam back", in: state)
        try await rename("t3", to: "Book trains", in: state)
        await api.editElsewhere("t2", in: "list1", title: "Email Sam")
        await api.editElsewhere("t3", in: "list1", title: "Book a hotel")
        await goOnline(state)
        XCTAssertEqual(state.pendingEditConflicts.count, 2)
        return state
    }

    func testTheStripAppearsWithTheFirstQueuedEditAndGoesOnceSynced() async throws {
        let state = await makeOfflineState()
        let popover = host(state)
        XCTAssertNil(label("Offline. 1 change will sync when you're back online.", in: popover))

        try await rename("t2", to: "Call Sam back", in: state)
        await waitUntil {
            await MainActor.run { self.label("Offline. 1 change will sync when you're back online.", in: popover) != nil }
        }
        XCTAssertNotNil(label("Offline. 1 change will sync when you're back online.", in: popover))
        XCTAssertNil(button("Review", in: popover))

        await goOnline(state)
        await waitUntil {
            await MainActor.run { self.label("Offline. 1 change will sync when you're back online.", in: popover) == nil }
        }
        XCTAssertNil(label("Offline. 1 change will sync when you're back online.", in: popover))
    }

    func testReviewAsksAboutEachConflictAndAppliesTheAnswers() async throws {
        let state = try await makeTwoConflicts()
        let popover = host(state)
        var asked: [String] = []
        popover.askAboutConflict = { content in
            asked.append(content.messageText)
            return asked.count == 1
        }

        try XCTUnwrap(button("Review", in: popover)).performClick(nil)
        await waitUntil { await MainActor.run { state.pendingEditConflicts.isEmpty && state.pendingEditCount == 0 } }

        XCTAssertEqual(asked, [
            "“Call Sam back” was changed on another device",
            "“Book trains” was changed on another device",
        ])
        let titles = await api.serverTasks(in: "list1").filter { ["t2", "t3"].contains($0.id) }.map(\.title)
        XCTAssertEqual(Set(titles), ["Call Sam back", "Book a hotel"])
        await waitUntil { await MainActor.run { self.button("Review", in: popover) == nil } }
        XCTAssertNil(button("Review", in: popover))
    }

    func testLaterStopsTheReviewAndKeepsTheConflicts() async throws {
        let state = try await makeTwoConflicts()
        let popover = host(state)
        var questions = 0
        popover.askAboutConflict = { _ in
            questions += 1
            return nil
        }

        try XCTUnwrap(button("Review", in: popover)).performClick(nil)
        await waitUntil { await MainActor.run { questions > 0 } }

        XCTAssertEqual(questions, 1)
        XCTAssertEqual(state.pendingEditConflicts.count, 2)
        XCTAssertNotNil(button("Review", in: popover))
    }

    func testAWaitingSignOutCanBeCancelledFromTheStrip() async throws {
        let state = await makeOfflineState()
        try await rename("t2", to: "Call Sam back", in: state)
        await state.signOutAfterSync()
        await state.waitForPendingEditSync()
        let popover = host(state)

        try XCTUnwrap(button("Cancel Sign Out", in: popover)).performClick(nil)

        XCTAssertNil(state.pendingSignOut)
        XCTAssertEqual(state.pendingEditCount, 1)
    }

    /// The error strip has one line at the popover's normal width.
    func testSyncMessagesAreNotCutOff() async throws {
        let state = await makeOfflineState()
        let popover = host(state)
        for message in [
            "Not signed out: review conflicts first.",
            "Not signed out: Google can’t save changes now.",
            AppState.syncDelayedMessage,
        ] {
            state.errorMessage = message
            await waitUntil { await MainActor.run { self.label(message, in: popover) != nil } }
            window?.layoutIfNeeded()
            let label = try XCTUnwrap(label(message, in: popover))
            let needed = (message as NSString).size(withAttributes: [.font: try XCTUnwrap(label.font)]).width
            XCTAssertGreaterThanOrEqual(label.frame.width, needed, message)
        }
    }

    func testDisconnectingReplacesTheListWithItsState() async throws {
        let answer = DispatchSemaphore(value: 0)
        MockURLProtocol.requestHandler = { request in
            answer.wait()
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data())
        }
        defer { MockURLProtocol.reset() }
        let state = makeState()
        await state.loadTaskLists()
        let popover = host(state)

        let disconnect = Task { await state.disconnectGoogleAccount() }
        await waitUntil { await MainActor.run { self.label("Disconnecting…", in: popover) != nil } }
        XCTAssertNotNil(label("Disconnecting…", in: popover))
        XCTAssertTrue(popover.children.isEmpty, "no list to edit")

        answer.signal()
        await disconnect.value
        await waitUntil { await MainActor.run { self.button("Sign in with Google", in: popover) != nil } }
        XCTAssertNotNil(button("Sign in with Google", in: popover))
    }

    /// Nothing is queued, only a request in flight.
    func testASignOutWaitingForARequestInFlightCanBeCancelled() async throws {
        let state = makeState()
        await state.loadTaskLists()
        let popover = host(state)
        await api.pause(beforeWrite: 1)
        let updating = Task { try await self.rename("t2", to: "Call Sam back", in: state) }
        await waitUntil { [api] in await api!.isPaused }
        let signOut = Task { await state.signOutAfterSync(disconnecting: true) }
        await waitUntil { await MainActor.run { self.button("Cancel Disconnect", in: popover) != nil } }

        try XCTUnwrap(button("Cancel Disconnect", in: popover)).performClick(nil)
        await api.resume()
        try await updating.value
        await signOut.value

        XCTAssertTrue(state.isSignedIn)
        XCTAssertNil(state.pendingSignOut)
    }

    // MARK: Another account's edits

    /// The question shows while the popover is open, comes back when it is
    /// reopened, and Escape keeps the edits.
    func testTheQuestionAboutAnotherAccountsEditsStaysUntilAnswered() async throws {
        var queue = PendingEditQueue()
        queue.enqueue(.delete(listID: "list1", task: Self.task("t2", "Call Sam")))
        editStore.snapshot = PendingEditSnapshot(accountEmail: "me@example.com", queue: queue, conflicts: [])
        try? keychain.deleteAll()
        let state = makeState()
        let popover = host(state)
        popover.viewWillAppear()
        await state.completeSignIn(profile: GoogleAccountProfile(email: "someone.else@example.com"))
        await waitUntil { await MainActor.run { state.alerts.current != nil } }
        XCTAssertEqual(state.alerts.current?.title, "Delete 1 unsynced change?")

        popover.viewDidDisappear()
        XCTAssertNil(state.alerts.current)
        XCTAssertNotNil(state.otherAccountEdits, "closing the popover is no answer")
        popover.viewWillAppear()
        XCTAssertNotNil(state.alerts.current)

        state.alerts.cancel()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(state.alerts.current)
        XCTAssertNil(state.otherAccountEdits)
        XCTAssertFalse(state.isSignedIn)
        XCTAssertEqual(editStore.snapshot?.queue.count, 1)
    }

}
