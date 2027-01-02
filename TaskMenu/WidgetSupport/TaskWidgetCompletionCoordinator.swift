import Foundation

/// Outcome of `TaskWidgetCompletionCoordinator.complete(...)`.
enum TaskWidgetCompletionResult: Sendable, Equatable {
    /// The task (and every open direct child, if any) completed on Google;
    /// the authoritative refetch was published.
    case success
    /// The task itself completed, but at least one open direct child did
    /// not; the authoritative refetch was still attempted/published so the
    /// shared cache reflects server truth rather than a false "all done".
    case partialFailure
    /// The task-completion request itself failed for a reason other than
    /// being offline (server/decode), or an offline completion could not be
    /// saved for later. Nothing was written; the cached task remains visible.
    case transientFailure
    /// Google definitively rejected the credentials, or there were none to
    /// begin with. That account's credentials and its cached lists are
    /// cleared when there was something to clear.
    case authFailure
    /// Google could not be reached. The task (and its open direct
    /// children) was saved to the pending-completion file for TaskMenu to
    /// send once it is back online, and hidden from the cached list.
    case queued
    /// `taskID` was not found under `listID` in the shared cache. Treated as
    /// untrusted input: refuse to mutate anything Google-side on the word of
    /// a persisted id/title the widget itself never confirmed.
    case taskNotInList
}

/// `complete(...)`'s full result: the outcome plus whether anything was
/// actually written to the shared snapshot/Keychain. `CompleteTaskIntent`
/// must only post the change signal when `sharedStateChanged` is `true` (it
/// also reloads the widget after a failure, to open the ticked circle again)
/// — never merely based on `result`, since a
/// `.partialFailure`'s refetch can itself fail, and a stale-write rejection
/// inside `store.replaceList` means a "successful" completion sometimes
/// writes nothing new either.
struct TaskWidgetCompletionOutcome: Sendable, Equatable {
    let result: TaskWidgetCompletionResult
    let sharedStateChanged: Bool
}

