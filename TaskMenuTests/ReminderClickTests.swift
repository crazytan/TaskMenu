import AppKit
import XCTest
@testable import TaskMenu

/// A clicked due-date reminder opens its task: what is asked of the app, and
/// the task in the popover's list.
@MainActor
final class ReminderClickTests: XCTestCase {
    private final class Presenter: ReminderTaskPresenting {
        var events: [String] = []
        func presentForReminder() { events.append("present") }
        func openTask(_ taskID: String, inList listID: String) async { events.append("open \(taskID) in \(listID)") }
    }

    private var suiteName: String!
    private var defaults: UserDefaults!
    private var windows: [NSWindow] = []

    override func setUp() async throws {
        suiteName = "dev.crazytan.TaskMenu.tests.reminderclick.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        windows.forEach { $0.orderOut(nil) }
        windows = []
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
    }

    private static let prefix = Constants.Notifications.dueDateIdentifierPrefix

    private func route(
        _ identifier: String,
        isSignedIn: Bool = true,
        lists: [String] = ["home"],
        afterBootstrap: [String]? = nil
    ) async -> [String] {
        let list = { (id: String) in TaskList(id: id, title: id, selfLink: nil, updated: nil) }
        let app = TaskWidgetDeepLinkRoutingTests.FakeDeepLinkAppState(isSignedIn: isSignedIn, taskLists: lists.map(list))
        app.taskListsAfterBootstrap = afterBootstrap.map { $0.map(list) }
        let presenter = Presenter()
        await ReminderClickRouter.route(
            identifier: identifier,
            activate: { presenter.events.append("activate") },
            appState: app,
            presenter: presenter
        )
        return presenter.events
    }

    func testOpensTheTaskInItsList() async {
        let identifier = DueDateNotificationService.identifier(forTaskID: "milk", listID: "home")
        let events = await route(identifier)
        XCTAssertEqual(events, ["activate", "present", "open milk in home"])
    }

    func testAClickThatLaunchedTheAppLoadsTheListsFirst() async {
        let events = await route("\(Self.prefix).home.milk", lists: [], afterBootstrap: ["home"])
        XCTAssertEqual(events, ["activate", "present", "open milk in home"])
    }

    func testOnlyShowsTheAppWhenTheListIsGoneOrSignedOut() async {
        let gone = await route("\(Self.prefix).work.report")
        XCTAssertEqual(gone, ["activate", "present"])
        let signedOut = await route("\(Self.prefix).home.milk", isSignedIn: false, lists: [])
        XCTAssertEqual(signedOut, ["activate", "present"])
    }

    func testOtherNotificationsDoNothing() async {
        let events = await route("something.else")
        XCTAssertEqual(events, [])
    }

    // MARK: - Opening the task

    /// Signed in on the demo lists, showing "Today".
    private func makeSignedInState() async -> AppState {
        let state = AppState(
            authService: GoogleAuthService(keychain: InMemoryKeychainService()),
            api: DemoTasksAPI(),
            userDefaults: defaults,
            dueDateNotificationService: TestDueDateNotificationService()
        )
        state.isSignedIn = true
        await state.loadTaskLists()
        return state
    }

    private func settle() async {
        for _ in 0..<20 {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func showPopoverContent(_ state: AppState) async throws -> (TaskPopoverViewController, TaskListAppKitViewController) {
        let content = TaskPopoverViewController(appState: state, onRequestClose: {})
        let window = NSWindow(contentViewController: content)
        window.isReleasedWhenClosed = false
        windows.append(window)
        window.layoutIfNeeded()
        await settle()
        let list = try XCTUnwrap(content.children.lazy.compactMap { $0 as? TaskListAppKitViewController }.first)
        list.prefersReducedMotion = { true }
        return (content, list)
    }

    /// A task of a list that is not on screen.
    private func otherTask(in state: AppState) async throws -> (listID: String, task: TaskItem) {
        let listID = try XCTUnwrap(state.taskLists.last?.id)
        XCTAssertNotEqual(listID, state.primaryPane.selectedListId)
        let first = try XCTUnwrap(state.primaryPane.selectedListId)
        await state.selectList(listID)
        let task = try XCTUnwrap(state.tasks.first { !$0.isCompleted })
        await state.selectList(first)
        return (listID, task)
    }

    func testPopoverSwitchesListAndOpensTheEditor() async throws {
        let state = await makeSignedInState()
        let other = try await otherTask(in: state)
        let (content, list) = try await showPopoverContent(state)

        await content.openTask(other.task.id, inList: other.listID)
        await settle()
        XCTAssertEqual(state.primaryPane.selectedListId, other.listID)
        XCTAssertEqual(list.openEditor?.taskID, other.task.id)
    }

    func testPopoverSavesTheOpenEditorInItsOwnListFirst() async throws {
        let state = await makeSignedInState()
        let other = try await otherTask(in: state)
        let firstListID = try XCTUnwrap(state.primaryPane.selectedListId)
        let (content, list) = try await showPopoverContent(state)
        let edited = try XCTUnwrap(state.tasks.first { !$0.isCompleted && $0.parent == nil })
        list.presentTaskDetail(for: edited)
        await settle()
        list.openEditor?.titleField.stringValue = "Typed before the click"

        await content.openTask(other.task.id, inList: other.listID)
        await settle()
        XCTAssertEqual(list.openEditor?.taskID, other.task.id)
        XCTAssertNil(state.errorMessage)
        await state.selectList(firstListID)
        XCTAssertEqual(state.tasks.first { $0.id == edited.id }?.title, "Typed before the click")
    }

    func testAReminderOfTheOpenTaskLeavesItsEditorAlone() async throws {
        let state = await makeSignedInState()
        let (content, list) = try await showPopoverContent(state)
        let task = try XCTUnwrap(state.tasks.first { !$0.isCompleted })
        list.presentTaskDetail(for: task)
        await settle()
        let editor = try XCTUnwrap(list.openEditor)
        editor.titleField.stringValue = "Half typed"

        await content.openTask(task.id, inList: try XCTUnwrap(state.selectedListId))
        XCTAssertTrue(list.openEditor === editor)
        XCTAssertEqual(editor.titleField.stringValue, "Half typed")
    }

    func testATaskThatIsGoneShowsItsList() async throws {
        let state = await makeSignedInState()
        let other = try await otherTask(in: state)
        let (content, list) = try await showPopoverContent(state)
        await content.openTask("deleted-elsewhere", inList: other.listID)
        await settle()
        XCTAssertEqual(state.primaryPane.selectedListId, other.listID)
        XCTAssertNil(list.openEditor)
        XCTAssertNil(state.errorMessage)
    }

    func testWithTwoListsItOpensWhereTheTaskIsShown() async throws {
        let state = await makeSignedInState()
        let other = try await otherTask(in: state)
        let firstListID = state.primaryPane.selectedListId
        state.sideBySideListsEnabled = true
        await state.selectList(other.listID, in: state.secondaryPane)
        let (content, first) = try await showPopoverContent(state)
        let second = try XCTUnwrap(content.children.lazy.compactMap { $0 as? TaskListAppKitViewController }.last)
        second.prefersReducedMotion = { true }

        await content.openTask(other.task.id, inList: other.listID)
        await settle()
        XCTAssertEqual(second.openEditor?.taskID, other.task.id)
        XCTAssertNil(first.openEditor)
        XCTAssertEqual(state.primaryPane.selectedListId, firstListID)
    }
}
