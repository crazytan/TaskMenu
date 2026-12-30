import AppKit
import XCTest
@testable import TaskMenu

/// Notes and a scheduled date in the add-task field, and tasks added with them.
@MainActor
final class TaskQuickAddDetailsTests: OfflineEditTestCase {
    private var window: NSWindow?

    override func tearDown() async throws {
        window?.close()
        window = nil
        try await super.tearDown()
    }

    // MARK: - Helpers

    /// In a window that is never on screen, at the narrowest pane's width.
    private func hosted(_ view: NSView, width: CGFloat = TaskMenuMetrics.popoverWidth) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: TaskMenuMetrics.signedInPopoverHeight),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let host = NSView()
        window.contentView = host
        host.addSubview(view)
        NSLayoutConstraint.activate([
            host.widthAnchor.constraint(equalToConstant: width),
            host.heightAnchor.constraint(equalToConstant: TaskMenuMetrics.signedInPopoverHeight),
            view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: host.bottomAnchor)
        ])
        window.layoutIfNeeded()
        self.window = window
        return window
    }

    private func descendants<View: NSView>(of type: View.Type, in view: NSView) -> [View] {
        view.subviews.flatMap { subview in
            (subview as? View).map { [$0] + descendants(of: type, in: subview) } ?? descendants(of: type, in: subview)
        }
    }

    private func titleField(in view: NSView) throws -> TaskMenuTextField {
        try XCTUnwrap(descendants(of: TaskMenuTextField.self, in: view).first { $0.accessibilityLabel() == "Add a task" })
    }

    private func type(_ text: String, in view: NSView) throws {
        let field = try titleField(in: view)
        field.stringValue = text
        field.onChange?(text)
    }

    private func pressReturn(in view: NSView) throws {
        let field = try titleField(in: view)
        XCTAssertTrue(field.sendAction(field.action, to: field.target))
    }

    /// The list page of a signed-in popover, and its add-task field.
    private func hostedList(_ state: AppState) throws -> (TaskListAppKitViewController, TaskQuickAddView) {
        let list = TaskListAppKitViewController(appState: state, pane: state.primaryPane, onOpenSettings: {}, onRequestClose: {})
        let window = hosted(list.view)
        list.view.topAnchor.constraint(equalTo: try XCTUnwrap(window.contentView).topAnchor).isActive = true
        window.layoutIfNeeded()
        return (list, try XCTUnwrap(descendants(of: TaskQuickAddView.self, in: list.view).first))
    }

    private let tomorrow = TaskQuickAddDateChoice.tomorrow.date()

    // MARK: - The field

    func testTheButtonsShowOnceSomethingIsTyped() throws {
        let quickAdd = TaskQuickAddView()
        _ = hosted(quickAdd)
        XCTAssertTrue(quickAdd.dateButton.isHidden)
        XCTAssertTrue(quickAdd.notesButton.isHidden)

        try type("Pick up the parcel", in: quickAdd)
        XCTAssertFalse(quickAdd.dateButton.isHidden)
        XCTAssertFalse(quickAdd.notesButton.isHidden)

        try type("", in: quickAdd)
        XCTAssertTrue(quickAdd.dateButton.isHidden)
        XCTAssertTrue(quickAdd.notesButton.isHidden)
    }

    func testReturnAddsTheTitleAloneAsBefore() throws {
        let quickAdd = TaskQuickAddView()
        _ = hosted(quickAdd)
        var added: [TaskQuickAddDraft] = []
        quickAdd.onCommit = { added.append($0) }

        try type("  Buy stamps ", in: quickAdd)
        try pressReturn(in: quickAdd)

        XCTAssertEqual(added, [TaskQuickAddDraft(title: "Buy stamps")])
    }

    func testTheMenuSetsTheDateAndTheTaskCarriesIt() throws {
        let quickAdd = TaskQuickAddView()
        _ = hosted(quickAdd)
        var added: [TaskQuickAddDraft] = []
        quickAdd.onCommit = { added.append($0) }
        try type("Pick up the parcel", in: quickAdd)

        let now = Date()
        let menu = quickAdd.dateMenu(now: now)
        XCTAssertEqual(menu.items.map(\.title), ["Today", "Tomorrow", "Next Week", "", "Pick a Date…"])
        menu.performActionForItem(at: 1)
        let date = TaskQuickAddDateChoice.tomorrow.date(from: now)
        XCTAssertEqual(quickAdd.dueDate, date)
        XCTAssertEqual(quickAdd.dateMenu(now: now).items.map(\.state), [.off, .on, .off, .off, .off])
        XCTAssertTrue(quickAdd.dateButton.isHidden, "the date takes its place")
        XCTAssertFalse(quickAdd.dateChip.isHidden)

        quickAdd.toggleNotes()
        quickAdd.notesTextView.string = "Bring an ID\n"
        try pressReturn(in: quickAdd)

        XCTAssertEqual(added, [TaskQuickAddDraft(title: "Pick up the parcel", notes: "Bring an ID", dueDate: date)])
        XCTAssertTrue(quickAdd.isEmpty, "the next task starts without them")
        XCTAssertFalse(quickAdd.isShowingNotes)
        XCTAssertTrue(quickAdd.dateChip.isHidden)
    }

    /// Whole days in the user's calendar, also when the clocks change.
    func testTheQuickDatesAreWholeDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Paris"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 10, day: 24, hour: 23, minute: 30)))
        let days = TaskQuickAddDateChoice.allCases.map { choice in
            calendar.dateComponents([.month, .day, .hour], from: choice.date(from: now, calendar: calendar))
        }
        XCTAssertEqual(days, [
            DateComponents(month: 10, day: 24, hour: 0),
            DateComponents(month: 10, day: 25, hour: 0),
            DateComponents(month: 10, day: 31, hour: 0)
        ])
    }

    func testTheDateCanBeRemoved() throws {
        let quickAdd = TaskQuickAddView()
        _ = hosted(quickAdd)
        try type("Buy stamps", in: quickAdd)
        quickAdd.setDueDate(TaskQuickAddDateChoice.today.date())
        XCTAssertEqual(quickAdd.dateChip.title, "Today")

        quickAdd.dateChip.removeButton.performClick(nil)

        XCTAssertNil(quickAdd.dueDate)
        XCTAssertTrue(quickAdd.dateChip.isHidden)
        XCTAssertFalse(quickAdd.dateButton.isHidden)
    }

    func testTheCalendarSetsTheDate() throws {
        let quickAdd = TaskQuickAddView()
        let window = hosted(quickAdd)
        let host = try XCTUnwrap(window.contentView)
        quickAdd.calendarHost = { host }
        try type("Pay rent", in: quickAdd)

        quickAdd.openCalendar()
        window.layoutIfNeeded()
        let picker = try XCTUnwrap(quickAdd.calendarOverlay?.picker)
        XCTAssertTrue(host.bounds.contains(picker.convert(picker.bounds, to: host)), "fits the popover")

        let day = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 40, to: Calendar.current.startOfDay(for: Date())))
        picker.dateValue = day
        picker.sendAction(picker.action, to: picker.target)

        XCTAssertEqual(quickAdd.dueDate, day)
        XCTAssertNil(quickAdd.calendarOverlay)
        XCTAssertNil(picker.window, "the calendar is gone")
    }

    func testOpeningTheNotesMovesTheKeyboardAndAddsNothing() throws {
        let quickAdd = TaskQuickAddView()
        let window = hosted(quickAdd)
        quickAdd.onCommit = { _ in XCTFail("added too early") }
        window.makeFirstResponder(try titleField(in: quickAdd))
        try type("Pick up the parcel", in: quickAdd)

        quickAdd.notesButton.performClick(nil)

        XCTAssertTrue(quickAdd.isShowingNotes)
        XCTAssertTrue(window.firstResponder === quickAdd.notesTextView)
    }

    func testTheNotesButtonNeverHidesTypedNotes() throws {
        let quickAdd = TaskQuickAddView()
        _ = hosted(quickAdd)
        try type("Pick up the parcel", in: quickAdd)
        quickAdd.toggleNotes()
        quickAdd.notesTextView.string = "Bring an ID"
        quickAdd.toggleNotes()
        XCTAssertTrue(quickAdd.isShowingNotes)

        quickAdd.notesTextView.string = ""
        quickAdd.toggleNotes()
        XCTAssertFalse(quickAdd.isShowingNotes)
    }

    func testCommandReturnInTheNotesAddsTheTask() throws {
        let quickAdd = TaskQuickAddView()
        let window = hosted(quickAdd)
        var added: [TaskQuickAddDraft] = []
        quickAdd.onCommit = { added.append($0) }
        try type("Pick up the parcel", in: quickAdd)
        quickAdd.toggleNotes()
        quickAdd.notesTextView.string = "One\nTwo"
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36
        ))

        window.makeFirstResponder(nil)
        _ = quickAdd.notesTextView.performKeyEquivalent(with: event)
        XCTAssertEqual(added, [], "only from the notes")

        window.makeFirstResponder(quickAdd.notesTextView)
        XCTAssertTrue(quickAdd.notesTextView.performKeyEquivalent(with: event))
        XCTAssertEqual(added, [TaskQuickAddDraft(title: "Pick up the parcel", notes: "One\nTwo")])
    }

    /// Coming back from the notes or the date must not select the title: the
    /// next key would replace it.
    func testTheCaretGoesAfterTheTitle() async throws {
        let quickAdd = TaskQuickAddView()
        let window = hosted(quickAdd)
        try type("Pick up", in: quickAdd)
        window.makeFirstResponder(nil)

        quickAdd.focusField()

        let field = try titleField(in: quickAdd)
        await waitUntil { await MainActor.run { field.currentEditor() != nil } }
        XCTAssertEqual(field.currentEditor()?.selectedRange, NSRange(location: 7, length: 0))
    }

    func testEscapeClearsTheDraftBeforeItCloses() throws {
        let quickAdd = TaskQuickAddView()
        _ = hosted(quickAdd)
        var closes = 0
        quickAdd.onEscapeWithEmptyField = { closes += 1 }
        quickAdd.setDueDate(tomorrow)
        let field = try titleField(in: quickAdd)

        field.onEscape?()
        XCTAssertNil(quickAdd.dueDate)
        XCTAssertEqual(closes, 0)

        field.onEscape?()
        XCTAssertEqual(closes, 1)
    }

    func testTheDateLeavesTheTitleItsRoom() throws {
        let quickAdd = TaskQuickAddView()
        let window = hosted(quickAdd)
        try type("Pick up the parcel", in: quickAdd)
        let height = quickAdd.frame.height
        // The longest text the chip shows: a date, not a word.
        quickAdd.setDueDate(Date().addingTimeInterval(30 * 86_400))
        window.layoutIfNeeded()

        XCTAssertGreaterThan(try titleField(in: quickAdd).frame.width, 110)
        XCTAssertEqual(quickAdd.frame.width, TaskMenuMetrics.popoverWidth)
        XCTAssertEqual(quickAdd.frame.height, height, accuracy: 2, "the list above stays put")
    }

    func testARefusedTaskGoesBackUnlessTheNextOneIsStarted() throws {
        let quickAdd = TaskQuickAddView()
        _ = hosted(quickAdd)
        let draft = TaskQuickAddDraft(title: "Pay rent", notes: "By bank", dueDate: tomorrow)
        var added: [TaskQuickAddDraft] = []
        quickAdd.onCommit = { added.append($0) }

        quickAdd.restore(draft)
        XCTAssertTrue(quickAdd.isShowingNotes)
        try pressReturn(in: quickAdd)
        XCTAssertEqual(added, [draft])

        try type("Something new", in: quickAdd)
        quickAdd.restore(draft)
        XCTAssertEqual(try titleField(in: quickAdd).stringValue, "Something new")
    }

    // MARK: - In the list

    func testTheTaskReachesGoogleWithItsNotesAndDate() async throws {
        let state = makeState()
        await state.loadTaskLists()
        let (list, quickAdd) = try hostedList(state)
        try type("Pick up the parcel", in: quickAdd)
        quickAdd.setDueDate(tomorrow)
        quickAdd.notesTextView.string = "Bring an ID"

        try pressReturn(in: quickAdd)
        await waitUntil { await MainActor.run { state.tasks.contains { $0.title == "Pick up the parcel" } } }

        let server = await api.serverTasks(in: "list1")
        let task = try XCTUnwrap(server.first { $0.title == "Pick up the parcel" })
        XCTAssertEqual(task.notes, "Bring an ID")
        XCTAssertEqual(task.dueDate, tomorrow)
        withExtendedLifetime(list) {}
    }

    func testATaskGoogleRefusesGoesBackInTheField() async throws {
        let state = makeState()
        await state.loadTaskLists()
        let (list, quickAdd) = try hostedList(state)
        await api.failWrite(startingWith: "create list1", with: APIError.serverError(400, "Refused"))
        try type("Pay rent", in: quickAdd)
        quickAdd.setDueDate(tomorrow)

        try pressReturn(in: quickAdd)
        XCTAssertTrue(quickAdd.isEmpty)
        await waitUntil { await MainActor.run { !quickAdd.isEmpty } }

        XCTAssertEqual(try titleField(in: quickAdd).stringValue, "Pay rent")
        XCTAssertEqual(quickAdd.dueDate, tomorrow)
        XCTAssertNotNil(state.errorMessage)
        withExtendedLifetime(list) {}
    }

    /// The draft waits while the popover is closed, also overnight.
    func testTheChosenDayKeepsUpWithTheCalendar() async throws {
        let state = makeState()
        await state.loadTaskLists()
        let (list, quickAdd) = try hostedList(state)
        try type("Pay rent", in: quickAdd)
        quickAdd.setDueDate(TaskQuickAddDateChoice.today.date())
        quickAdd.dateChip.title = "Tomorrow"

        NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
        await waitUntil { await MainActor.run { quickAdd.dateChip.title == "Today" } }

        XCTAssertEqual(quickAdd.dateChip.title, "Today")
        withExtendedLifetime(list) {}
    }

    func testClosingThePopoverClosesTheCalendar() async throws {
        let state = makeState()
        await state.loadTaskLists()
        let list = TaskListAppKitViewController(appState: state, pane: state.primaryPane, onOpenSettings: {}, onRequestClose: {})
        let window = hosted(list.view)
        let quickAdd = try XCTUnwrap(descendants(of: TaskQuickAddView.self, in: list.view).first)
        try type("Pay rent", in: quickAdd)
        quickAdd.openCalendar()
        XCTAssertNotNil(quickAdd.calendarOverlay)

        list.viewDidDisappear()

        XCTAssertNil(quickAdd.calendarOverlay)
        let editor = try XCTUnwrap(titleField(in: quickAdd).currentEditor(), "reopening types in the field")
        XCTAssertEqual(editor.string, "Pay rent")
        XCTAssertEqual(editor.selectedRange, NSRange(location: 8, length: 0), "the next key replaces nothing")
        withExtendedLifetime(window) {}
    }

    // MARK: - Offline

    func testATaskAddedOfflineKeepsItsNotesDateAndReminder() async throws {
        let notifications = TestDueDateNotificationService()
        let state = makeState(notifications: notifications)
        state.dueDateNotificationsEnabled = true
        await state.loadTaskLists()
        await api.setOffline(true)
        monitor.send(false)

        let result = await state.addTask(title: "Water plants", notes: "Balcony too", dueDate: tomorrow)

        let added = try XCTUnwrap(result)
        XCTAssertEqual(added.notes, "Balcony too")
        XCTAssertEqual(added.dueDate, tomorrow)
        XCTAssertEqual(state.pendingEditCount, 1)
        await waitUntil { await notifications.latestSyncCall()?.tasks.contains { $0.id == added.id } == true }
        let reminders = await notifications.latestSyncCall()
        XCTAssertEqual(reminders?.tasks.first { $0.id == added.id }?.dueDate, tomorrow)

        await goOnline(state)

        let server = await api.serverTasks(in: "list1")
        let sent = try XCTUnwrap(server.first { $0.title == "Water plants" })
        XCTAssertEqual(sent.notes, "Balcony too")
        XCTAssertEqual(sent.dueDate, tomorrow)
        XCTAssertEqual(state.pendingEditCount, 0)
    }

    /// A refresh shows the task while the reply to its creation is lost: its
    /// notes and date must not make it look like another task.
    func testATaskWithDetailsWhoseReplyWasLostIsNotCreatedTwice() async throws {
        let state = makeState()
        await state.loadTaskLists()
        await api.loseReply(startingWith: "create list1 Water plants", hanging: true)
        let date = tomorrow
        let adding = Task { await state.addTask(title: "Water plants", notes: "Balcony too", dueDate: date) }
        await waitUntil { [api] in await api!.isPaused }
        await state.refreshTasks()

        await api.resume()
        let added = await adding.value
        XCTAssertEqual(added?.id, "srv-1")
        XCTAssertEqual(state.pendingEditCount, 0)
        await goOnline(state)

        let server = await api.serverTasks(in: "list1")
        XCTAssertEqual(server.filter { $0.title == "Water plants" }.map(\.id), ["srv-1"])
    }
}
