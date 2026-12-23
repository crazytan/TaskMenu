import CryptoKit
import Foundation

/// One widget Complete tap that could not reach Google, waiting for the app
/// to queue and send it. Carries the same minimized fields the snapshot
/// holds (never notes) plus Google's `updated` stamp as the widget saw it,
/// which the app's replay uses for its conflict check.
struct TaskWidgetPendingCompletion: Codable, Sendable, Equatable, Identifiable {
    let id: UUID
    let listID: String
    let task: TaskWidgetTaskSnapshot
    let queuedAt: Date
    /// The account the widget showed (`TaskWidgetAccountKey`); nil when the
    /// app did not know its email.
    let accountKey: String?

    init(
        id: UUID = UUID(),
        listID: String,
        task: TaskWidgetTaskSnapshot,
        queuedAt: Date = Date(),
        accountKey: String? = nil
    ) {
        self.id = id
        self.listID = listID
        self.task = task
        self.queuedAt = queuedAt
        self.accountKey = accountKey
    }
}

/// Names an account in the App Group without holding its email address: a
/// hash the app compares with that of the account signed in.
enum TaskWidgetAccountKey {
    static func make(email: String?) -> String? {
        guard let email = email?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty else { return nil }
        return SHA256.hash(data: Data(email.lowercased().utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// What the app needs from the widget's pending-completion file: take
/// everything waiting (and empty the file in the same step), or drop it all.
protocol TaskWidgetPendingCompletionTaking: Sendable {
    func takeAll() -> [TaskWidgetPendingCompletion]
    func read() -> [TaskWidgetPendingCompletion]
    func remove(ids: Set<UUID>)
    func clear()
}

/// Default for tests and `--testing-window`: never has anything waiting.
struct NoOpTaskWidgetPendingCompletionStore: TaskWidgetPendingCompletionTaking {
    func takeAll() -> [TaskWidgetPendingCompletion] { [] }
    func read() -> [TaskWidgetPendingCompletion] { [] }
    func remove(ids: Set<UUID>) {}
    func clear() {}
}

/// Coordinated App Group file of `TaskWidgetPendingCompletion`s. The widget
/// appends to it when a completion can't reach Google; the app takes the
/// entries into its own offline edit queue (which lives in the app's
/// sandbox, out of the widget's reach) and sends them with everything else.
///
/// Like `TaskWidgetSnapshotStore`, every read-modify-write runs inside one
/// `NSFileCoordinator` claim and replaces the file atomically, so the two
/// processes never lose an entry to an interleaved write.
struct TaskWidgetPendingCompletionStore: TaskWidgetPendingCompletionTaking {
    /// `nil` means no App Group: appends throw, reads return nothing.
    let directoryURL: URL?

    init(directoryURL: URL?) {
        self.directoryURL = directoryURL
        if let directoryURL {
            try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        }
    }

    /// Production initializer: the same App Group container as the snapshot.
    init() {
        if let identifier = SharedConstants.appGroupIdentifier,
           let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) {
            self.init(directoryURL: container)
        } else {
            self.init(directoryURL: nil)
        }
    }

    private var fileURL: URL? {
        directoryURL?.appendingPathComponent(TaskWidgetConstants.pendingCompletionsFileName)
    }

    /// Whether a failed request means "offline": worth queuing rather than
    /// reporting. Matches the app's own rule for its queue.
    static func isOfflineError(_ error: Error) -> Bool {
        if case APIError.networkError = error { return true }
        return error is URLError
    }

    // MARK: Reading

    /// Everything waiting, oldest first. Never throws: a missing, corrupt or
    /// future-version file reads as empty.
    func read() -> [TaskWidgetPendingCompletion] {
        guard let fileURL else { return [] }
        var result: [TaskWidgetPendingCompletion] = []
        var coordinatorError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: fileURL, options: [], error: &coordinatorError) { url in
            result = Self.decode(from: url)
        }
        return result
    }

    /// Ids of tasks in `listID` with a completion still waiting, so a fresh
    /// fetch that still has them open does not show them again.
    func pendingTaskIDs(inList listID: String) -> Set<String> {
        Set(read().filter { $0.listID == listID }.map(\.task.id))
    }

    // MARK: Writing

    /// Adds `completions` after the ones already waiting. A task already
    /// waiting is not added twice.
    func append(_ completions: [TaskWidgetPendingCompletion]) throws {
        try coordinatedMutate { stored in
            for completion in completions
            where !stored.contains(where: { $0.listID == completion.listID && $0.task.id == completion.task.id }) {
                stored.append(completion)
            }
        }
    }

    /// Returns everything waiting and empties the file, in one coordinated
    /// step so an append from the widget is either taken now or left for
    /// the next call, never lost.
    func takeAll() -> [TaskWidgetPendingCompletion] {
        var taken: [TaskWidgetPendingCompletion] = []
        try? coordinatedMutate { stored in
            taken = stored
            stored = []
        }
        return taken
    }

    /// Removes the entries the app is done with.
    func remove(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        try? coordinatedMutate { stored in
            stored.removeAll { ids.contains($0.id) }
        }
    }

    /// Drops everything waiting: sign-out, where the edits are discarded.
    func clear() {
        try? coordinatedMutate { $0 = [] }
    }

    // MARK: Coordinated I/O

    private struct File: Codable {
        var schemaVersion: Int
        var completions: [TaskWidgetPendingCompletion]
    }

    private static let schemaVersion = 1

    private func coordinatedMutate(_ transform: (inout [TaskWidgetPendingCompletion]) -> Void) throws {
        guard let fileURL else { throw TaskWidgetSnapshotStore.StoreError.containerUnavailable }
        var coordinatorError: NSError?
        var thrownError: Error?
        NSFileCoordinator().coordinate(writingItemAt: fileURL, options: [], error: &coordinatorError) { url in
            var completions = Self.decode(from: url)
            transform(&completions)
            do {
                if completions.isEmpty {
                    if FileManager.default.fileExists(atPath: url.path) {
                        try FileManager.default.removeItem(at: url)
                    }
                } else {
                    let data = try Self.makeEncoder().encode(File(schemaVersion: Self.schemaVersion, completions: completions))
                    try data.write(to: url, options: .atomic)
                }
            } catch {
                thrownError = error
            }
        }
        if let coordinatorError { throw coordinatorError }
        if let thrownError { throw thrownError }
    }

    private static func decode(from url: URL) -> [TaskWidgetPendingCompletion] {
        guard let data = try? Data(contentsOf: url),
              let file = try? makeDecoder().decode(File.self, from: data),
              file.schemaVersion <= schemaVersion
        else { return [] }
        return file.completions
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}
