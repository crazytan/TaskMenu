import AppKit
import XCTest
@testable import TaskMenu

/// A scheduled date in the add-task field, and tasks added with one.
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

    func testTheDateButtonShowsOnceSomethingIsTyped() throws {
        let quickAdd = TaskQuickAddView()
        _ = hosted(quickAdd)
        XCTAssertTrue(quickAdd.dateButton.isHidden)

        try type("Pick up the parcel", in: quickAdd)
        XCTAssertFalse(quickAdd.dateButton.isHidden)

        try type("", in: quickAdd)
        XCTAssertTrue(quickAdd.dateButton.isHidden)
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

        try pressReturn(in: quickAdd)

        XCTAssertEqual(added, [TaskQuickAddDraft(title: "Pick up the parcel", dueDate: date)])
        XCTAssertTrue(quickAdd.isEmpty, "the next task starts without it")
        XCTAssertTrue(quickAdd.dateChip.isHidden)
    }

    /// A menu opened before midnight and used after it.
    func testTheMenuGoesByTheDayItIsUsed() throws {
        let quickAdd = TaskQuickAddView()
        _ = hosted(quickAdd)
        let calendar = Calendar.current
        let midnight = calendar.startOfDay(for: Date())
        var now = midnight.addingTimeInterval(-60)
        let menu = quickAdd.dateMenu(now: now)
        now = midnight.addingTimeInterval(60)

        menu.performActionForItem(at: 0)

        XCTAssertEqual(quickAdd.dueDate, midnight)
    }

    /// With the system's keyboard navigation on, Tab stops at them, as at the
    /// app's other buttons.
    func testTheDateButtonsTakeTheKeyboard() {
        let quickAdd = TaskQuickAddView()
        let buttons = [quickAdd.dateButton] + descendants(of: TaskMenuActionButton.self, in: quickAdd.dateChip)
        XCTAssertEqual(buttons.count, 3)
        XCTAssertTrue(buttons.allSatisfy { !$0.refusesFirstResponder })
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

    /// Coming back from the date must not select the title: the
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
        let draft = TaskQuickAddDraft(title: "Pay rent", dueDate: tomorrow)
        var added: [TaskQuickAddDraft] = []
        quickAdd.onCommit = { added.append($0) }

        quickAdd.restore(draft)
        try pressReturn(in: quickAdd)
        XCTAssertEqual(added, [draft])

        try type("Something new", in: quickAdd)
        quickAdd.restore(draft)
        XCTAssertEqual(try titleField(in: quickAdd).stringValue, "Something new")
    }

    // MARK: - In the list

    func testTheTaskReachesGoogleWithItsDate() async throws {
        let state = makeState()
        await state.loadTaskLists()
        let (list, quickAdd) = try hostedList(state)
        try type("Pick up the parcel", in: quickAdd)
        quickAdd.setDueDate(tomorrow)

        try pressReturn(in: quickAdd)
        await waitUntil { await MainActor.run { state.tasks.contains { $0.title == "Pick up the parcel" } } }

        let server = await api.serverTasks(in: "list1")
        let task = try XCTUnwrap(server.first { $0.title == "Pick up the parcel" })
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

    /// The pane may show another list by the time Google answers.
    func testARefusedTaskWaitsForItsOwnList() async throws {
        let state = makeState()
        await state.loadTaskLists()
        let (list, quickAdd) = try hostedList(state)
        await api.failWrite(startingWith: "create list1", with: APIError.serverError(400, "Refused"))
        try type("Pay rent", in: quickAdd)
        quickAdd.setDueDate(tomorrow)

        await api.pause(beforeWrite: 1)
        try pressReturn(in: quickAdd)
        await waitUntil { [api] in await api!.isPaused }
        await state.selectList("list2")
        await api.resume()
        await waitUntil { await MainActor.run { state.errorMessage != nil } }
        // Whatever still had to run for the refusal has.
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(quickAdd.isEmpty, "not in another list")

        await state.selectList("list1")
        await waitUntil { await MainActor.run { !quickAdd.isEmpty } }
        XCTAssertEqual(try titleField(in: quickAdd).stringValue, "Pay rent")
        XCTAssertEqual(quickAdd.dueDate, tomorrow)
        withExtendedLifetime(list) {}
    }

    func testNewTaskAndFilterCloseTheCalendar() async throws {
        let state = makeState()
        await state.loadTaskLists()
        let (list, quickAdd) = try hostedList(state)
        try type("Pay rent", in: quickAdd)

        for press in [list.focusQuickAdd, list.focusFilterField] {
            quickAdd.openCalendar()
            XCTAssertNotNil(quickAdd.calendarOverlay)
            press(nil)
            XCTAssertNil(quickAdd.calendarOverlay)
        }
        XCTAssertEqual(try titleField(in: quickAdd).stringValue, "Pay rent")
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

    func testATaskAddedOfflineKeepsItsDateAndReminder() async throws {
        let notifications = TestDueDateNotificationService()
        let state = makeState(notifications: notifications)
        state.dueDateNotificationsEnabled = true
        await state.loadTaskLists()
        await api.setOffline(true)
        monitor.send(false)

        let result = await state.addTask(title: "Water plants", dueDate: tomorrow)

        let added = try XCTUnwrap(result)
        XCTAssertEqual(added.dueDate, tomorrow)
        XCTAssertEqual(state.pendingEditCount, 1)
        await waitUntil { await notifications.latestSyncCall()?.tasks.contains { $0.id == added.id } == true }
        let reminders = await notifications.latestSyncCall()
        XCTAssertEqual(reminders?.tasks.first { $0.id == added.id }?.dueDate, tomorrow)

        await goOnline(state)

        let server = await api.serverTasks(in: "list1")
        let sent = try XCTUnwrap(server.first { $0.title == "Water plants" })
        XCTAssertEqual(sent.dueDate, tomorrow)
        XCTAssertEqual(state.pendingEditCount, 0)
    }

    /// A refresh shows the task while the reply to its creation is lost: its
    /// date must not make it look like another task.
    func testATaskWithADateWhoseReplyWasLostIsNotCreatedTwice() async throws {
        let state = makeState()
        await state.loadTaskLists()
        await api.loseReply(startingWith: "create list1 Water plants", hanging: true)
        let date = tomorrow
        let adding = Task { await state.addTask(title: "Water plants", dueDate: date) }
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

/// Clicks on every day of the calendar.
@MainActor
final class TaskCalendarPickerTests: XCTestCase {
    private var window: NSWindow!
    private var chosen: [Date] = []

    override func setUp() async throws {
        window = NSWindow(
            contentRect: NSRect(x: 200, y: 200, width: 320, height: 480), styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        chosen = []
        // The calendar ignores clicks while its window isn't in front.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        for _ in 0..<40 where !(NSApp.isActive && window.isKeyWindow) {
            try await Task.sleep(for: .milliseconds(50))
        }
        try XCTSkipUnless(NSApp.isActive && window.isKeyWindow, "another app is in front")
        // The first clicks in a window just opened can be lost.
        let target = ClickTarget(frame: try XCTUnwrap(window.contentView).bounds)
        window.contentView?.addSubview(target)
        for _ in 0..<50 where !target.isClicked { try await click(at: NSPoint(x: 160, y: 240)) }
        target.removeFromSuperview()
        XCTAssertTrue(target.isClicked)
    }

    override func tearDown() async throws {
        window.close()
        window = nil
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
        try XCTUnwrap(Calendar.current.date(from: DateComponents(year: year, month: month, day: day)))
    }

    private func open(on date: Date) throws -> TaskCalendarOverlay {
        let host = try XCTUnwrap(window.contentView)
        let anchor = NSView(frame: NSRect(x: 280, y: 20, width: 20, height: 20))
        host.addSubview(anchor)
        let overlay = TaskCalendarOverlay(date: date, anchor: anchor, host: host, opensAbove: true) { [weak self] in
            self?.chosen.append($0)
        } onClose: {}
        host.layoutSubtreeIfNeeded()
        return overlay
    }

    /// `x` and `top` are parts of the calendar's width and height.
    private func click(_ picker: NSDatePicker, x: CGFloat, top: CGFloat) async throws {
        let bounds = picker.bounds
        let y = picker.isFlipped ? bounds.height * top : bounds.height * (1 - top)
        let point = picker.convert(NSPoint(x: bounds.width * x, y: y), to: nil)
        try await click(at: point)
    }

    /// Returns once the click has been handled, however slow the Mac is.
    private func click(at point: NSPoint) async throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.postEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )), atStart: false)
        }
        var isHandled = false
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .applicationDefined) { event in
            isHandled = true
            return event
        }
        defer { monitor.map(NSEvent.removeMonitor) }
        NSApp.postEvent(try XCTUnwrap(NSEvent.otherEvent(
            with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, subtype: 0, data1: 0, data2: 0
        )), atStart: false)
        for _ in 0..<1000 where !isHandled { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(isHandled)
    }

    /// Clicks day `index` of the 42 shown.
    private func click(_ picker: NSDatePicker, index: Int) async throws {
        try await click(picker, x: (CGFloat(index % 7) + 0.5) / 7, top: 0.32 + 0.121 * CGFloat(index / 7))
    }

    /// The first of the 42 days shown for a month.
    private func firstShown(_ year: Int, _ month: Int) throws -> Date {
        let calendar = Calendar.current
        let first = try date(year, month, 1)
        let lead = (calendar.component(.weekday, from: first) - calendar.firstWeekday + 7) % 7
        return try XCTUnwrap(calendar.date(byAdding: .day, value: -lead, to: first))
    }

    func testEveryDayShownIsTheDayChosen() async throws {
        // Also four weeks from a Sunday, and a month that starts late.
        for (year, month, day) in [(2026, 12, 31), (2026, 2, 10), (2026, 8, 1)] {
            let firstShown = try firstShown(year, month)
            for index in 0..<42 {
                chosen = []
                let overlay = try open(on: date(year, month, day))
                try await click(overlay.picker, index: index)
                let expected = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: index, to: firstShown))
                XCTAssertEqual(chosen.map(Calendar.current.startOfDay(for:)), [expected], "\(month), day \(index)")
                overlay.close()
            }
        }
    }

    /// Which month is shown is not known then, so a grey day only turns to
    /// its month, as macOS does it. It never chooses another day.
    func testAfterTurningThePage() async throws {
        let calendar = Calendar.current
        for (selected, arrow, year, month) in [
            (try date(2026, 12, 31), 0.93, 2027, 1), (try date(2027, 1, 29), 0.72, 2026, 12)
        ] {
            let firstShown = try firstShown(year, month)
            for index in 0..<42 {
                chosen = []
                let overlay = try open(on: selected)
                try await click(overlay.picker, x: arrow, top: 0.075)
                XCTAssertEqual(chosen, [], "turning the page chooses nothing")
                try await click(overlay.picker, index: index)
                let day = try XCTUnwrap(calendar.date(byAdding: .day, value: index, to: firstShown))
                let isGrey = calendar.component(.month, from: day) != month
                XCTAssertEqual(chosen.map(calendar.startOfDay(for:)), isGrey ? [] : [day], "\(month), day \(index)")
                XCTAssertEqual(overlay.picker.window == nil, !isGrey)
                overlay.close()
            }
        }
    }
}

private final class ClickTarget: NSView {
    private(set) var isClicked = false

    override func mouseDown(with event: NSEvent) {
        isClicked = true
    }
}
