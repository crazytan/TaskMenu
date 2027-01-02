import Foundation

/// A view's content: the tasks of every account's lists, chosen and ordered
/// by the app's own rules (`FixedView`).
extension TaskWidgetTimelineLoader {
    /// From the shared snapshot, with `liveTasksByListID` in place of the lists
    /// just fetched. Live when every list was, else as old as the oldest.
    static func viewContent(
        _ view: FixedView,
        snapshot: TaskWidgetSnapshot,
        liveTasksByListID: [String: [TaskWidgetTaskSnapshot]] = [:],
        accounts: TaskWidgetAccounts,
        rowBudget: Int,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> TaskWidgetEntryContent {
        func content(_ status: TaskWidgetTimelineStatus, _ projection: TaskWidgetProjectedList?) -> TaskWidgetEntryContent {
            TaskWidgetEntryContent(
                status: status, listID: nil, listTitle: view.name, sortOrder: .myOrder, projection: projection, view: view
            )
        }
        guard snapshot.authentication == .signedIn else { return content(.signedOut, nil) }
        let lists = snapshot.orderedLists(accounts: accounts)
        guard !lists.isEmpty else { return content(.noCache, nil) }

        let saved = lists.filter { liveTasksByListID[$0.id] == nil }
        let projection = TaskWidgetProjection.project(
            view,
            tasksByListID: Dictionary(
                lists.map { ($0.id, liveTasksByListID[$0.id] ?? $0.tasks) }, uniquingKeysWith: { first, _ in first }
            ),
            lists: lists.map { list in
                TaskList(id: list.id, title: list.title, selfLink: nil, updated: nil, accountID: accounts.id(of: list))
            },
            accounts: accounts,
            rowBudget: rowBudget,
            now: now,
            calendar: calendar
        )
        let oldest = saved.contains { $0.refreshedAt == nil } ? nil : saved.compactMap(\.refreshedAt).min()
        return content(saved.isEmpty ? .live : .stale(lastUpdated: oldest), projection)
    }

    /// How long a list's tasks are taken as they are. TaskMenu shares every
    /// list it loads and has the widget reload each time: without this, each
    /// reload would ask Google for all the lists again.
    static let listLifetime: TimeInterval = 5 * 60

    /// Fetches the view's lists, each with its own account, and saves what
    /// arrives. A list that can't be fetched shows its saved tasks. An account
    /// whose sign-in Google refuses leaves the view. `isOffline`: the system
    /// says there is no network, so nothing is fetched (`TaskWidgetNetworkCheck`).
    static func loadLiveView(
        _ view: FixedView,
        store: TaskWidgetSnapshotStore,
        keychain: any KeychainServiceProtocol,
        makeAPI: (GoogleCredentialSlot) -> any TasksAPIProtocol,
        rowBudget: Int,
        isOffline: Bool = false,
        now: Date = Date(),
        calendar: Calendar = .current
    ) async -> TaskWidgetEntryContent {
        let snapshot = store.read()
        let accounts = TaskWidgetAccounts(keychain: keychain)
        var live: [String: [TaskWidgetTaskSnapshot]] = [:]
        if snapshot.authentication == .signedIn, !isOffline {
            var fetches: [ViewListFetch] = []
            // One client for each account, which renews its access only once.
            var apis: [(slot: GoogleCredentialSlot, api: any TasksAPIProtocol)] = []
            for list in snapshot.orderedLists(accounts: accounts) {
                if let refreshedAt = list.refreshedAt, (0..<listLifetime).contains(now.timeIntervalSince(refreshedAt)) {
                    live[list.id] = list.tasks
                    continue
                }
                guard let slot = accounts.slot(ofAccount: accounts.id(of: list)) else { continue }
                let api = apis.first { $0.slot == slot }?.api ?? makeAPI(slot)
                if !apis.contains(where: { $0.slot == slot }) { apis.append((slot, api)) }
                fetches.append(ViewListFetch(list: list, slot: slot, api: api, store: store))
            }
            var rejected: [GoogleCredentialSlot] = []
            await withTaskGroup(of: (ViewListFetch, ViewListFetch.Result).self) { group in
                for fetch in fetches {
                    group.addTask { (fetch, await fetch.run()) }
                }
                for await (fetch, result) in group {
                    switch result {
                    case .tasks(let tasks): live[fetch.list.id] = tasks
                    case .rejected: if !rejected.contains(fetch.slot) { rejected.append(fetch.slot) }
                    case .failed: break
                    }
                }
            }
            for slot in rejected {
                _ = TaskWidgetAccounts.handleRejection(of: slot, keychain: keychain, store: store)
            }
        }
        return viewContent(
            view, snapshot: store.read(), liveTasksByListID: live, accounts: accounts,
            rowBudget: rowBudget, now: now, calendar: calendar
        )
    }
}

/// One list of a view, fetched and saved.
private struct ViewListFetch: Sendable {
    enum Result: Sendable {
        case tasks([TaskWidgetTaskSnapshot])
        case rejected
        case failed
    }

    let list: TaskWidgetListSnapshot
    let slot: GoogleCredentialSlot
    let api: any TasksAPIProtocol
    let store: TaskWidgetSnapshotStore

    func run() async -> Result {
        // As in `loadLive`: the time it began, and what waits read before and
        // after it.
        let requestStartedAt = Date()
        var waiting = store.pendingCompletions.pendingTaskIDs(inList: list.id)
        do {
            let fetched = try await api.listTasks(listId: list.id, showCompleted: false, showHidden: false)
            waiting.formUnion(store.pendingCompletions.pendingTaskIDs(inList: list.id))
            var refreshed = list
            refreshed.tasks = TaskWidgetTimelineLoader.minimize(fetched).filter { !waiting.contains($0.id) }
            refreshed.refreshedAt = Date()
            refreshed.refreshStartedAt = requestStartedAt
            _ = try? store.replaceList(refreshed, requestStartedAt: requestStartedAt)
            return .tasks(refreshed.tasks)
        } catch APIError.unauthorized {
            return .rejected
        } catch {
            return .failed
        }
    }
}
