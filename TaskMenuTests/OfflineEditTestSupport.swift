import XCTest
@testable import TaskMenu

/// A Google Tasks stand-in for the offline edit queue tests: it keeps server
/// state, stamps `updated` on every write, records writes in order, and can
/// go offline, fail one write, change a task "on another device", pause
/// before a write so a test can look at the replay mid-way, or apply a write
/// and lose its reply.
actor ServerTasksAPI: TasksAPIProtocol {
    static let baseUpdated = "2026-12-10T10:00:00.000Z"
    static let elsewhereUpdated = "2026-12-11T10:00:00.000Z"

    private var taskLists: [TaskList]
    private var tasksByListID: [String: [TaskItem]]
    private var isOffline = false
    private var refusesSignIn = false
    private var nextID = 1
    private var writeStamp = 0
    /// Writes in the order Google received them, e.g. "update t1 Buy oat milk".
    private(set) var writes: [String] = []
    /// The lists whose tasks were asked for, in order.
    private(set) var fetches: [String] = []
    private var fetchError: Error?
    private var failures: [String: Error] = [:]
    private var pauseBeforeWrite: Int?
    private var pausedFetch: String?
    private var pausedContinuation: CheckedContinuation<Void, Never>?
    private(set) var isPaused = false
    private var lostReplies: [String: Bool] = [:]
    private var stampsMoves = false

    init(taskLists: [TaskList], tasksByListID: [String: [TaskItem]]) {
        self.taskLists = taskLists
        self.tasksByListID = tasksByListID
    }

    // MARK: Test controls

    func setOffline(_ offline: Bool) {
        isOffline = offline
    }

    /// Every fetch of a list's tasks throws `error` until this is nil.
    func failFetches(with error: Error?) {
        fetchError = error
    }

    /// Google refuses the account's sign-in, on every request.
    func setRefusesSignIn(_ refuses: Bool) {
        refusesSignIn = refuses
    }

    /// The next write whose log line starts with `prefix` throws `error`.
    func failWrite(startingWith prefix: String, with error: Error) {
        failures[prefix] = error
    }

    /// Suspends before the write numbered `index` (1-based) until `resume()`.
    func pause(beforeWrite index: Int) {
        pauseBeforeWrite = index
    }

    /// Suspends the next fetch of `listID`'s tasks, or of the lists when it is
    /// nil, until `resume()`. The answer is what Google had before the pause.
    func pauseFetch(ofList listID: String?) {
        pausedFetch = listID ?? Self.listsFetch
    }

    /// The next write whose log line starts with `prefix` reaches Google, but
    /// its reply is lost: the caller gets a network error. With `hanging`,
    /// the reply waits for `resume()` first, as a request still in flight
    /// when the app quits.
    func loseReply(startingWith prefix: String, hanging: Bool = false) {
        lostReplies[prefix] = hanging
    }

    /// Whether a move within a list gives the moved task a new `updated`
    /// stamp. Google's doesn't (measured 2026-12-22: a reorder or nesting
    /// changes only the etag), so the default keeps it. A move to another
    /// list always restamps the whole moved tree, as Google does.
    func setStampsMoves(_ stamps: Bool) {
        stampsMoves = stamps
    }

    /// Refuses every deadline, as Google does on a repeating task.
    func refuseDeadlines() {
        refusesDeadlines = true
    }

    private var refusesDeadlines = false

    func resume() {
        isPaused = false
        pausedContinuation?.resume()
        pausedContinuation = nil
    }

    /// Changes a task the way another device would.
    func editElsewhere(_ taskID: String, in listID: String, title: String) {
        guard let index = tasksByListID[listID]?.firstIndex(where: { $0.id == taskID }),
              let task = tasksByListID[listID]?[index]
        else { return }
        tasksByListID[listID]?[index] = Self.copy(task, title: title, updated: Self.elsewhereUpdated)
    }

    /// Completes a task the way another device would.
    func completeElsewhere(_ taskID: String, in listID: String) {
        guard let index = tasksByListID[listID]?.firstIndex(where: { $0.id == taskID }),
              var task = tasksByListID[listID]?[index]
        else { return }
        task.isCompleted = true
        tasksByListID[listID]?[index] = Self.copy(task, updated: Self.elsewhereUpdated)
    }

    /// Changes any field of a task the way another device would.
    func changeElsewhere(
        _ taskID: String,
        in listID: String,
        updated: String = ServerTasksAPI.elsewhereUpdated,
        _ change: @Sendable (inout TaskItem) -> Void
    ) {
        guard let index = tasksByListID[listID]?.firstIndex(where: { $0.id == taskID }),
              var task = tasksByListID[listID]?[index]
        else { return }
        change(&task)
        tasksByListID[listID]?[index] = Self.copy(task, updated: updated)
    }

    /// Deletes a task the way another device would.
    func addElsewhere(
        _ taskID: String, in listID: String, updated: String, isCompleted: Bool = true, dueDate: Date? = nil,
        parent: String? = nil
    ) {
        var task = TaskItem(
            id: taskID, title: taskID, notes: nil, status: isCompleted ? .completed : .needsAction, due: nil,
            selfLink: nil, parent: parent, position: nil, updated: updated
        )
        task.dueDate = dueDate
        tasksByListID[listID, default: []].append(task)
    }

    func deleteElsewhere(_ taskID: String, in listID: String) {
        tasksByListID[listID]?.removeAll { $0.id == taskID }
    }

    /// What another Google account holds, as after signing in to it.
    func switchAccount(taskLists: [TaskList], tasksByListID: [String: [TaskItem]]) {
        self.taskLists = taskLists
        self.tasksByListID = tasksByListID
    }

    func serverTasks(in listID: String) -> [TaskItem] {
        tasksByListID[listID] ?? []
    }

    func serverLists() -> [TaskList] {
        taskLists
    }

    // MARK: Helpers

    static func copy(
        _ task: TaskItem,
        id: String? = nil,
        title: String? = nil,
        parent: String?? = nil,
        updated: String?
    ) -> TaskItem {
        TaskItem(
            id: id ?? task.id,
            title: title ?? task.title,
            notes: task.notes,
            status: task.status,
            due: task.due,
            selfLink: task.selfLink,
            parent: parent ?? task.parent,
            position: task.position,
            updated: updated,
            deadline: task.deadline
        )
    }

    private func failIfOffline() throws {
        if isOffline {
            throw APIError.networkError(URLError(.notConnectedToInternet))
        }
        if refusesSignIn { throw APIError.unauthorized }
    }

    private static let listsFetch = "lists"

    private func pauseIfAsked(fetching name: String) async {
        guard pausedFetch == name else { return }
        pausedFetch = nil
        isPaused = true
        await withCheckedContinuation { continuation in
            pausedContinuation = continuation
        }
    }

    private func write(_ line: String) async throws {
        try failIfOffline()
        if let pauseBeforeWrite, pauseBeforeWrite == writes.count + 1 {
            self.pauseBeforeWrite = nil
            isPaused = true
            await withCheckedContinuation { continuation in
                pausedContinuation = continuation
            }
            try failIfOffline()
        }
        if let prefix = failures.keys.first(where: { line.hasPrefix($0) }), let error = failures[prefix] {
            failures[prefix] = nil
            throw error
        }
        writes.append(line)
    }

    /// Called once a write is applied: throws when its reply is to be lost.
    private func reply(to line: String) async throws {
        guard let prefix = lostReplies.keys.first(where: { line.hasPrefix($0) }),
              let hanging = lostReplies[prefix]
        else { return }
        lostReplies[prefix] = nil
        if hanging {
            isPaused = true
            await withCheckedContinuation { continuation in
                pausedContinuation = continuation
            }
        }
        throw APIError.networkError(URLError(.networkConnectionLost))
    }

    private func restampedIfMoved(_ taskID: String, in tasks: [TaskItem]) -> [TaskItem] {
        guard stampsMoves else { return tasks }
        return tasks.map { $0.id == taskID ? Self.copy($0, updated: nextUpdated()) : $0 }
    }

    private func nextUpdated() -> String {
        writeStamp += 1
        return String(format: "2026-12-12T10:%02d:00.000Z", writeStamp)
    }

    // MARK: TasksAPIProtocol

    func listTaskLists() async throws -> [TaskList] {
        try failIfOffline()
        let answer = taskLists
        await pauseIfAsked(fetching: Self.listsFetch)
        return answer
    }

    func createTaskList(title: String) async throws -> TaskList {
        try await write("createList \(title)")
        let list = TaskList(id: "srv-list-\(nextID)", title: title, selfLink: nil, updated: nil)
        nextID += 1
        taskLists.append(list)
        tasksByListID[list.id] = []
        try await reply(to: "createList \(title)")
        return list
    }

    func renameTaskList(listId: String, title: String) async throws -> TaskList {
        try await write("renameList \(listId) \(title)")
        guard let index = taskLists.firstIndex(where: { $0.id == listId }) else {
            throw APIError.serverError(404, nil)
        }
        let renamed = TaskList(id: listId, title: title, selfLink: taskLists[index].selfLink, updated: nil)
        taskLists[index] = renamed
        return renamed
    }

    func deleteTaskList(listId: String) async throws {
        try await write("deleteList \(listId)")
        guard taskLists.contains(where: { $0.id == listId }) else {
            throw APIError.serverError(404, nil)
        }
        taskLists.removeAll { $0.id == listId }
        tasksByListID[listId] = nil
    }

    func listTasks(listId: String, showCompleted: Bool, showHidden: Bool) async throws -> [TaskItem] {
        fetches.append(listId)
        if let fetchError { throw fetchError }
        // A lost connection can take a while to be noticed.
        if isOffline { await pauseIfAsked(fetching: listId) }
        try failIfOffline()
        guard taskLists.contains(where: { $0.id == listId }) else {
            throw APIError.serverError(404, nil)
        }
        let answer = tasksByListID[listId] ?? []
        await pauseIfAsked(fetching: listId)
        return answer
    }

    func createTask(listId: String, title: String, notes: String?, due: String?, parentId: String?) async throws -> TaskItem {
        try await write("create \(listId) \(title)" + (parentId.map { " under \($0)" } ?? ""))
        guard taskLists.contains(where: { $0.id == listId }) else {
            throw APIError.serverError(404, nil)
        }
        let task = TaskItem(
            id: "srv-\(nextID)",
            title: title,
            notes: notes,
            status: .needsAction,
            due: due,
            selfLink: nil,
            parent: parentId,
            position: nil,
            updated: nextUpdated()
        )
        nextID += 1
        tasksByListID[listId, default: []].insert(task, at: 0)
        try await reply(to: "create \(listId) \(title)")
        return task
    }

    func updateTask(listId: String, taskId: String, task: TaskItem) async throws -> TaskItem {
        try await updateTask(listId: listId, taskId: taskId, task: task, changesDeadline: false)
    }

    /// Every field but the deadline, unless asked, like `GoogleTasksAPI`.
    func updateTask(listId: String, taskId: String, task: TaskItem, changesDeadline: Bool) async throws -> TaskItem {
        if changesDeadline, task.deadline != nil, refusesDeadlines {
            try failIfOffline()
            throw APIError.serverError(400, "Deadlines are not permitted on recurring tasks")
        }
        try await write("update \(taskId) \(task.title)" + (task.isCompleted ? " completed" : ""))
        guard let index = tasksByListID[listId]?.firstIndex(where: { $0.id == taskId }) else {
            throw APIError.serverError(404, nil)
        }
        var stored = Self.copy(task, id: taskId, updated: nextUpdated())
        if !changesDeadline { stored.deadline = tasksByListID[listId]?[index].deadline }
        tasksByListID[listId]?[index] = stored
        try await reply(to: "update \(taskId)")
        return stored
    }

    func deleteTask(listId: String, taskId: String) async throws {
        try await write("delete \(taskId)")
        guard tasksByListID[listId]?.contains(where: { $0.id == taskId }) == true else {
            throw APIError.serverError(404, nil)
        }
        let removed = Set(taskIDsIncludingDescendants(of: taskId, in: tasksByListID[listId] ?? []))
        tasksByListID[listId]?.removeAll { removed.contains($0.id) }
    }

    /// Status only, like `GoogleTasksAPI`: every other field, notes
    /// included, stays as Google has it.
    func setTaskCompleted(listId: String, taskId: String) async throws -> TaskItem {
        try await write("complete \(taskId)")
        guard let index = tasksByListID[listId]?.firstIndex(where: { $0.id == taskId }),
              var stored = tasksByListID[listId]?[index]
        else {
            throw APIError.serverError(404, nil)
        }
        stored = Self.copy(stored, updated: nextUpdated())
        stored.isCompleted = true
        tasksByListID[listId]?[index] = stored
        return stored
    }

    func moveTask(
        listId: String,
        taskId: String,
        parentId: String?,
        previousTaskId: String?,
        destinationListId: String?
    ) async throws -> TaskItem {
        var line = "move \(taskId)"
        if let destinationListId { line += " to \(destinationListId)" }
        if let parentId { line += " under \(parentId)" }
        if let previousTaskId { line += " after \(previousTaskId)" }
        try await write(line)
        let source = tasksByListID[listId] ?? []
        guard source.contains(where: { $0.id == taskId }) else {
            throw APIError.serverError(404, nil)
        }
        if let destinationListId {
            guard let result = tasksMovingTaskTree(
                taskId,
                from: source,
                to: tasksByListID[destinationListId] ?? [],
                parentId: parentId,
                previousTaskId: previousTaskId
            ) else { throw APIError.serverError(400, nil) }
            tasksByListID[listId] = result.source
            // Google gives the moved task and every subtask that moved with
            // it one new `updated`; the reply carries only the task.
            let stamp = nextUpdated()
            let movedIDs = Set(taskIDsIncludingDescendants(of: taskId, in: result.destination))
            tasksByListID[destinationListId] = result.destination.map {
                movedIDs.contains($0.id) ? Self.copy($0, updated: stamp) : $0
            }
            try await reply(to: line)
            return tasksByListID[destinationListId]?.first { $0.id == taskId } ?? result.movedTask
        }
        guard let reordered = tasksReorderedAfterMove(
            source,
            movedTaskID: taskId,
            newParentID: parentId,
            previousTaskID: previousTaskId
        ) else { throw APIError.serverError(400, nil) }
        tasksByListID[listId] = restampedIfMoved(taskId, in: reordered)
        try await reply(to: line)
        return tasksByListID[listId]?.first { $0.id == taskId } ?? source[0]
    }
}

