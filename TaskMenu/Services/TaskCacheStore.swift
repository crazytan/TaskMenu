import Foundation

/// What `AppState` saves so TaskMenu can open with the account's lists and
/// tasks before Google answers, or when there is no connection at all.
struct TaskCacheSnapshot: Codable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    /// The signed-in account the snapshot belongs to, when known. A snapshot
    /// saved for another account is never restored.
    var accountEmail: String?
    /// When the snapshot was written; shown while offline.
    var savedAt: Date
    var taskLists: [TaskList]
    /// Lists that were fully fetched, and those in `partialListIDs`. A
    /// placeholder for a list never fetched is not saved.
    var tasksByListID: [String: [TaskItem]]
    /// When each list's tasks were last fetched from Google. A list missing
    /// here (or a file saved before this existed) dates from `savedAt`.
    var savedAtByListID: [String: Date]?
    /// Lists never fetched whose saved tasks are only those moved into them.
    /// Optional so a file saved before this existed still loads.
    var partialListIDs: Set<String>?

    init(
        accountEmail: String?,
        savedAt: Date,
        taskLists: [TaskList],
        tasksByListID: [String: [TaskItem]],
        savedAtByListID: [String: Date]? = nil,
        partialListIDs: Set<String>? = nil
    ) {
        self.schemaVersion = Self.currentSchemaVersion
        self.accountEmail = accountEmail
        self.savedAt = savedAt
        self.taskLists = taskLists
        self.tasksByListID = tasksByListID
        self.savedAtByListID = savedAtByListID
        self.partialListIDs = partialListIDs
    }

    /// When `listID`'s saved tasks were fetched.
    func savedAt(forList listID: String) -> Date {
        savedAtByListID?[listID] ?? savedAt
    }
}

/// Persistence seam for `TaskCacheSnapshot`. Synchronous on purpose:
/// `AppState` calls it on the main actor so a save can never land after the
/// `clear()` of a sign-out.
protocol TaskCacheStoring: Sendable {
    func load() -> TaskCacheSnapshot?
    func save(_ snapshot: TaskCacheSnapshot)
    func clear()
}

/// Default for tests and `--testing-window`: remembers nothing.
struct NoOpTaskCacheStore: TaskCacheStoring {
    func load() -> TaskCacheSnapshot? { nil }
    func save(_ snapshot: TaskCacheSnapshot) {}
    func clear() {}
}

/// One JSON file in the app's Caches directory. The system may purge Caches,
/// which only costs an offline launch its saved tasks; Google stays the
/// source of truth. Unreadable, corrupt, or newer-schema files are treated
/// as missing and removed.
struct FileTaskCacheStore: TaskCacheStoring {
    static let fileName = "TaskCache.json"

    let fileURL: URL

    init(directoryURL: URL? = nil) {
        let directory = directoryURL ?? Self.defaultDirectoryURL()
        self.fileURL = directory.appendingPathComponent(Self.fileName)
    }

    static func defaultDirectoryURL() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let bundleID = Bundle.main.bundleIdentifier ?? "dev.crazytan.TaskMenu"
        return caches.appendingPathComponent(bundleID, isDirectory: true)
    }

    func load() -> TaskCacheSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let snapshot = try? decoder.decode(TaskCacheSnapshot.self, from: data),
              snapshot.schemaVersion == TaskCacheSnapshot.currentSchemaVersion
        else {
            clear()
            return nil
        }
        return snapshot
    }

    func save(_ snapshot: TaskCacheSnapshot) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(snapshot) else { return }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            // A failed save only means the next offline launch shows older
            // (or no) saved tasks; never surface it as an error.
        }
    }

    func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}
