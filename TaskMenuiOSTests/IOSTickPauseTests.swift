import XCTest
@testable import TaskMenu

/// A tap on a circle in the task list: it ticks and is sent at once, the row
/// stays for a moment, then leaves. A second tap in that moment undoes it.
@MainActor
final class IOSTickPauseTests: XCTestCase {
    private var state: AppState!
    private var api: ServerTasksAPI!
    private var pane: TaskListPane { state.primaryPane }
    private let listID = "seeded-due-dates"
    private let parentID = "due-parent"

    override func setUp() async throws {
        api = ServerTasksAPI(
            taskLists: TestingWindowTasksAPI.seededLists,
            tasksByListID: TestingWindowTasksAPI.seededTasksByListID()
        )
        let suiteName = "IOSTickPauseTests"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        state = AppState(
            authService: GoogleAuthService(keychain: TestingWindowKeychainService(), legacyKeychain: nil),
            api: api,
            userDefaults: defaults,
            dueDateNotificationService: NoOpDueDateNotificationService(),
            widgetSnapshotPublisher: NoOpTaskWidgetSnapshotPublisher(),
            pendingEditStore: InMemoryPendingEditStore()
        )
        state.isSignedIn = true
        await state.loadTaskLists()
        await state.show(.list(listID), in: pane)
    }

    /// As the list does: the held rows, or else the current ones.
    private func rows(_ pause: TickPause) -> TaskRows {
        pause.rows(for: TickPause.Shown(state: state, pane: pane)) ?? TaskRows(state: state, pane: pane)
    }

    private func active(_ pause: TickPause) -> [String] {
        rows(pause).active.map { ($0.task.isCompleted ? "+" : "-") + $0.task.id }
    }

    private func tap(_ id: String, _ pause: TickPause) throws {
        let shown = rows(pause)
        let entry = try XCTUnwrap((shown.active + shown.completed).first { $0.task.id == id })
        pause.toggle(entry.task, in: state, pane: pane)
    }

    private func isCompleted(_ id: String) -> Bool? { state.tasks.first { $0.id == id }?.isCompleted }

    /// Waits for `condition`, for 5 seconds at most.
    private func wait(_ what: String, until condition: () async -> Bool) async throws {
        for _ in 0..<500 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("still waiting: \(what)")
    }

    func testATapTicksAtOnceAndTheRowLeavesLater() async throws {
        let pause = TickPause(duration: .milliseconds(400))
        let before = active(pause)
        let index = try XCTUnwrap(before.firstIndex(of: "-due-today"))
        try tap("due-today", pause)
        XCTAssertEqual(isCompleted("due-today"), false, "nothing has run yet")
        XCTAssertEqual(active(pause)[index], "+due-today", "ticked before the task has even changed")

        try await wait("sent") { await api.writes.count == 1 }
        XCTAssertEqual(isCompleted("due-today"), true)
        XCTAssertEqual(active(pause).count, before.count, "the row is still in its place")

        try await wait("the end of the pause") { !active(pause).contains { $0.hasSuffix("due-today") } }
        XCTAssertTrue(rows(pause).completed.contains { $0.task.id == "due-today" })
    }

    func testASecondTapUndoesTheFirstWithTheSubtasksItTicked() async throws {
        let pause = TickPause(duration: .milliseconds(400))
        let before = active(pause)
        let open = state.tasks.filter { ($0.id == parentID || $0.parent == parentID) && !$0.isCompleted }.map(\.id)
        XCTAssertGreaterThan(open.count, 1)
        await api.pause(beforeWrite: 1)
        try tap(parentID, pause)
        XCTAssertEqual(
            active(pause).filter { $0.hasPrefix("+") }.count, before.filter { $0.hasPrefix("+") }.count + open.count
        )
        try await wait("the first change on its way") { await api.isPaused }

        // While Google still has the first change.
        try tap(parentID, pause)
        XCTAssertEqual(active(pause), before)
        try await wait("the second change") { isCompleted(parentID) == false }
        await api.resume()
        try await wait("everything sent") { state.unsentChangeCount == 0 }
        await state.waitForPendingEditSync()

        XCTAssertEqual(active(pause), before)
        let onGoogle = await api.serverTasks(in: listID)
        for id in open {
            XCTAssertEqual(isCompleted(id), false, id)
            XCTAssertEqual(onGoogle.first { $0.id == id }?.isCompleted, false, "\(id) at Google")
        }
    }

    func testASubtaskOpenedAgainStaysOpen() async throws {
        let pause = TickPause(duration: .seconds(30))
        let subtask = try XCTUnwrap(state.tasks.first { $0.parent == parentID && !$0.isCompleted }).id
        try tap(parentID, pause)
        try await wait("the parent") { isCompleted(parentID) == true }
        try tap(subtask, pause)
        try await wait("the subtask") { isCompleted(subtask) == false }
        try tap(parentID, pause)
        try await wait("the parent open again") { isCompleted(parentID) == false }
        XCTAssertEqual(isCompleted(subtask), false)
        XCTAssertTrue(active(pause).contains("-\(subtask)"))
    }

    func testARefusedChangeOpensTheCircleAgain() async throws {
        await api.failWrite(startingWith: "update due-today", with: APIError.serverError(400, "No"))
        let pause = TickPause(duration: .milliseconds(200))
        let before = active(pause)
        try tap("due-today", pause)
        XCTAssertTrue(active(pause).contains("+due-today"))
        try await wait("the end of the pause") { active(pause) == before }
        XCTAssertEqual(isCompleted("due-today"), false)
    }

    func testAnotherListOrSearchDoesNotWait() async throws {
        let pause = TickPause(duration: .seconds(30))
        try tap("due-today", pause)
        try await wait("the change") { isCompleted("due-today") == true }
        XCTAssertTrue(active(pause).contains("+due-today"))

        state.searchText = "overdue"
        XCTAssertFalse(active(pause).contains("+due-today"))
        state.searchText = ""
        await state.show(.list("seeded-list"), in: pane)
        XCTAssertFalse(active(pause).contains("+due-today"))
    }
}