/// A network path the test flips by hand.
@MainActor
final class FakeNetworkMonitor: NetworkPathMonitoring {
    private var onChange: (@MainActor (Bool) -> Void)?
    private var isSatisfied: Bool

    init(isSatisfied: Bool = true) {
        self.isSatisfied = isSatisfied
    }

    func start(onChange: @escaping @MainActor (Bool) -> Void) {
        self.onChange = onChange
        onChange(isSatisfied)
    }

    func stop() {
        onChange = nil
    }

    func send(_ satisfied: Bool) {
        isSatisfied = satisfied
        onChange?(satisfied)
    }
}

/// Records what `AppState` saves for the offline edit queue, without disk.
final class InMemoryPendingEditStore: PendingEditStoring, @unchecked Sendable {
    var snapshot: PendingEditSnapshot?
    private(set) var clearCount = 0

    func load() -> PendingEditSnapshot? { snapshot }

    func save(_ snapshot: PendingEditSnapshot) {
        self.snapshot = snapshot
    }

    func clear() {
        clearCount += 1
        snapshot = nil
    }
}

/// Shared setup for the offline edit tests: a signed-in account with two
/// lists, Google's copy of every task stamped `ServerTasksAPI.baseUpdated`.
@MainActor
class OfflineEditTestCase: XCTestCase {
    var keychain: InMemoryKeychainService!
    var userDefaults: UserDefaults!
    var userDefaultsSuiteName: String!
    var api: ServerTasksAPI!
    var monitor: FakeNetworkMonitor!
    var editStore: InMemoryPendingEditStore!
    var cacheStore: InMemoryTaskCacheStore!

