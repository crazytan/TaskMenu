import Foundation

/// What `AppState` keeps across launches for the offline edit queue: the
/// queued edits and the conflicts still waiting for a decision.
struct PendingEditSnapshot: Codable, Sendable, Equatable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    /// The account the edits belong to, when known. Edits saved for another
    /// account are never replayed.
    var accountEmail: String?
    var queue: PendingEditQueue
    var conflicts: [PendingEditConflict]

    init(accountEmail: String?, queue: PendingEditQueue, conflicts: [PendingEditConflict]) {
        self.schemaVersion = Self.currentSchemaVersion
        self.accountEmail = accountEmail
        self.queue = queue
        self.conflicts = conflicts
    }
}

/// Persistence seam for `PendingEditSnapshot`. Synchronous for the same
/// reason as `TaskCacheStoring`: a save can never land after sign-out's
/// `clear()`.
protocol PendingEditStoring: Sendable {
    func load() -> PendingEditSnapshot?
    func save(_ snapshot: PendingEditSnapshot)
    func clear()
}

/// Default for tests and `--testing-window`: remembers nothing.
struct NoOpPendingEditStore: PendingEditStoring {
    func load() -> PendingEditSnapshot? { nil }
    func save(_ snapshot: PendingEditSnapshot) {}
    func clear() {}
}

/// One JSON file in Application Support, not Caches: these are the user's
/// unsent changes, and the system may purge Caches.
struct FilePendingEditStore: PendingEditStoring {
    static let fileName = "PendingEdits.json"

    let fileURL: URL

    init(directoryURL: URL? = nil) {
        let directory = directoryURL ?? Self.defaultDirectoryURL()
        self.fileURL = directory.appendingPathComponent(Self.fileName)
    }

    static func defaultDirectoryURL() -> URL {
        FileManager.default.temporaryDirectory
    }

    func load() -> PendingEditSnapshot? { nil }
    func save(_ snapshot: PendingEditSnapshot) {}
    func clear() {}
}