/// Orchestrates one widget-originated task completion: cache-membership
/// verification, the Google completion request, the open-direct-child
/// cascade, and the authoritative refetch/publish. Foundation-only and fully
/// dependency-injected so `CompleteTaskIntent` (extension-only, in
/// `TaskMenuWidget` — wires up the real `GoogleTasksAPI`/`KeychainService`)
/// and its tests share exactly one decision path.
enum TaskWidgetCompletionCoordinator {
    /// - Parameters:
    ///   - listID/taskID: stable ids carried by `CompleteTaskIntent`,
    ///     treated as untrusted persisted input — see `taskNotInList`. Used
    ///     only for API path/query construction, never as a file path/URL.
    ///   - store/keychain/api: the shared App Group store, the shared-group
    ///     Keychain, and the Google Tasks client for every request this call
    ///     makes.
    ///   - slot: the account `api` signs in with. Its credentials, and no other
    ///     account's, are cleared on `.authFailure`.
    ///   - isOffline: the system says there is no network (see
    ///     `TaskWidgetNetworkCheck`): queue at once, ask Google nothing.
    static func complete(
        listID: String,
        taskID: String,
        store: TaskWidgetSnapshotStore,
        keychain: any KeychainServiceProtocol,
        slot: GoogleCredentialSlot = .first,
        api: any TasksAPIProtocol,
        isOffline: Bool = false
    ) async -> TaskWidgetCompletionOutcome {
        let snapshot = store.read()
        guard snapshot.authentication == .signedIn else {
            return TaskWidgetCompletionOutcome(result: .authFailure, sharedStateChanged: false)
        }
        guard let cachedList = snapshot.lists.first(where: { $0.id == listID }),
              cachedList.tasks.contains(where: { $0.id == taskID })
        else {
            return TaskWidgetCompletionOutcome(result: .taskNotInList, sharedStateChanged: false)
        }

        // Captured before the first Google write so the authoritative
        // refetch below can reject an older, still-in-flight app/widget
        // fetch that happens to finish (i.e. get published) after this
        // completion commits.
        let requestStartedAt = Date()
        let openChildren = cachedList.tasks.filter { $0.parent == taskID }
        // The account of a completion that has to wait. When its email is not
        // known, TaskMenu goes by the list.
        let accountKey = cachedList.accountID.map { accountID in
            TaskWidgetAccountKey.make(email: TaskWidgetAccounts(keychain: keychain).email(of: accountID))
        } ?? snapshot.accountKey

        // A task TaskMenu created offline has no Google id yet; only the app
        // can send it, so it waits in the queue like an offline tap.
        if isOffline || taskID.hasPrefix(Self.temporaryIDPrefix) {
            return queue(taskIDs: [taskID] + openChildren.map(\.id), in: cachedList, accountKey: accountKey, store: store)
        }

        do {
            _ = try await api.setTaskCompleted(listId: listID, taskId: taskID)
        } catch APIError.unauthorized {
            let changed = TaskWidgetAccounts.handleRejection(of: slot, keychain: keychain, store: store)
            return TaskWidgetCompletionOutcome(result: .authFailure, sharedStateChanged: changed)
        } catch {
            if TaskWidgetPendingCompletionStore.isOfflineError(error) {
                return queue(taskIDs: [taskID] + openChildren.map(\.id), in: cachedList, accountKey: accountKey, store: store)
            }
            return TaskWidgetCompletionOutcome(result: .transientFailure, sharedStateChanged: false)
        }

        // Cascade: complete every open direct child. Bounded-sequential —
        // Google Tasks is one parent level deep, so this is at most a
        // handful of requests, never worth a parallel fan-out's added
        // complexity/rate-limit risk. `cachedList.tasks` already holds only
        // open tasks (the snapshot invariant), so an already-completed
        // child is never present here to begin with.
        var anyChildFailed = false
        var offlineChildIDs: [String] = []
        var completedIDs: Set<String> = [taskID]
        for child in openChildren {
            do {
                _ = try await api.setTaskCompleted(listId: listID, taskId: child.id)
                completedIDs.insert(child.id)
            } catch {
                if TaskWidgetPendingCompletionStore.isOfflineError(error) {
                    offlineChildIDs.append(child.id)
                } else {
                    anyChildFailed = true
                }
            }
        }

        // An earlier tap may still wait for the app; Google has it now.
        store.pendingCompletions.remove(taskIDs: completedIDs, inList: listID)

        // A child the connection dropped on waits in the queue, so it is
        // neither lost nor reported as a failure. Queued before the refetch
        // so the refetch's publish leaves it out.
        var sharedStateChanged = false
        if !offlineChildIDs.isEmpty {
            let queued = queue(taskIDs: offlineChildIDs, in: cachedList, accountKey: accountKey, store: store)
            if queued.result == .queued {
                sharedStateChanged = true
            } else {
                anyChildFailed = true
            }
        }

        // Always attempt the authoritative refetch/publish, whether or not
        // every child succeeded, so the shared cache never claims a
        // completion Google did not actually record.
        if let refreshed = try? await api.listTasks(listId: listID, showCompleted: false, showHidden: false) {
            let minimized = TaskWidgetTimelineLoader.minimize(refreshed)
            let listSnapshot = TaskWidgetListSnapshot(
                id: listID, title: cachedList.title, refreshedAt: Date(), refreshStartedAt: requestStartedAt, tasks: minimized
            )
            if let accepted = try? store.replaceList(listSnapshot, requestStartedAt: requestStartedAt), accepted {
                sharedStateChanged = true
            }
        }

        return TaskWidgetCompletionOutcome(
            result: anyChildFailed ? .partialFailure : .success,
            sharedStateChanged: sharedStateChanged
        )
    }

    /// Matches `PendingEditQueue.temporaryIDPrefix` (app-only), the prefix
    /// of ids TaskMenu gives tasks it created offline.
    static let temporaryIDPrefix = "local-"

    /// Saves completions of `taskIDs` (in `list`) for TaskMenu to send, and
    /// hides those tasks from the cached list. `.transientFailure` when the
    /// file can't be written (no App Group): then nothing changed.
    private static func queue(
        taskIDs: [String],
        in list: TaskWidgetListSnapshot,
        accountKey: String?,
        store: TaskWidgetSnapshotStore
    ) -> TaskWidgetCompletionOutcome {
        let now = Date()
        let completions = taskIDs.compactMap { id in
            list.tasks.first(where: { $0.id == id }).map {
                TaskWidgetPendingCompletion(listID: list.id, task: $0, queuedAt: now, accountKey: accountKey)
            }
        }
        do {
            try store.pendingCompletions.append(completions)
        } catch {
            return TaskWidgetCompletionOutcome(result: .transientFailure, sharedStateChanged: false)
        }
        _ = try? store.removeTasks(Set(taskIDs), fromList: list.id)
        return TaskWidgetCompletionOutcome(result: .queued, sharedStateChanged: true)
    }
}