    override func setUp() async throws {
        keychain = InMemoryKeychainService()
        userDefaultsSuiteName = "dev.crazytan.TaskMenu.tests.offlineedits.\(UUID().uuidString)"
        userDefaults = UserDefaults(suiteName: userDefaultsSuiteName)
        userDefaults.removePersistentDomain(forName: userDefaultsSuiteName)
        monitor = FakeNetworkMonitor()
        editStore = InMemoryPendingEditStore()
        cacheStore = InMemoryTaskCacheStore()
        api = ServerTasksAPI(
            taskLists: [Self.list("list1", "Inbox"), Self.list("list2", "Work")],
            tasksByListID: [
                "list1": [
                    Self.task("t1", "Buy milk", position: 0),
                    Self.task("t1a", "Whole milk", parent: "t1", position: 0),
                    Self.task("t2", "Call Sam", position: 1),
                    Self.task("t3", "Book flights", position: 2),
                ],
                "list2": [Self.task("w1", "Write report", position: 0)],
            ]
        )
        signIn()
    }

    override func tearDown() async throws {
        MockURLProtocol.reset()
        try? keychain.deleteAll()
        if let userDefaultsSuiteName {
            userDefaults.removePersistentDomain(forName: userDefaultsSuiteName)
        }
        userDefaults = nil
        api = nil
        monitor = nil
        editStore = nil
        cacheStore = nil
        widgetCompletions = nil
        widgetPublisher = nil
    }

