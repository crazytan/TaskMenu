import XCTest
@testable import TaskMenu

/// The real Keychain provider over an in-memory Keychain, with a fake Google
/// for each account and scripted answers to Google's account chooser.
@MainActor
final class TestAccountProvider: GoogleAccountProviding {
    private let keychain: InMemoryKeychainService
    private let stored: KeychainGoogleAccountProvider
    var apis: [String: any TasksAPIProtocol]
    /// The next answer of Google's account chooser.
    var signInResult: Result<GoogleAccountSignIn, any Error> = .failure(GoogleAuthError.canceled)
    /// The email each sign-in preselected.
    private(set) var signInEmails: [String?] = []
    var changeError: (any Error)?
    /// Runs while Google's page is open.
    var duringSignIn: (@MainActor () async -> Void)?

    init(keychain: InMemoryKeychainService, apis: [String: any TasksAPIProtocol]) {
        self.keychain = keychain
        self.stored = KeychainGoogleAccountProvider(keychain: keychain)
        self.apis = apis
    }

    func accountList() throws -> GoogleAccountList { try stored.accountList() }

    func makeSession(for account: GoogleAccount) -> GoogleAccountSession {
        let auth = GoogleAuthService(
            keychain: keychain,
            legacyKeychain: keychain,
            slot: .added(account.id),
            session: MockURLProtocol.mockSession()
        )
        let api = apis[account.id] ?? ServerTasksAPI(taskLists: [], tasksByListID: [:])
        return GoogleAccountSession(account: account, auth: auth, api: api)
    }

    func signIn(email: String?) async throws -> GoogleAccountSignIn {
        signInEmails.append(email)
        await duringSignIn?()
        return try signInResult.get()
    }

    func addAccount(_ signIn: GoogleAccountSignIn) throws -> GoogleCredentialSlot {
        try failIfAsked()
        return try stored.addAccount(signIn)
    }

    func removeAccount(_ accountID: String) throws {
        try failIfAsked()
        try stored.removeAccount(accountID)
    }

    func reorderAccounts(_ accountIDs: [String]) throws {
        try failIfAsked()
        try stored.reorderAccounts(accountIDs)
    }

    func setDefaultAccount(_ accountID: String) throws {
        try failIfAsked()
        try stored.setDefaultAccount(accountID)
    }

    private func failIfAsked() throws {
        if let changeError { throw changeError }
    }
}

/// `OfflineEditTestCase` with two signed-in accounts: "111"
/// (first@example.com) has list1 and list2, "222" (second@example.com) has
/// list3 and list4.
@MainActor
class SeveralAccountsTestCase: OfflineEditTestCase {
    var secondAPI: ServerTasksAPI!
    var thirdAPI: ServerTasksAPI!
    var provider: TestAccountProvider!

    override func setUp() async throws {
        try await super.setUp()
        MockURLProtocol.reset()
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            let response = try XCTUnwrap(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            return (response, Data())
        }
        keychain = try twoAccountKeychain()
        secondAPI = ServerTasksAPI(
            taskLists: [Self.list("list3", "Projects"), Self.list("list4", "Team")],
            tasksByListID: [
                "list3": [Self.task("p1", "Draft plan", position: 0), Self.task("p2", "Review plan", position: 1)],
                "list4": [Self.task("m1", "Plan offsite", position: 0)],
            ]
        )
        thirdAPI = ServerTasksAPI(
            taskLists: [Self.list("list5", "Home")],
            tasksByListID: ["list5": [Self.task("h1", "Water plants", position: 0)]]
        )
        provider = TestAccountProvider(keychain: keychain, apis: ["222": secondAPI, "333": thirdAPI])
    }

    override func tearDown() async throws {
        provider = nil
        secondAPI = nil
        thirdAPI = nil
        try await super.tearDown()
    }

    func makeAccountsState(
        notifications: TestDueDateNotificationService = TestDueDateNotificationService(),
        currentDate: @escaping @Sendable () -> Date = { Date() }
    ) -> AppState {
        AppState(
            authService: GoogleAuthService(
                keychain: keychain,
                // Its own, as in a signed build: the migration at launch
                // deletes from it what the shared one has.
                legacyKeychain: InMemoryKeychainService(),
                session: MockURLProtocol.mockSession()
            ),
            api: api,
            userDefaults: userDefaults,
            dueDateNotificationService: notifications,
            widgetSnapshotPublisher: widgetPublisher ?? NoOpTaskWidgetSnapshotPublisher(),
            taskCacheStore: cacheStore,
            taskCacheSaveDelay: .zero,
            currentDate: currentDate,
            pendingEditStore: editStore,
            widgetPendingCompletions: widgetCompletions ?? NoOpTaskWidgetPendingCompletionStore(),
            networkMonitor: monitor,
            accountProvider: provider
        )
    }

    func makeLoadedState() async -> AppState {
        let state = makeAccountsState()
        await state.loadTaskLists()
        return state
    }

    static func signInAnswer(_ id: String, _ email: String) -> GoogleAccountSignIn {
        GoogleAccountSignIn(
            account: GoogleAccount(id: id, email: email),
            tokens: GoogleAccountTokens(
                accessToken: "\(id)-new-access",
                refreshToken: "\(id)-new-refresh",
                expiration: Date().addingTimeInterval(3600)
            )
        )
    }

    /// Google refuses the second account's sign-in at the next load.
    func expireSecondAccount(_ state: AppState) async {
        await secondAPI.setRefusesSignIn(true)
        await state.loadTaskLists()
    }
}
