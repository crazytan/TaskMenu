import AppKit
import XCTest
@testable import TaskMenu

/// Deadlines (#45): the model, what a row shows, the PATCH body, and the
/// editor's Deadline row.
final class TaskDeadlineTests: XCTestCase {
    private let calendar = Calendar.current

    private func day(_ offset: Int) -> Date {
        calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: Date())) ?? Date()
    }

    private func makeTask(due: Int? = nil, deadline: Int? = nil, completed: Bool = false) -> TaskItem {
        var task = TaskItem(
            id: "t1", title: "Task", notes: nil, status: completed ? .completed : .needsAction,
            due: nil, selfLink: nil, parent: nil, position: nil, updated: nil
        )
        task.dueDate = due.map(day)
        task.deadlineDate = deadline.map(day)
        return task
    }

    // MARK: - Model

    func testDecodesDeadline() throws {
        let json = #"{"id":"t1","title":"T","status":"needsAction","deadline":{"date":{"year":2027,"month":1,"day":9}}}"#
        let task = try JSONDecoder().decode(TaskItem.self, from: Data(json.utf8))

        XCTAssertEqual(task.deadline, TaskDeadline(year: 2027, month: 1, day: 9))
        let components = calendar.dateComponents([.hour, .minute], from: try XCTUnwrap(task.deadlineDate))
        XCTAssertEqual(components.hour, 0)
        XCTAssertEqual(components.minute, 0)
    }

    func testMissingOrIncompleteDeadlineDecodesAsNoDate() throws {
        for deadline in ["", #","deadline":{}"#, #","deadline":{"date":{"year":2027}}"#, #","deadline":{"date":{"year":2027,"month":1,"day":0}}"#] {
            let json = #"{"id":"t1","title":"T","status":"needsAction""# + deadline + "}"
            let task = try JSONDecoder().decode(TaskItem.self, from: Data(json.utf8))
            XCTAssertNil(task.deadlineDate, deadline)
        }
    }

    func testDeadlineKeepsItsDayInEveryTimeZone() throws {
        for identifier in ["Pacific/Honolulu", "Europe/Paris", "Pacific/Kiritimati"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: identifier))
            let deadline = TaskDeadline(year: 2027, month: 1, day: 9)
            let date = try XCTUnwrap(deadline.localDate(in: calendar))
            XCTAssertEqual(TaskDeadline(date: date, calendar: calendar), deadline, identifier)
        }
    }

    func testDeadlineSurvivesStampAndCacheRoundTrip() throws {
        let task = makeTask(deadline: 3).stampedAsModified()
        XCTAssertNotNil(task.deadline)
        let decoded = try JSONDecoder().decode(TaskItem.self, from: JSONEncoder().encode(task))
        XCTAssertEqual(decoded.deadline, task.deadline)
    }

    // MARK: - Row

    func testRowWithoutDatesShowsNothing() {
        XCTAssertNil(TaskRowDateLabel(task: makeTask()))
    }

    func testRowWithOnlyDueDateIsUnchanged() throws {
        let expected: [(Int, String, TaskRowDateLabel.Tone)] = [
            (-1, "Yesterday", .overdue), (0, "Today", .dueToday), (1, "Tomorrow", .normal)
        ]
        for (offset, text, tone) in expected {
            let label = try XCTUnwrap(TaskRowDateLabel(task: makeTask(due: offset)))
            XCTAssertEqual(label.text, text)
            XCTAssertEqual(label.tone, tone)
            XCTAssertNil(label.flagTone)
            XCTAssertNil(label.fullDescription)
        }
    }

    func testLaterDeadlineIsAFlagBesideTheDueDate() throws {
        let label = try XCTUnwrap(TaskRowDateLabel(task: makeTask(due: 0, deadline: 2)))
        XCTAssertEqual(label.text, "Today")
        XCTAssertEqual(label.tone, .dueToday)
        XCTAssertEqual(label.flagTone, .normal)
        XCTAssertEqual(
            label.fullDescription,
            "Scheduled: \(DateFormatting.displayString(day(0)))\nDeadline: \(DateFormatting.displayString(day(2)))"
        )
    }

    func testCloseOrPassedDeadlineTakesTheDueDatesPlace() throws {
        let expected: [(Int, String, TaskRowDateLabel.Tone)] = [
            (1, "Tomorrow", .deadlineSoon), (0, "Today", .deadlineSoon), (-1, "Yesterday", .overdue)
        ]
        for (offset, text, tone) in expected {
            let label = try XCTUnwrap(TaskRowDateLabel(task: makeTask(due: -3, deadline: offset)))
            XCTAssertEqual(label.text, text)
            XCTAssertEqual(label.tone, tone)
            XCTAssertEqual(label.flagTone, tone)
        }
    }

    func testDeadlineWithoutDueDateShowsItsOwnDate() throws {
        let label = try XCTUnwrap(TaskRowDateLabel(task: makeTask(deadline: 20)))
        XCTAssertEqual(label.text, DateFormatting.displayString(day(20)))
        XCTAssertEqual(label.tone, .normal)
        XCTAssertEqual(label.flagTone, .normal)
    }

    func testDeadlineIsNotUrgentOnCompletedTask() throws {
        let label = try XCTUnwrap(TaskRowDateLabel(task: makeTask(deadline: -1, completed: true)))
        XCTAssertEqual(label.text, "Yesterday")
        XCTAssertEqual(label.tone, .normal)
        XCTAssertEqual(label.flagTone, .normal)
    }

    // MARK: - Editor rules

    func testDeadlineChangeIsJudgedByDay() {
        XCTAssertFalse(TaskDetailDeadline.isChanged(from: nil, to: nil))
        XCTAssertFalse(TaskDetailDeadline.isChanged(from: day(1), to: day(1).addingTimeInterval(3600)))
        XCTAssertTrue(TaskDetailDeadline.isChanged(from: day(1), to: day(2)))
        XCTAssertTrue(TaskDetailDeadline.isChanged(from: day(1), to: nil))
        XCTAssertTrue(TaskDetailDeadline.isChanged(from: nil, to: day(1)))
    }

    func testDefaultDeadlineIsTheDueDateButNeverPast() {
        let now = Date()
        XCTAssertEqual(TaskDetailDeadline.defaultDate(dueDate: nil, now: now), now)
        XCTAssertEqual(TaskDetailDeadline.defaultDate(dueDate: day(-4), now: now), now)
        XCTAssertEqual(TaskDetailDeadline.defaultDate(dueDate: day(4), now: now), day(4))
    }

    // MARK: - Google's error text

    private static let repeatingRejection = """
    {
      "error": {
        "code": 400,
        "message": "Deadlines are not permitted on recurring tasks",
        "status": "INVALID_ARGUMENT"
      }
    }
    """
    private static let titleRejection = """
    {
      "error": {
        "code": 400,
        "message": "Title is too long",
        "status": "INVALID_ARGUMENT"
      }
    }
    """

    func testRepeatingTaskErrorsAreRecognizedLoosely() {
        for text in [Self.repeatingRejection, "RECURRING_TASK", "Not allowed on a Repeating Task", "bad recurrence"] {
            XCTAssertTrue(GoogleErrorText.isAboutRepeatingTask(text), text)
        }
        let others = [Self.titleRejection, "Invalid value", "Proto field is not repeating, cannot start list.", ""]
        for text in others {
            XCTAssertFalse(GoogleErrorText.isAboutRepeatingTask(text), text)
        }
        XCTAssertFalse(GoogleErrorText.isAboutRepeatingTask(nil))
    }

    func testErrorTextIsReadable() {
        XCTAssertEqual(GoogleErrorText.message(in: Self.titleRejection), "Title is too long")
        XCTAssertEqual(GoogleErrorText.message(in: "Bad\n  Request\n"), "Bad Request")
        XCTAssertNil(GoogleErrorText.message(in: " \n"))
        XCTAssertNil(GoogleErrorText.message(in: nil))
    }

    // MARK: - Editor

    @MainActor
    private func makeEditor(
        task: TaskItem,
        rejection: String? = nil
    ) -> (editor: TaskDetailAppKitViewController, state: AppState, api: DeadlineRecordingAPI, dismissals: Counter) {
        let suiteName = "dev.crazytan.TaskMenu.tests.deadline.\(UUID().uuidString)"
        let userDefaults = UserDefaults(suiteName: suiteName) ?? .standard
        userDefaults.removePersistentDomain(forName: suiteName)
        let api = DeadlineRecordingAPI(rejection: rejection)
        let state = AppState(api: api, userDefaults: userDefaults)
        state.isSignedIn = true
        state.taskLists = [
            TaskList(id: "A", title: "Inbox", selfLink: nil, updated: nil),
            TaskList(id: "B", title: "Later", selfLink: nil, updated: nil)
        ]
        state.selectedListId = "A"
        state.tasks = [task]
        let dismissals = Counter()
        let editor = TaskDetailAppKitViewController(appState: state, task: task) { dismissals.count += 1 }
        _ = editor.view
        return (editor, state, api, dismissals)
    }

    @MainActor
    private func waitUntil(_ condition: @MainActor () async -> Bool) async {
        for _ in 0..<100 {
            if await condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    @MainActor
    func testUntouchedDeadlineIsNotSent() async {
        let (editor, _, api, dismissals) = makeEditor(task: makeTask(deadline: 5))
        editor.titleField.stringValue = "Renamed"
        editor.saveTask()
        await waitUntil { dismissals.count == 1 }

        let updates = await api.updates
        XCTAssertEqual(updates.map(\.changesDeadline), [false])
        XCTAssertEqual(updates.first?.task.title, "Renamed")
    }

    @MainActor
    func testSettingDeadlineSendsIt() async {
        let (editor, state, api, dismissals) = makeEditor(task: makeTask(due: 4))
        editor.deadlineField.setDate()
        editor.saveTask()
        await waitUntil { dismissals.count == 1 }

        let updates = await api.updates
        XCTAssertEqual(updates.map(\.changesDeadline), [true])
        XCTAssertEqual(updates.first?.task.deadlineDate, day(4), "Set starts from the due date")
        XCTAssertEqual(state.tasks.first?.deadlineDate, day(4))
    }

    @MainActor
    func testClearingDeadlineSendsNone() async throws {
        let (editor, _, api, dismissals) = makeEditor(task: makeTask(deadline: 5))
        let clear = try XCTUnwrap(editor.deadlineField.clearButton)
        clear.sendAction(clear.action, to: clear.target)
        editor.saveTask()
        await waitUntil { dismissals.count == 1 }

        let updates = await api.updates
        XCTAssertEqual(updates.map(\.changesDeadline), [true])
        XCTAssertNil(updates.first?.task.deadline)
    }

    @MainActor
    func testCalendarPicksTheDeadlineAndLeavesTheDueDate() throws {
        let (editor, _, _, _) = makeEditor(task: makeTask(due: 1, deadline: 5))
        editor.openCalendar(for: editor.deadlineField)
        let calendarPicker = try XCTUnwrap(editor.calendarPicker)
        XCTAssertEqual(calendarPicker.dateValue, day(5))

        calendarPicker.dateValue = day(9)
        calendarPicker.sendAction(calendarPicker.action, to: calendarPicker.target)

        XCTAssertEqual(editor.deadlineField.date, day(9))
        XCTAssertEqual(editor.dueDateField.date, day(1))
        XCTAssertFalse(editor.isCalendarOpen)
    }

    @MainActor
    func testRefusedDeadlineKeepsTheEditorOpenWithItsEdits() async {
        let (editor, state, api, dismissals) = makeEditor(task: makeTask(), rejection: Self.repeatingRejection)
        editor.titleField.stringValue = "Renamed"
        editor.deadlineField.setDate()
        editor.saveTask()
        await waitUntil { state.errorMessage != nil && !editor.isClosing }

        XCTAssertEqual(dismissals.count, 0)
        XCTAssertFalse(editor.isClosing)
        XCTAssertEqual(editor.titleField.stringValue, "Renamed")
        XCTAssertNotNil(editor.deadlineField.date)
        XCTAssertEqual(state.errorMessage, "Repeating tasks can't have a deadline.")

        // Clearing it again lets the other edits through.
        if let clear = editor.deadlineField.clearButton {
            clear.sendAction(clear.action, to: clear.target)
        }
        editor.saveTask()
        await waitUntil { dismissals.count == 1 }
        let last = await api.updates.last
        XCTAssertEqual(last?.task.title, "Renamed")
        XCTAssertEqual(last?.changesDeadline, false)
        XCTAssertNil(state.errorMessage, "The refusal goes once a save goes through")
    }

    @MainActor
    func testOtherRejectedSaveShowsGooglesReasonAndKeepsTheEditorOpen() async {
        let (editor, state, _, dismissals) = makeEditor(task: makeTask(), rejection: Self.titleRejection)
        editor.titleField.stringValue = "Renamed"
        editor.deadlineField.setDate()
        editor.saveTask()
        await waitUntil { state.errorMessage != nil && !editor.isClosing }

        XCTAssertEqual(state.errorMessage, "Couldn't save: Title is too long")
        XCTAssertEqual(dismissals.count, 0)
        XCTAssertFalse(editor.isClosing)
        XCTAssertEqual(editor.titleField.stringValue, "Renamed")
        XCTAssertNotNil(editor.deadlineField.date)
    }

    @MainActor
    func testSuccessfulSaveKeepsAnErrorThatReplacedTheRefusal() async {
        let (editor, state, _, dismissals) = makeEditor(task: makeTask(), rejection: Self.repeatingRejection)
        editor.deadlineField.setDate()
        editor.saveTask()
        await waitUntil { state.errorMessage != nil && !editor.isClosing }
        state.errorMessage = "Server error 500: Backend Error"

        if let clear = editor.deadlineField.clearButton {
            clear.sendAction(clear.action, to: clear.target)
        }
        editor.saveTask()
        await waitUntil { dismissals.count == 1 }
        XCTAssertEqual(state.errorMessage, "Server error 500: Backend Error")
    }

    /// Going back leaves the refused edit behind, so its message must not
    /// show in the next task's editor, nor over a subtask's.
    @MainActor
    func testRefusalDoesNotReachAnotherTasksEditor() async throws {
        let (_, state, _, _) = makeEditor(task: makeTask(), rejection: Self.repeatingRejection)
        let other = TaskItem(
            id: "t2", title: "Other", notes: nil, status: .needsAction,
            due: nil, selfLink: nil, parent: nil, position: nil, updated: nil
        )
        state.tasks.append(other)
        let list = TaskListAppKitViewController(
            appState: state, pane: state.primaryPane, onOpenSettings: {}, onRequestClose: {}
        )
        _ = list.view

        for leave in ["back", "subtask"] {
            list.presentTaskDetail(for: makeTask())
            let editor = try XCTUnwrap(list.detailController)
            editor.deadlineField.setDate()
            editor.saveTask()
            await waitUntil { state.errorMessage != nil && !editor.isClosing }
            XCTAssertEqual(state.errorMessage, "Repeating tasks can't have a deadline.")

            if leave == "back" {
                editor.cancelOperation(nil)
                state.alerts.answer(try XCTUnwrap(state.alerts.current?.buttons.last))
                list.presentTaskDetail(for: other)
                XCTAssertEqual(list.detailController?.taskID, "t2")
            } else {
                editor.openSubtask(other)
                XCTAssertNotNil(list.subtaskDetailController)
            }
            XCTAssertNil(state.errorMessage, leave)
            list.detailController?.cancelOperation(nil)
        }
    }

    /// Side by side, the other pane's saves and editors leave the message of
    /// an editor still showing its refused deadline.
    @MainActor
    func testRefusalStaysWhileTheOtherPaneIsUsed() async {
        let (editor, state, _, _) = makeEditor(task: makeTask(), rejection: Self.repeatingRejection)
        editor.deadlineField.setDate()
        editor.saveTask()
        await waitUntil { state.errorMessage != nil && !editor.isClosing }

        state.clearDeadlineRefusal(in: state.secondaryPane)
        XCTAssertEqual(state.errorMessage, "Repeating tasks can't have a deadline.")
    }

    @MainActor
    func testRefusedDeadlineCancelsAMoveToAnotherList() async {
        let (editor, state, api, dismissals) = makeEditor(task: makeTask(), rejection: Self.repeatingRejection)
        editor.deadlineField.setDate()
        editor.listPopup.selectItem(at: 1)
        editor.moveTask(toList: "B")
        await waitUntil { state.errorMessage != nil && !editor.isClosing }

        let moveCount = await api.moveCount
        XCTAssertEqual(moveCount, 0)
        XCTAssertEqual(dismissals.count, 0)
        XCTAssertEqual(editor.listPopup.indexOfSelectedItem, 0)
    }
}

@MainActor
private final class Counter {
    var count = 0
}

private actor DeadlineRecordingAPI: TasksAPIProtocol {
    struct Update: Sendable {
        let task: TaskItem
        let changesDeadline: Bool
    }

    /// The body of the 400 answered to a save that sets a deadline.
    private let rejection: String?
    private(set) var updates: [Update] = []
    private(set) var moveCount = 0

    init(rejection: String?) {
        self.rejection = rejection
    }

    func updateTask(listId: String, taskId: String, task: TaskItem) async throws -> TaskItem {
        try await updateTask(listId: listId, taskId: taskId, task: task, changesDeadline: false)
    }

    func updateTask(listId: String, taskId: String, task: TaskItem, changesDeadline: Bool) async throws -> TaskItem {
        updates.append(Update(task: task, changesDeadline: changesDeadline))
        if let rejection, changesDeadline, task.deadline != nil {
            throw APIError.serverError(400, rejection)
        }
        return task
    }

    func moveTask(
        listId: String, taskId: String, parentId: String?, previousTaskId: String?, destinationListId: String?
    ) async throws -> TaskItem {
        moveCount += 1
        throw APIError.serverError(500, nil)
    }

    func listTaskLists() async throws -> [TaskList] { [] }
    func createTaskList(title: String) async throws -> TaskList { throw APIError.serverError(500, nil) }
    func renameTaskList(listId: String, title: String) async throws -> TaskList { throw APIError.serverError(500, nil) }
    func deleteTaskList(listId: String) async throws {}
    func listTasks(listId: String, showCompleted: Bool, showHidden: Bool) async throws -> [TaskItem] { [] }
    func createTask(listId: String, title: String, notes: String?, due: String?, parentId: String?) async throws -> TaskItem {
        throw APIError.serverError(500, nil)
    }
    func deleteTask(listId: String, taskId: String) async throws {}
}
