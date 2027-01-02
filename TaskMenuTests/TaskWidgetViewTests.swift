import XCTest
@testable import TaskMenu

/// Today, Scheduled and All in a widget: over every account's lists, by the
/// app's own rules, each list fetched with its own account.
final class TaskWidgetViewTests: XCTestCase {
    private var directoryURL: URL!

    override func setUp() {
        super.setUp()
        directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("TaskWidgetViewTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directoryURL)
        super.tearDown()
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }
    /// 15 January 2027, 08:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func task(_ id: String, day: Int? = nil, parent: String? = nil) -> TaskWidgetTaskSnapshot {
        TaskWidgetTaskSnapshot(
            id: id, title: id, due: day.map { String(format: "2027-01-%02dT00:00:00.000Z", $0) },
            parent: parent, position: "1"
        )
    }

    /// Account 111 has "home" and "food", 222 has "work".
    private func snapshot(refreshedAt: Date? = nil) -> TaskWidgetSnapshot {
        TaskWidgetSnapshot(
            generatedAt: now, authentication: .signedIn, defaultListID: "home",
            lists: [
                TaskWidgetListSnapshot(
                    id: "home", title: "My Tasks", refreshedAt: refreshedAt,
                    tasks: [task("today", day: 15), task("undated"), task("sub-late", day: 12, parent: "undated")],
                    accountID: "111"
                ),
                TaskWidgetListSnapshot(
                    id: "work", title: "My Tasks", refreshedAt: refreshedAt,
                    tasks: [task("yesterday", day: 14), task("later", day: 20)], accountID: "222"
                ),
                TaskWidgetListSnapshot(
                    id: "food", title: "Groceries", refreshedAt: refreshedAt, tasks: [task("oil")], accountID: "111"
                ),
            ]
        )
    }

    private func content(_ view: FixedView, rowBudget: Int = 10) throws -> TaskWidgetEntryContent {
        TaskWidgetTimelineLoader.viewContent(
            view, snapshot: snapshot(refreshedAt: now), accounts: TaskWidgetAccounts(keychain: try twoAccountKeychain()),
            rowBudget: rowBudget, now: now, calendar: calendar
        )
    }

    private func ids(_ view: FixedView) throws -> [String] {
        try content(view).projection?.rows.map(\.id) ?? []
    }

    // MARK: - What a view has

    func testTodayHasWhatIsDueAndLateFromEveryAccount() throws {
        XCTAssertEqual(try ids(.today), ["sub-late", "yesterday", "today"])
        let content = try content(.today)
        XCTAssertEqual(content.listTitle, "Today")
        XCTAssertEqual(content.view, .today)
        XCTAssertEqual(content.projection?.rows.map(\.isSubtask), [false, false, false])
    }

    func testScheduledHasEveryDateInOrder() throws {
        XCTAssertEqual(try ids(.scheduled), ["sub-late", "yesterday", "today", "later"])
    }

    func testAllKeepsSubtasksUnderTheirTask() throws {
        let rows = try content(.all).projection?.rows ?? []
        XCTAssertEqual(Set(rows.map(\.id)), ["today", "undated", "sub-late", "oil", "yesterday", "later"])
        let subtask = try XCTUnwrap(rows.firstIndex { $0.id == "sub-late" })
        XCTAssertTrue(rows[subtask].isSubtask)
        XCTAssertEqual(rows[subtask - 1].id, "undated")
    }

    func testTheCountHasTheTasksPastTheLastRow() throws {
        let content = try content(.today, rowBudget: 1)
        XCTAssertEqual(content.openTaskCount, 3)
        XCTAssertEqual(content.projection?.remainderCount, 2)
    }

