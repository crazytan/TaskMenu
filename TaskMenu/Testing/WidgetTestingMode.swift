#if DEBUG && os(iOS)
import Foundation

/// The sample tasks of `--testing-window` in the iOS widget. The app writes
/// them to a folder of their own in the App Group; while that folder exists,
/// the widget reads only from there, and reaches neither Google nor the
/// Keychain. The next normal launch deletes it.
enum WidgetTestingMode {
    private static var directoryURL: URL? {
        SharedConstants.appGroupIdentifier
            .flatMap(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier:))?
            .appendingPathComponent("TestingWindow", isDirectory: true)
    }

    /// Nil unless the app was last opened in testing mode.
    static var store: TaskWidgetSnapshotStore? {
        guard let directoryURL, FileManager.default.fileExists(atPath: directoryURL.path) else { return nil }
        return TaskWidgetSnapshotStore(directoryURL: directoryURL)
    }

    static func start(isOffline: Bool) -> TaskWidgetSnapshotStore {
        stop()
        let store = TaskWidgetSnapshotStore(directoryURL: directoryURL)
        if isOffline, let offlineURL { try? Data().write(to: offlineURL) }
        return store
    }

    /// Whether the widget's fake Google fails like a lost connection.
    static var isOffline: Bool { offlineURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }

    private static var offlineURL: URL? { directoryURL?.appendingPathComponent("offline") }

    static func stop() {
        if let directoryURL { try? FileManager.default.removeItem(at: directoryURL) }
    }
}

/// Answers from the snapshot itself. The app's own sample data does not learn
/// about a task ticked here, unless the widget is offline: then the app sends
/// it, as it would to Google.
struct WidgetTestingAPI: TasksAPIProtocol {
    let store: TaskWidgetSnapshotStore
    var isOffline = WidgetTestingMode.isOffline

    func listTasks(listId: String, showCompleted: Bool, showHidden: Bool) async throws -> [TaskItem] {
        try checkConnection()
        guard let list = store.read().lists.first(where: { $0.id == listId }) else { throw Self.notFound }
        // The app is still writing its samples: an answer without tasks would
        // be saved over them.
        guard list.refreshedAt != nil else { throw APIError.networkError(URLError(.notConnectedToInternet)) }
        return list.tasks.map(Self.item)
    }

    func setTaskCompleted(listId: String, taskId: String) async throws -> TaskItem {
        try checkConnection()
        var snapshot = store.read()
        guard let list = snapshot.lists.firstIndex(where: { $0.id == listId }),
              let task = snapshot.lists[list].tasks.firstIndex(where: { $0.id == taskId })
        else { throw Self.notFound }
        var item = Self.item(snapshot.lists[list].tasks.remove(at: task))
        try store.write(snapshot)
        item.isCompleted = true
        return item
    }

    private func checkConnection() throws {
        if isOffline { throw APIError.networkError(URLError(.notConnectedToInternet)) }
    }

    private static let notFound = APIError.serverError(404, "Not in the sample data")

    private static func item(_ task: TaskWidgetTaskSnapshot) -> TaskItem {
        TaskItem(
            id: task.id, title: task.title, notes: nil, status: task.status, due: task.due, selfLink: nil,
            parent: task.parent, position: task.position, updated: task.updated
        )
    }

    // The widget calls none of these.
    func listTaskLists() async throws -> [TaskList] { throw Self.notFound }
    func createTaskList(title: String) async throws -> TaskList { throw Self.notFound }
    func renameTaskList(listId: String, title: String) async throws -> TaskList { throw Self.notFound }
    func deleteTaskList(listId: String) async throws { throw Self.notFound }
    func createTask(listId: String, title: String, notes: String?, due: String?, parentId: String?) async throws -> TaskItem {
        throw Self.notFound
    }
    func updateTask(listId: String, taskId: String, task: TaskItem) async throws -> TaskItem { throw Self.notFound }
    func deleteTask(listId: String, taskId: String) async throws { throw Self.notFound }
    func moveTask(
        listId: String, taskId: String, parentId: String?, previousTaskId: String?, destinationListId: String?
    ) async throws -> TaskItem { throw Self.notFound }
}

/// Holds only the accounts of the sample lists, which need no sign-in.
struct WidgetTestingKeychain: KeychainServiceProtocol {
    /// Those of `TestingWindowAccountProvider`, which the shared snapshot never has.
    private static let emails = ["1": "testing-window@example.com", "2": "work@example.com", "3": "home@example.com"]

    let store: TaskWidgetSnapshotStore

    func read(key: String) throws -> Data? {
        var list = GoogleAccountList()
        for accountID in store.read().lists.compactMap(\.accountID) where !list.contains(accountID) {
            list.accounts.append(GoogleAccount(id: accountID, email: Self.emails[accountID]))
        }
        guard key == GoogleAccountStore.accountsKey, !list.accounts.isEmpty else { return nil }
        return try JSONEncoder().encode(list)
    }

    func readString(key: String) throws -> String? { try read(key: key).map { String(decoding: $0, as: UTF8.self) } }
    func save(key: String, data: Data) throws {}
    func save(key: String, string: String) throws {}
    func delete(key: String) throws {}
    func deleteAll() throws {}
}
#endif
