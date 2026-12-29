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
    /// Edits an expired session left behind, while it is not known yet
    /// whether they belong to the account signed in now. Kept as they were,
    /// beside that account's own. Optional so older files still load.
    var kept: [PendingEditSnapshot]?
    /// Widget completions already taken into the queue, by id. They stay in
    /// the widget's file until Google has them, and must not be taken twice.
    var widgetCompletionIDs: [UUID]?

    var isEmpty: Bool { queue.isEmpty && conflicts.isEmpty }

    init(
        accountEmail: String?,
        queue: PendingEditQueue,
        conflicts: [PendingEditConflict],
        kept: [PendingEditSnapshot] = [],
        widgetCompletionIDs: [UUID] = []
    ) {
        self.schemaVersion = Self.currentSchemaVersion
        self.accountEmail = accountEmail
        self.queue = queue
        self.conflicts = conflicts
        self.kept = kept.isEmpty ? nil : kept
        self.widgetCompletionIDs = widgetCompletionIDs.isEmpty ? nil : widgetCompletionIDs
    }

    /// Takes one account's edits and conflicts out, as a snapshot of its own.
    /// `widgetCompletionIDs` stay here: any snapshot may name them.
    mutating func extract(accountID: String?, email: String?) -> PendingEditSnapshot {
        let theirs = PendingEditSnapshot(
            accountEmail: email,
            queue: queue.extract { $0.accountID == accountID },
            conflicts: conflicts.filter { $0.edit.accountID == accountID }
        )
        conflicts.removeAll { $0.edit.accountID == accountID }
        return theirs
    }
}

/// Edits an earlier session left unsent, found while another account signs in.
struct OtherAccountEdits: Equatable, Sendable {
    /// Queued edits, conflicts, and completions made in the widget.
    var count: Int
    /// Whose they are; nil when that is not known, or they are of several.
    var ownerEmail: String?
    var currentEmail: String
}

/// Persistence seam for `PendingEditSnapshot`. Synchronous for the same
/// reason as `TaskCacheStoring`: a save can never land after sign-out's
/// `clear()`.
protocol PendingEditStoring: Sendable {
    func load() -> PendingEditSnapshot?
    func save(_ snapshot: PendingEditSnapshot)
    /// Sign-out: removes everything saved, files set aside included.
    func clear()
    /// The queue was sent: removes the saved queue, but keeps anything set
    /// aside because it could not be read.
    func clearQueue()
}

extension PendingEditStoring {
    func clearQueue() { clear() }
}

/// Default for tests and `--testing-window`: remembers nothing.
struct NoOpPendingEditStore: PendingEditStoring {
    func load() -> PendingEditSnapshot? { nil }
    func save(_ snapshot: PendingEditSnapshot) {}
    func clear() {}
}

/// One JSON file in Application Support, not Caches: these are the user's
/// unsent changes, and the system may purge Caches.
///
/// A file this version cannot read (damaged, or saved by a newer version
/// with another schema) is never deleted: it is renamed to
/// `PendingEdits-unreadable-<time>.json` beside it, so the edits it holds
/// can still be recovered, and the app starts a new queue. Sign-out's
/// `clear()` removes those files too.
struct FilePendingEditStore: PendingEditStoring {
    static let fileName = "PendingEdits.json"
    static let setAsidePrefix = "PendingEdits-unreadable-"

    let fileURL: URL

    init(directoryURL: URL? = nil) {
        let directory = directoryURL ?? Self.defaultDirectoryURL()
        self.fileURL = directory.appendingPathComponent(Self.fileName)
    }

    static func defaultDirectoryURL() -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let bundleID = Bundle.main.bundleIdentifier ?? "dev.crazytan.TaskMenu"
        return support.appendingPathComponent(bundleID, isDirectory: true)
    }

    func load() -> PendingEditSnapshot? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        guard let snapshot = try? JSONDecoder().decode(PendingEditSnapshot.self, from: data),
              snapshot.schemaVersion == PendingEditSnapshot.currentSchemaVersion
        else {
            setAside()
            return nil
        }
        return snapshot
    }

    /// Moves the queue file out of the way, keeping its contents.
    private func setAside() {
        let stamp = ISO8601DateFormatter().string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
        let directory = fileURL.deletingLastPathComponent()
        var destination = directory.appendingPathComponent("\(Self.setAsidePrefix)\(stamp).json")
        var attempt = 1
        while FileManager.default.fileExists(atPath: destination.path) {
            attempt += 1
            destination = directory.appendingPathComponent("\(Self.setAsidePrefix)\(stamp)-\(attempt).json")
        }
        do {
            try FileManager.default.moveItem(at: fileURL, to: destination)
        } catch {
            // Left in place if it cannot be moved.
        }
    }

    func save(_ snapshot: PendingEditSnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            // The queue stays in memory; the next save tries again.
        }
    }

    func clearQueue() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    func clear() {
        clearQueue()
        let directory = fileURL.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasPrefix(Self.setAsidePrefix) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }
}