    static func list(_ id: String, _ title: String) -> TaskList {
        TaskList(id: id, title: title, selfLink: nil, updated: nil)
    }

    static func task(_ id: String, _ title: String, parent: String? = nil, position: Int = 0) -> TaskItem {
        TaskItem(
            id: id,
            title: title,
            notes: nil,
            status: .needsAction,
            due: nil,
            selfLink: nil,
            parent: parent,
            position: String(format: "%020d", position),
            updated: ServerTasksAPI.baseUpdated
        )
    }

    func signIn() {
        try? keychain.save(key: Constants.Keychain.accessTokenKey, string: "test-access-token")
        try? keychain.save(key: Constants.Keychain.refreshTokenKey, string: "test-refresh-token")
        let futureExpiration = String(Date().addingTimeInterval(3600).timeIntervalSince1970)
        try? keychain.save(key: Constants.Keychain.expirationKey, string: futureExpiration)
    }

    /// The widget's pending-completion file, when a test passes one.
    var widgetCompletions: (any TaskWidgetPendingCompletionStoring)?
    /// Records what the app publishes for the widget, when a test passes one.
    var widgetPublisher: (any TaskWidgetSnapshotPublishing)?

    func makeState(
        pendingEditStore: (any PendingEditStoring)? = nil,
        notifications: TestDueDateNotificationService = TestDueDateNotificationService(),
        currentDate: @escaping @Sendable () -> Date = { Date() }
    ) -> AppState {
        AppState(
            authService: GoogleAuthService(keychain: keychain, session: MockURLProtocol.mockSession()),
            api: api,
            userDefaults: userDefaults,
            dueDateNotificationService: notifications,
            widgetSnapshotPublisher: widgetPublisher ?? NoOpTaskWidgetSnapshotPublisher(),
            taskCacheStore: cacheStore,
            taskCacheSaveDelay: .zero,
            currentDate: currentDate,
            pendingEditStore: pendingEditStore ?? editStore,
            widgetPendingCompletions: widgetCompletions ?? NoOpTaskWidgetPendingCompletionStore(),
            networkMonitor: monitor
        )
    }

    /// A signed-in state with list1 loaded from Google, then cut off: the
    /// path is unusable and every request fails.
    func makeOfflineState() async -> AppState {
        let state = makeState()
        await state.loadTaskLists()
        await api.setOffline(true)
        monitor.send(false)
        return state
    }

    /// Restores the connection and waits for the replay it starts.
    func goOnline(_ state: AppState) async {
        await api.setOffline(false)
        monitor.send(true)
        await state.waitForPendingEditSync()
    }

    func waitUntil(_ condition: @escaping () async -> Bool) async {
        for _ in 0..<200 {
            if await condition() { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    func liveTask(_ id: String, in state: AppState) -> TaskItem? {
        state.tasks.first { $0.id == id }
    }
}
