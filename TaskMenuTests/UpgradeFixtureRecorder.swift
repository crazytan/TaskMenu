import XCTest
@testable import TaskMenu

/// Everything one release leaves behind for the next one: its files, its
/// saved settings and its Keychain items, all made up. `UpgradeTests` opens
/// each recorded fixture with the current code.
struct UpgradeFixture: Codable {
    static let filePrefix = "UpgradeFixture-"

    var version: String
    /// Text of each saved file, by file name.
    var files: [String: String]
    /// The app's preferences, as an XML property list.
    var preferences: String
    var keychain: [String: String]
}

/// Records the fixture for the version being built, by running that version's
/// own `AppState`. Skipped unless `RECORD_UPGRADE_FIXTURE=1`; the release
/// skill has the steps. Uses only API that exists in v1.8.0, so it can also
/// be copied into an older checkout.
@MainActor
final class UpgradeFixtureRecorder: XCTestCase {
    static let accountEmail = "sample@example.com"

    func testRecordFixture() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["RECORD_UPGRADE_FIXTURE"] == "1",
            "Set RECORD_UPGRADE_FIXTURE=1 to record a fixture"
        )
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TaskMenu.UpgradeFixture.\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suiteName = "dev.crazytan.TaskMenu.tests.upgradefixture.\(UUID().uuidString)"
        let userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { userDefaults.removePersistentDomain(forName: suiteName) }

        let keychain = InMemoryKeychainService()
        try keychain.save(key: Constants.Keychain.accessTokenKey, string: "sample-access-token")
        try keychain.save(key: Constants.Keychain.refreshTokenKey, string: "sample-refresh-token")
        try keychain.save(
            key: Constants.Keychain.expirationKey,
            string: String(Date().addingTimeInterval(3600).timeIntervalSince1970)
        )
        try keychain.save(
            key: Constants.Keychain.accountProfileKey,
            data: JSONEncoder().encode(GoogleAccountProfile(email: Self.accountEmail))
        )

        let cacheStore = FileTaskCacheStore(directoryURL: directory)
        let widgetStore = TaskWidgetSnapshotStore(directoryURL: directory)
        let state = AppState(
            authService: GoogleAuthService(keychain: keychain, session: MockURLProtocol.mockSession()),
            api: UpgradeSampleTasksAPI(),
            userDefaults: userDefaults,
            dueDateNotificationService: TestDueDateNotificationService(),
            widgetSnapshotPublisher: TaskWidgetSnapshotPublisher(store: widgetStore),
            taskCacheStore: cacheStore,
            taskCacheSaveDelay: .zero
        )

        // Every setting away from its default, so a lost one shows.
        state.sideBySideListsEnabled = true
        await state.loadTaskLists()
        await state.selectList("work", in: state.primaryPane)
        await state.selectList("inbox", in: state.secondaryPane)
        state.setSortOrder(.dueDate, in: state.primaryPane)
        state.setSortReversed(true, in: state.primaryPane)
        state.setSortOrder(.lastModified, in: state.secondaryPane)
        state.menuBarCounterMode = .dueToday
        state.dueDateNotificationsEnabled = false
        userDefaults.set(false, forKey: "automaticUpdateChecksEnabled")
        state.reduceTransparency = true
        state.notesPreviewEnabled = false

        // Edits made in the app, on top of what Google sent.
        let report = try XCTUnwrap(state.tasks(in: "work").first { $0.id == "report" })
        await state.toggleTask(report, in: state.primaryPane)
        _ = await state.addTask(title: "Added in the app", in: state.primaryPane)

        for _ in 0..<200 {
            let saved = cacheStore.load()?.tasksByListID
            if saved?["work"]?.contains(where: { $0.title == "Added in the app" }) == true,
               saved?["inbox"] != nil { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        var files: [String: String] = [:]
        for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            files[url.lastPathComponent] = try String(contentsOf: url, encoding: .utf8)
        }
        let preferences = try PropertyListSerialization.data(
            fromPropertyList: userDefaults.persistentDomain(forName: suiteName) ?? [:],
            format: .xml,
            options: 0
        )
        var items: [String: String] = [:]
        for key in KeychainMigration.knownKeys {
            items[key] = try keychain.readString(key: key)
        }
        let version = try XCTUnwrap(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let fixture = try encoder.encode(UpgradeFixture(
            version: version,
            files: files,
            preferences: String(decoding: preferences, as: UTF8.self),
            keychain: items
        ))
        let attachment = XCTAttachment(data: fixture, uniformTypeIdentifier: "public.json")
        attachment.name = "\(UpgradeFixture.filePrefix)\(version).json"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

/// Google's side of the sample account.
actor UpgradeSampleTasksAPI: TasksAPIProtocol {
    static let updated = "2026-12-01T10:00:00.000Z"

    private let lists = [
        TaskList(id: "inbox", title: "Inbox", selfLink: nil, updated: updated),
        TaskList(id: "work", title: "Work", selfLink: nil, updated: updated),
    ]
    private var tasksByListID: [String: [TaskItem]] = [
        "inbox": [
            task("trip", "Plan trip ✈️", notes: "Ask **Sam** about dates\n- [ ] hotel", position: 0),
            task("trip-flights", "Book flights", parent: "trip", position: 0),
            task("milk", "Buy milk", due: "2026-12-05T00:00:00.000Z", position: 1),
        ],
        "work": [
            task("report", "Write report", due: "2026-12-04T00:00:00.000Z", position: 0),
            task("review", "Review \"draft\" & notes", position: 1),
        ],
    ]

    private static func task(
        _ id: String,
        _ title: String,
        notes: String? = nil,
        due: String? = nil,
        parent: String? = nil,
        position: Int
    ) -> TaskItem {
        TaskItem(
            id: id,
            title: title,
            notes: notes,
            status: .needsAction,
            due: due,
            selfLink: "https://example.com/\(id)",
            parent: parent,
            position: String(format: "%020d", position),
            updated: updated
        )
    }

    func listTaskLists() async throws -> [TaskList] { lists }
    func createTaskList(title: String) async throws -> TaskList { throw APIError.serverError(501, nil) }
    func renameTaskList(listId: String, title: String) async throws -> TaskList { throw APIError.serverError(501, nil) }
    func deleteTaskList(listId: String) async throws { throw APIError.serverError(501, nil) }

    func listTasks(listId: String, showCompleted: Bool, showHidden: Bool) async throws -> [TaskItem] {
        tasksByListID[listId] ?? []
    }

    func createTask(listId: String, title: String, notes: String?, due: String?, parentId: String?) async throws -> TaskItem {
        let task = Self.task("added", title, notes: notes, due: due, parent: parentId, position: 0)
        tasksByListID[listId, default: []].insert(task, at: 0)
        return task
    }

    func updateTask(listId: String, taskId: String, task: TaskItem) async throws -> TaskItem {
        guard let index = tasksByListID[listId]?.firstIndex(where: { $0.id == taskId }) else {
            throw APIError.serverError(404, nil)
        }
        tasksByListID[listId]?[index] = task
        return task
    }

    func deleteTask(listId: String, taskId: String) async throws { throw APIError.serverError(501, nil) }

    func moveTask(
        listId: String,
        taskId: String,
        parentId: String?,
        previousTaskId: String?,
        destinationListId: String?
    ) async throws -> TaskItem {
        throw APIError.serverError(501, nil)
    }
}