    /// Two accounts have a list called My Tasks: only those say whose.
    func testARowNamesItsList() throws {
        let rows = try content(.all).projection?.rows ?? []
        let names = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.listName) })
        XCTAssertEqual(names["today"], "My Tasks · first@example.com")
        XCTAssertEqual(names["later"], "My Tasks · second@example.com")
        XCTAssertEqual(names["oil"], "Groceries")
    }

    func testARowIsCompletedInItsOwnList() throws {
        let content = try content(.today)
        let row = try XCTUnwrap(content.projection?.rows.first { $0.id == "yesterday" })
        XCTAssertEqual(content.listID(of: row), "work")
    }

    func testAnEmptyViewDoesNotSayThereAreNoTasks() throws {
        XCTAssertEqual(try content(.today).emptyMessage, "Nothing due today")
        XCTAssertEqual(try content(.scheduled).emptyMessage, "Nothing scheduled")
        XCTAssertEqual(try content(.all).emptyMessage, "No open tasks")
    }

    func testAViewIsAsOldAsItsOldestList() throws {
        var snapshot = snapshot(refreshedAt: now)
        snapshot.lists[1].refreshedAt = now.addingTimeInterval(-600)
        let content = TaskWidgetTimelineLoader.viewContent(
            .all, snapshot: snapshot, accounts: TaskWidgetAccounts(keychain: try twoAccountKeychain()),
            rowBudget: 3, now: now, calendar: calendar
        )
        XCTAssertEqual(content.status, .stale(lastUpdated: now.addingTimeInterval(-600)))
    }

    func testSignedOutOrWithoutListsThereIsNothingToShow() throws {
        let accounts = TaskWidgetAccounts(keychain: InMemoryKeychainService())
        func status(_ snapshot: TaskWidgetSnapshot) -> TaskWidgetTimelineStatus {
            TaskWidgetTimelineLoader.viewContent(.today, snapshot: snapshot, accounts: accounts, rowBudget: 3).status
        }
        XCTAssertEqual(status(.empty()), .signedOut)
        XCTAssertEqual(
            status(TaskWidgetSnapshot(generatedAt: now, authentication: .signedIn, defaultListID: nil, lists: [])), .noCache
        )
    }

    func testTheSampleHasARowPerLineAndNoRealList() {
        let sample = TaskWidgetEntryContent.todaySample(rowBudget: 3, now: now, calendar: calendar)
        XCTAssertEqual(sample.projection?.rows.count, 3)
        XCTAssertEqual(sample.openTaskCount, 6)
        XCTAssertEqual(sample.projection?.rows.map { sample.listID(of: $0) }, ["", "", ""])
    }

    // MARK: - Fetching

    /// One Google for each account, and which of them a load asked for.
    private final class Clients {
        var bySlot: KeyValuePairs<GoogleCredentialSlot, FakeTasksAPI> = [:]
        private(set) var made: [GoogleCredentialSlot] = []

        func make(_ slot: GoogleCredentialSlot) -> any TasksAPIProtocol {
            made.append(slot)
            return bySlot.first { $0.key == slot }?.value ?? FakeTasksAPI()
        }
    }

    private func item(_ id: String, day: Int) -> TaskItem {
        TaskItem(
            id: id, title: id, notes: nil, status: .needsAction, due: String(format: "2027-01-%02dT00:00:00.000Z", day),
            selfLink: nil, parent: nil, position: "1", updated: nil
        )
    }

    private func loadList(
        _ listID: String, _ store: TaskWidgetSnapshotStore, _ keychain: InMemoryKeychainService, _ clients: Clients
    ) async -> TaskWidgetEntryContent {
        await TaskWidgetTimelineLoader.loadLiveList(
            listID: listID, listTitle: "My Tasks", sortOrder: .myOrder, rowBudget: 10,
            store: store, keychain: keychain, makeAPI: clients.make
        )
    }

    private func load(
        _ store: TaskWidgetSnapshotStore, _ keychain: InMemoryKeychainService, _ clients: Clients
    ) async -> TaskWidgetEntryContent {
        await TaskWidgetTimelineLoader.loadLiveView(
            .today, store: store, keychain: keychain, makeAPI: clients.make, rowBudget: 10, now: now, calendar: calendar
        )
    }

    func testEachListIsFetchedWithItsAccountAndSaved() async throws {
        let store = TaskWidgetSnapshotStore(directoryURL: directoryURL)
        try store.write(snapshot())
        let first = FakeTasksAPI(), second = FakeTasksAPI()
        second.listTasksResult = .success([item("new", day: 15)])
        let clients = Clients()
        clients.bySlot = [.first: first, .added("222"): second]

        let content = await load(store, try twoAccountKeychain(), clients)

        XCTAssertEqual(content.status, .live)
        XCTAssertEqual(content.projection?.rows.map(\.id), ["new"])
        XCTAssertEqual(first.listTasksCallCount, 2)
        XCTAssertEqual(second.listTasksCallCount, 1)
        XCTAssertEqual(clients.made, [.first, .added("222")], "two lists of an account share a client")
        let saved = try XCTUnwrap(store.read().lists.first { $0.id == "work" })
        XCTAssertEqual(saved.tasks.map(\.id), ["new"])
        XCTAssertEqual(saved.accountID, "222")
    }

    func testListsJustFetchedAreNotFetchedAgain() async throws {
        let store = TaskWidgetSnapshotStore(directoryURL: directoryURL)
        var snapshot = snapshot(refreshedAt: now.addingTimeInterval(-60))
        snapshot.lists[1].refreshedAt = now.addingTimeInterval(-TaskWidgetTimelineLoader.listLifetime)
        try store.write(snapshot)
        let clients = Clients()

        let content = await load(store, try twoAccountKeychain(), clients)

        XCTAssertEqual(clients.made, [.added("222")])
        XCTAssertEqual(content.status, .live)
        XCTAssertEqual(content.projection?.rows.map(\.id), ["sub-late", "today"])
    }

    func testAListThatCannotBeFetchedShowsItsSavedTasks() async throws {
        let store = TaskWidgetSnapshotStore(directoryURL: directoryURL)
        try store.write(snapshot())
        let second = FakeTasksAPI()
        second.listTasksResult = .failure(URLError(.notConnectedToInternet))
        let clients = Clients()
        clients.bySlot = [.added("222"): second]

        let content = await load(store, try twoAccountKeychain(), clients)

        XCTAssertEqual(content.status, .stale(lastUpdated: nil))
        XCTAssertEqual(content.projection?.rows.map(\.id), ["yesterday"])
    }

    func testWithoutANetworkNothingIsFetched() async throws {
        let store = TaskWidgetSnapshotStore(directoryURL: directoryURL)
        try store.write(snapshot())
        let clients = Clients()

        let content = await TaskWidgetTimelineLoader.loadLiveView(
            .today, store: store, keychain: try twoAccountKeychain(), makeAPI: clients.make, rowBudget: 10,
            isOffline: true, now: now, calendar: calendar
        )

        XCTAssertEqual(clients.made, [])
        XCTAssertEqual(content.projection?.rows.map(\.id), ["sub-late", "yesterday", "today"])
    }

    func testAnAccountGoogleRefusesLeavesTheView() async throws {
        let store = TaskWidgetSnapshotStore(directoryURL: directoryURL)
        try store.write(snapshot())
        let keychain = try twoAccountKeychain()
        let first = FakeTasksAPI(), second = FakeTasksAPI()
        first.listTasksResult = .success([item("mine", day: 15)])
        second.listTasksResult = .failure(APIError.unauthorized)
        let clients = Clients()
        clients.bySlot = [.first: first, .added("222"): second]

        let content = await load(store, keychain, clients)

        XCTAssertEqual(content.status, .live)
        XCTAssertEqual(content.projection?.rows.first?.id, "mine")
        XCTAssertEqual(store.read().lists.map(\.id), ["home", "food"])
        XCTAssertNil(try keychain.readString(key: "refresh_token.222"))
        XCTAssertNotNil(try keychain.readString(key: "refresh_token"))
    }

    /// The refusal takes the account's lists out of the snapshot: later
    /// reloads must not take them for the default account's.
    func testAListOfARefusedAccountKeepsAskingToSignIn() async throws {
        let store = TaskWidgetSnapshotStore(directoryURL: directoryURL)
        try store.write(snapshot())
        let keychain = try twoAccountKeychain()
        let first = FakeTasksAPI(), second = FakeTasksAPI()
        first.listTasksResult = .failure(APIError.serverError(404, ""))
        second.listTasksResult = .failure(APIError.unauthorized)
        let clients = Clients()
        clients.bySlot = [.first: first, .added("222"): second]

        for _ in 1...3 {
            let content = await loadList("work", store, keychain, clients)
            XCTAssertEqual(content.status, .signedOut)
            XCTAssertEqual(content.listTitle, "My Tasks")
        }

        XCTAssertEqual(clients.made, [.added("222")], "no other account is asked")
        XCTAssertEqual(first.listTasksCallCount, 0)
        let accounts = TaskWidgetAccounts(keychain: keychain)
        XCTAssertNil(accounts.slot(ofList: "work", in: store.read()), "a tick asks nobody either")
        let cached = TaskWidgetTimelineLoader.cachedContent(
            listID: "work", listTitle: nil, sortOrder: .myOrder, rowBudget: 3, snapshot: store.read(), accounts: accounts
        )
        XCTAssertEqual(cached.status, .signedOut)
        XCTAssertEqual(accounts.slot(ofList: "home", in: store.read()), .first, "the other account goes on")
    }

    func testAMissingListIsUnavailableWhileEveryAccountIsSignedIn() async throws {
        let store = TaskWidgetSnapshotStore(directoryURL: directoryURL)
        try store.write(snapshot())
        let first = FakeTasksAPI()
        first.listTasksResult = .failure(APIError.serverError(404, ""))
        let clients = Clients()
        clients.bySlot = [.first: first]

        let content = await loadList("gone", store, try twoAccountKeychain(), clients)

        XCTAssertEqual(content.status, .listUnavailable)
        XCTAssertEqual(clients.made, [.first])
    }

    // MARK: - Accounts

    func testAListSavedWithoutAnAccountIsTheDefaultAccounts() throws {
        let keychain = try twoAccountKeychain()
        try GoogleAccountStore(keychain: keychain).setDefaultAccount("222")
        let accounts = TaskWidgetAccounts(keychain: keychain)
        let older = TaskWidgetSnapshot(
            generatedAt: now, authentication: .signedIn, defaultListID: nil,
            lists: [TaskWidgetListSnapshot(id: "old", title: "Old")]
        )
        XCTAssertEqual(accounts.slot(ofList: "old", in: older), .added("222"))
        XCTAssertEqual(accounts.id(of: older.lists[0]), "222")
    }

    func testARemovedAccountHasNoSignInAndNoListsInTheMenu() throws {
        let accounts = TaskWidgetAccounts(keychain: try twoAccountKeychain())
        var snapshot = snapshot()
        snapshot.lists[1].accountID = "333"
        XCTAssertNil(accounts.slot(ofList: "work", in: snapshot))
        XCTAssertEqual(snapshot.orderedLists(accounts: accounts).map(\.id), ["home", "food"])
    }

    func testBeforeTheOnlyAccountIsIdentifiedEveryListIsItsOwn() {
        let accounts = TaskWidgetAccounts(keychain: InMemoryKeychainService())
        var snapshot = snapshot()
        for index in snapshot.lists.indices { snapshot.lists[index].accountID = nil }
        XCTAssertEqual(accounts.slot(ofList: "work", in: snapshot), .first)
        XCTAssertEqual(snapshot.orderedLists(accounts: accounts).map(\.id), ["home", "work", "food"])
    }

    func testARefusalOfTheLastSignedInAccountClearsTheWidget() throws {
        let store = TaskWidgetSnapshotStore(directoryURL: directoryURL)
        try store.write(snapshot())
        let keychain = try twoAccountKeychain()
        XCTAssertTrue(TaskWidgetAccounts.handleRejection(of: .added("222"), keychain: keychain, store: store))
        XCTAssertEqual(store.read().authentication, .signedIn)
        XCTAssertTrue(TaskWidgetAccounts.handleRejection(of: .first, keychain: keychain, store: store))
        XCTAssertEqual(store.read().authentication, .signedOut)
        XCTAssertTrue(store.read().lists.isEmpty)
    }

    func testAWaitingCompletionCarriesTheKeyOfItsListsAccount() async throws {
        let store = TaskWidgetSnapshotStore(directoryURL: directoryURL)
        try store.write(snapshot())
        try store.setAccountKey(TaskWidgetAccountKey.make(email: "first@example.com"))
        let api = FakeTasksAPI()
        api.setTaskCompletedResults["later"] = .failure(URLError(.notConnectedToInternet))

        _ = await TaskWidgetCompletionCoordinator.complete(
            listID: "work", taskID: "later", store: store, keychain: try twoAccountKeychain(),
            slot: .added("222"), api: api
        )

        XCTAssertEqual(
            store.pendingCompletions.read().first?.accountKey, TaskWidgetAccountKey.make(email: "second@example.com")
        )
    }

    func testAListKeepsItsAccountWhenAWriterDoesNotKnowIt() throws {
        let store = TaskWidgetSnapshotStore(directoryURL: directoryURL)
        try store.write(snapshot())
        _ = try store.replaceList(TaskWidgetListSnapshot(id: "work", title: "Renamed"), requestStartedAt: Date())
        XCTAssertEqual(store.read().lists.first { $0.id == "work" }?.accountID, "222")
        try store.setAccountIDs(["work": "111", "gone": "222"])
        XCTAssertEqual(store.read().lists.map(\.accountID), ["111", "111", "111"])
    }

    // MARK: - The Show menu

    func testTheMenuHasTheViewsThenEachAccountsLists() throws {
        let entries = TaskWidgetSourceCatalog.entries(
            in: snapshot(), accounts: TaskWidgetAccounts(keychain: try twoAccountKeychain())
        )
        XCTAssertEqual(entries.map(\.title), ["Today", "Scheduled", "All", "My Tasks", "Groceries", "My Tasks"])
        XCTAssertEqual(
            entries.map(\.section),
            [.views, .views, .views, .account("111"), .account("111"), .account("222")]
        )
    }

    func testAChoiceIsFoundAgain() throws {
        let accounts = TaskWidgetAccounts(keychain: try twoAccountKeychain())
        let entries = TaskWidgetSourceCatalog.entries(in: snapshot(), accounts: accounts)
        XCTAssertEqual(
            TaskWidgetSourceCatalog.entries(for: entries.map(\.id) + ["list:gone", "work"], in: snapshot(), accounts: accounts),
            entries
        )
    }

    /// Without an entry the widget would switch to Today or another list.
    func testAPickedListOfARefusedAccountStaysPicked() throws {
        let store = TaskWidgetSnapshotStore(directoryURL: directoryURL)
        try store.write(snapshot())
        let keychain = try twoAccountKeychain()
        XCTAssertTrue(TaskWidgetAccounts.handleRejection(of: .added("222"), keychain: keychain, store: store))
        let accounts = TaskWidgetAccounts(keychain: keychain)

        let kept = TaskWidgetSourceCatalog.entries(
            for: ["list:work", "list:home", "default:list:work"], in: store.read(), accounts: accounts
        )
        XCTAssertEqual(kept.map(\.id), ["list:work", "list:home"])
        XCTAssertEqual(kept.first?.title, TaskWidgetAccounts.signedOutListTitle)
        // The setting of widgets added before "Show".
        XCTAssertEqual(
            TaskWidgetListCatalog.entries(for: ["work"], in: store.read(), accounts: accounts).map(\.id), ["work"]
        )
        XCTAssertFalse(
            TaskWidgetSourceCatalog.entries(in: store.read(), accounts: accounts).contains { $0.id == "list:work" },
            "but it can't be picked anew"
        )
    }

    func testAnOlderWidgetKeepsItsList() throws {
        let accounts = TaskWidgetAccounts(keychain: try twoAccountKeychain())
        func title(_ olderChoice: String?) -> String? {
            TaskWidgetSourceCatalog.defaultListEntry(in: snapshot(), olderChoice: olderChoice, accounts: accounts)?.id
        }
        XCTAssertEqual(title("food"), "default:list:food")
        XCTAssertEqual(title(nil), "default:list:home")
        XCTAssertEqual(title("gone"), "default:list:home")
    }

    /// macOS gives a widget that has no "Show" yet the default one.
    func testTheDefaultDoesNotReplaceAnOlderChoice() {
        let resolve = TaskWidgetSource.resolve
        XCTAssertEqual(resolve("default:list:home", "food"), .list("food"))
        XCTAssertEqual(resolve("default:list:home", nil), .list("home"))
        XCTAssertEqual(resolve(nil, "food"), .list("food"))
        XCTAssertEqual(resolve("list:home", "food"), .list("home"), "picked")
        XCTAssertEqual(resolve(TaskWidgetSource.view(.today).identifier, "food"), .view(.today), "picked")
        XCTAssertNil(resolve(nil, nil))
        XCTAssertNil(resolve("default:", nil))
        XCTAssertNil(TaskWidgetSource(identifier: "none"), "no second list")
    }

    func testTheDefaultIsFoundAgain() throws {
        let accounts = TaskWidgetAccounts(keychain: try twoAccountKeychain())
        let entry = try XCTUnwrap(
            TaskWidgetSourceCatalog.defaultListEntry(in: snapshot(), olderChoice: nil, accounts: accounts)
        )
        XCTAssertEqual(
            TaskWidgetSourceCatalog.entries(for: [entry.id], in: snapshot(), accounts: accounts), [entry]
        )
    }

    func testIdentifiersRoundTrip() {
        for source in TaskWidgetSource.views.map(TaskWidgetSource.view) + [.list("a:b")] {
            XCTAssertEqual(TaskWidgetSource(identifier: source.identifier), source)
        }
        for identifier in ["", "list:", "view:", "view:today", TaskWidgetSource.view(.completed).identifier] {
            XCTAssertNil(TaskWidgetSource(identifier: identifier), identifier)
        }
    }
}
