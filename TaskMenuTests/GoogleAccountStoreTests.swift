import XCTest
@testable import TaskMenu

/// Tests `GoogleAccountStore`: the account list, where each account's tokens
/// live, and that changing one account never touches another.
final class GoogleAccountStoreTests: XCTestCase {
    private typealias Keys = SharedConstants.Keychain

    private var keychain: ScriptedAccountKeychain!
    private var store: GoogleAccountStore!

    private let work = GoogleAccount(id: "111", email: "work@example.com")
    private let personal = GoogleAccount(id: "222", email: "personal@example.com")
    private let club = GoogleAccount(id: "333", email: "club@example.com")

    override func setUp() {
        super.setUp()
        keychain = ScriptedAccountKeychain()
        store = GoogleAccountStore(keychain: keychain)
    }

    override func tearDown() {
        store = nil
        keychain = nil
        super.tearDown()
    }

    private func tokens(_ name: String) -> GoogleAccountTokens {
        GoogleAccountTokens(
            accessToken: "\(name)-access",
            refreshToken: "\(name)-refresh",
            expiration: Date(timeIntervalSince1970: 1_800_000_000)
        )
    }

    /// What a build without multiple accounts leaves in the Keychain.
    private func signInWithOlderBuild(email: String, name: String) throws {
        try keychain.save(key: Keys.accessTokenKey, string: "\(name)-access")
        try keychain.save(key: Keys.refreshTokenKey, string: "\(name)-refresh")
        try keychain.save(key: Keys.expirationKey, string: "1800000000.0")
        try keychain.save(key: Keys.accountProfileKey, data: Data(#"{"email":"\#(email)"}"#.utf8))
    }

    private func addThreeAccounts() throws {
        try store.addAccount(work, tokens: tokens("work"))
        try store.addAccount(personal, tokens: tokens("personal"))
        try store.addAccount(club, tokens: tokens("club"))
    }

    // MARK: - The widget's account

    func testWidgetSlotFollowsTheDefaultAccount() throws {
        XCTAssertEqual(store.widgetSlot, .first)
        try addThreeAccounts()
        XCTAssertEqual(store.widgetSlot, .first)

        try store.setDefaultAccount("222")
        XCTAssertEqual(store.widgetSlot, .added("222"))

        try keychain.save(key: "accounts", string: "damaged")
        XCTAssertEqual(store.widgetSlot, .first)
    }

    // MARK: - Adding

    func testFirstAccountUsesTheOriginalItems() throws {
        let slot = try store.addAccount(work, tokens: tokens("work"))

        XCTAssertEqual(slot, .first)
        XCTAssertEqual(try keychain.readString(key: "access_token"), "work-access")
        XCTAssertEqual(try keychain.readString(key: "refresh_token"), "work-refresh")
        XCTAssertEqual(try keychain.readString(key: "token_expiration"), "1800000000.0")
        XCTAssertEqual(
            try store.profile(in: .first),
            GoogleAccountProfile(email: "work@example.com", sub: "111")
        )
    }

    func testLaterAccountGetsItsOwnItemsAndLeavesTheFirstUntouched() throws {
        try store.addAccount(work, tokens: tokens("work"))
        let before = keychain.items(excluding: ["accounts"])

        let slot = try store.addAccount(personal, tokens: tokens("personal"))

        XCTAssertEqual(slot, .added("222"))
        XCTAssertEqual(try keychain.readString(key: "access_token.222"), "personal-access")
        XCTAssertEqual(try keychain.readString(key: "refresh_token.222"), "personal-refresh")
        XCTAssertEqual(try keychain.readString(key: "token_expiration.222"), "1800000000.0")
        for (key, value) in before {
            XCTAssertEqual(try keychain.read(key: key), value, "\(key) changed")
        }
        let list = try store.accountList()
        XCTAssertEqual(list.accounts, [work, personal])
        XCTAssertEqual(list.resolvedDefaultAccountID, "111")
        XCTAssertEqual(list.slot(of: "111"), .first)
        XCTAssertEqual(list.slot(of: "222"), .added("222"))
        XCTAssertNil(list.slot(of: "333"))
        XCTAssertEqual(
            try store.profile(in: .added("222")),
            GoogleAccountProfile(email: "personal@example.com", sub: "222")
        )
    }

    func testAccountsItemHoldsNoTokens() throws {
        try addThreeAccounts()

        let content = try XCTUnwrap(try keychain.readString(key: "accounts"))

        XCTAssertFalse(content.contains("-access"))
        XCTAssertFalse(content.contains("-refresh"))
    }

    func testAccountsItemIsWrittenAfterTheTokens() throws {
        try store.addAccount(work, tokens: tokens("work"))
        keychain.clearLog()

        try store.addAccount(personal, tokens: tokens("personal"))

        XCTAssertEqual(keychain.writes.count, 4)
        XCTAssertEqual(keychain.writes.last, "save accounts")
    }

    func testAddingAListedAccountRenewsItsTokensInPlace() throws {
        try addThreeAccounts()
        let renamed = GoogleAccount(id: "222", email: "new-address@example.com")

        let slot = try store.addAccount(renamed, tokens: tokens("renewed"))

        XCTAssertEqual(slot, .added("222"))
        XCTAssertEqual(try store.accountList().accounts, [work, renamed, club])
        XCTAssertEqual(try store.refreshToken(in: .added("222")), "renewed-refresh")
        XCTAssertEqual(try store.refreshToken(in: .first), "work-refresh")
        XCTAssertEqual(try store.refreshToken(in: .added("333")), "club-refresh")
    }

    func testFailedAddLeavesNoTokensAndNoEntry() throws {
        try store.addAccount(work, tokens: tokens("work"))
        for failingKey in ["access_token.222", "token_expiration.222", "accounts"] {
            let before = keychain.items()
            keychain.failingSaves = [failingKey]

            XCTAssertThrowsError(try store.addAccount(personal, tokens: tokens("personal")), failingKey)

            XCTAssertEqual(keychain.items(), before, failingKey)
            keychain.failingSaves = []
        }
    }

    func testAccountIDThatCouldNameAnotherItemIsRefused() throws {
        for id in ["", "1.2", "1 2", "é"] {
            XCTAssertThrowsError(try store.addAccount(GoogleAccount(id: id), tokens: tokens("odd"))) {
                XCTAssertEqual($0 as? GoogleAccountStoreError, .invalidAccountID)
            }
        }
        XCTAssertTrue(keychain.items().isEmpty)
    }

    func testAddingWaitsUntilTheFirstAccountIsKnown() throws {
        try signInWithOlderBuild(email: "work@example.com", name: "work")
        let before = keychain.items()

        XCTAssertThrowsError(try store.addAccount(work, tokens: tokens("again"))) {
            XCTAssertEqual($0 as? GoogleAccountStoreError, .firstAccountNotIdentified)
        }
        XCTAssertEqual(keychain.items(), before)
    }

    // MARK: - Removing

    func testRemovingAnAddedAccountTouchesNoOther() throws {
        try addThreeAccounts()
        let others = keychain.items(excluding: [
            "accounts", "access_token.222", "refresh_token.222", "token_expiration.222",
        ])

        try store.removeAccount("222")

        XCTAssertEqual(keychain.items(excluding: ["accounts"]), others)
        XCTAssertEqual(try store.accountList().accounts, [work, club])
    }

    func testRemovingDeletesTheTokensBeforeTheEntry() throws {
        try addThreeAccounts()
        keychain.clearLog()

        try store.removeAccount("222")

        XCTAssertEqual(
            Set(keychain.writes.dropLast()),
            ["delete refresh_token.222", "delete access_token.222", "delete token_expiration.222"]
        )
        XCTAssertEqual(keychain.writes.last, "save accounts")
    }

    func testAccountStaysListedWhenATokenCannotBeDeleted() throws {
        try addThreeAccounts()
        keychain.failingDeletes = ["refresh_token.222"]

        XCTAssertThrowsError(try store.removeAccount("222"))

        XCTAssertEqual(try store.accountList().accounts, [work, personal, club])
        XCTAssertNil(try keychain.readString(key: "access_token.222"), "the other tokens still go")

        keychain.failingDeletes = []
        try store.removeAccount("222")
        XCTAssertNil(try store.refreshToken(in: .added("222")))
        XCTAssertEqual(try store.accountList().accounts, [work, club])
    }

    func testRemovingTheFirstAccountMovesNothing() throws {
        try addThreeAccounts()
        let others = keychain.items(excluding: [
            "accounts", "access_token", "refresh_token", "token_expiration", "account_profile",
        ])

        try store.removeAccount("111")

        XCTAssertEqual(keychain.items(excluding: ["accounts"]), others)
        let list = try store.accountList()
        XCTAssertEqual(list.accounts, [personal, club])
        XCTAssertNil(list.firstSlotAccountID)
        XCTAssertEqual(list.resolvedDefaultAccountID, "222", "the default moves to the next account")
        XCTAssertEqual(list.slot(of: "222"), .added("222"))
    }

    func testNextAccountAddedUsesTheFreedFirstSlot() throws {
        try store.addAccount(work, tokens: tokens("work"))
        try store.addAccount(personal, tokens: tokens("personal"))
        try store.removeAccount("111")

        let slot = try store.addAccount(club, tokens: tokens("club"))

        XCTAssertEqual(slot, .first)
        XCTAssertEqual(try keychain.readString(key: "refresh_token"), "club-refresh")
        let list = try store.accountList()
        XCTAssertEqual(list.accounts, [personal, club], "the slot doesn't decide the order")
        XCTAssertEqual(list.resolvedDefaultAccountID, "222")
    }

    func testRemovingTheLastAccountLeavesNothing() throws {
        try store.addAccount(work, tokens: tokens("work"))

        try store.removeAccount("111")

        XCTAssertTrue(keychain.items().isEmpty)
    }

    func testRemovingAnUnknownAccountChangesNothing() throws {
        try addThreeAccounts()
        let before = keychain.items()

        try store.removeAccount("999")

        XCTAssertEqual(keychain.items(), before)
    }

    // MARK: - Order And Default

    func testReorderKeepsEveryAccountAndTheDefault() throws {
        try addThreeAccounts()

        try store.reorderAccounts(["333", "999", "111", "333"])

        let list = try store.accountList()
        XCTAssertEqual(list.accounts, [club, work, personal])
        XCTAssertEqual(list.resolvedDefaultAccountID, "111")
        XCTAssertEqual(list.slot(of: "111"), .first)
    }

    func testSetDefaultIgnoresUnknownAccounts() throws {
        try addThreeAccounts()

        try store.setDefaultAccount("333")
        XCTAssertEqual(try store.accountList().resolvedDefaultAccountID, "333")

        try store.setDefaultAccount("999")
        XCTAssertEqual(try store.accountList().resolvedDefaultAccountID, "333")
    }

    // MARK: - Unreadable List

    func testDamagedListIsAnErrorAndIsNeverOverwritten() throws {
        try addThreeAccounts()
        try keychain.save(key: "accounts", data: Data("damaged".utf8))

        try assertNothingOverwritesTheList {
            XCTAssertEqual($0 as? GoogleAccountStoreError, .unreadableAccounts)
        }
    }

    func testListTheKeychainCannotReadIsAnErrorAndIsNeverOverwritten() throws {
        try addThreeAccounts()
        keychain.failingReads = ["accounts"]

        try assertNothingOverwritesTheList {
            XCTAssertTrue($0 is KeychainError)
        }
    }

    private func assertNothingOverwritesTheList(_ check: (any Error) -> Void) throws {
        let listBefore = keychain.items()["accounts"]
        XCTAssertThrowsError(try store.accountList(), "", check)
        XCTAssertThrowsError(try store.addAccount(work, tokens: tokens("again")), "", check)
        XCTAssertThrowsError(try store.removeAccount("222"), "", check)
        XCTAssertThrowsError(try store.reorderAccounts(["333"]), "", check)
        XCTAssertThrowsError(try store.setDefaultAccount("333"), "", check)
        XCTAssertThrowsError(
            try store.recordFirstSlotProfile(GoogleAccountProfile(email: "x@example.com", sub: "444")), "", check
        )
        XCTAssertEqual(keychain.items()["accounts"], listBefore)
        XCTAssertEqual(try store.refreshToken(in: .added("222")), "personal-refresh")
    }

    // MARK: - First Slot And Older Builds

    func testUpgradeListsTheExistingSignInWithoutMovingIt() throws {
        try signInWithOlderBuild(email: "work@example.com", name: "work")
        let tokensBefore = keychain.items(excluding: ["account_profile"])
        XCTAssertTrue(try store.firstSlotNeedsIdentification())

        try store.recordFirstSlotProfile(GoogleAccountProfile(email: "work@example.com", sub: "111"))

        XCTAssertFalse(try store.firstSlotNeedsIdentification())
        XCTAssertEqual(keychain.items(excluding: ["account_profile", "accounts"]), tokensBefore)
        let list = try store.accountList()
        XCTAssertEqual(list.accounts, [work])
        XCTAssertEqual(list.slot(of: "111"), .first)
        XCTAssertEqual(list.resolvedDefaultAccountID, "111")
    }

    func testOlderBuildCanReadTheProfile() throws {
        struct OlderProfile: Codable { var email: String? }
        try store.addAccount(work, tokens: tokens("work"))

        let data = try XCTUnwrap(try keychain.read(key: Keys.accountProfileKey))

        XCTAssertEqual(try JSONDecoder().decode(OlderProfile.self, from: data).email, "work@example.com")
    }

    func testNothingToIdentifyWhenSignedOut() throws {
        XCTAssertFalse(try store.firstSlotNeedsIdentification())
    }

    func testOlderBuildSigningInToAnotherAccountReplacesTheEntry() throws {
        try addThreeAccounts()
        try store.reorderAccounts(["222", "111", "333"])
        try signInWithOlderBuild(email: "new@example.com", name: "new")
        XCTAssertTrue(try store.firstSlotNeedsIdentification())

        try store.recordFirstSlotProfile(GoogleAccountProfile(email: "new@example.com", sub: "444"))

        let list = try store.accountList()
        XCTAssertEqual(list.accounts, [personal, GoogleAccount(id: "444", email: "new@example.com"), club])
        XCTAssertEqual(list.slot(of: "444"), .first)
        XCTAssertEqual(list.resolvedDefaultAccountID, "444", "it takes the replaced account's place")
        XCTAssertEqual(try store.refreshToken(in: .first), "new-refresh")
        XCTAssertEqual(try store.refreshToken(in: .added("222")), "personal-refresh")
        XCTAssertFalse(try store.firstSlotNeedsIdentification())
    }

    func testOlderBuildSigningInToAnAddedAccountMergesTheTwo() throws {
        try addThreeAccounts()
        try signInWithOlderBuild(email: "personal@example.com", name: "newer")

        try store.recordFirstSlotProfile(GoogleAccountProfile(email: "personal@example.com", sub: "222"))

        let list = try store.accountList()
        XCTAssertEqual(list.accounts, [personal, club])
        XCTAssertEqual(list.slot(of: "222"), .first)
        XCTAssertEqual(list.resolvedDefaultAccountID, "222")
        XCTAssertEqual(try store.refreshToken(in: .first), "newer-refresh")
        for item in ["access_token.222", "refresh_token.222", "token_expiration.222"] {
            XCTAssertNil(try keychain.read(key: item), item)
        }
        XCTAssertEqual(try store.refreshToken(in: .added("333")), "club-refresh")
    }

    func testOlderBuildSigningOutLeavesTheAccountListedWithoutASignIn() throws {
        try addThreeAccounts()

        // The four items an older build knows.
        for item in ["access_token", "refresh_token", "token_expiration", "account_profile"] {
            try keychain.delete(key: item)
        }

        XCTAssertEqual(try store.accountList().accounts, [work, personal, club])
        XCTAssertNil(try store.refreshToken(in: .first))
        XCTAssertFalse(try store.firstSlotNeedsIdentification())

        // Signing in again fills the same place.
        XCTAssertEqual(try store.addAccount(work, tokens: tokens("again")), .first)
        XCTAssertEqual(try store.accountList().accounts, [work, personal, club])
    }

    // MARK: - Rejected Sign-in

    func testClearingOneAccountsCredentialsKeepsTheListAndTheOthers() throws {
        try addThreeAccounts()
        let others = keychain.items(excluding: ["access_token.222", "refresh_token.222", "token_expiration.222"])

        try store.clearCredentials(in: .added("222"))

        XCTAssertEqual(keychain.items(), others)
    }
}

/// In-memory Keychain that logs writes and fails for chosen items.
final class ScriptedAccountKeychain: KeychainServiceProtocol, @unchecked Sendable {
    var failingReads: Set<String> = []
    var failingSaves: Set<String> = []
    var failingDeletes: Set<String> = []
    /// Successful changes, oldest first: "save <item>" or "delete <item>".
    private(set) var writes: [String] = []
    private var storage: [String: Data] = [:]

    func items(excluding keys: Set<String> = []) -> [String: Data] {
        storage.filter { !keys.contains($0.key) }
    }

    func clearLog() {
        writes = []
    }

    func save(key: String, data: Data) throws {
        guard !failingSaves.contains(key) else { throw KeychainError.saveFailed(-1) }
        storage[key] = data
        writes.append("save \(key)")
    }

    func save(key: String, string: String) throws {
        try save(key: key, data: Data(string.utf8))
    }

    func read(key: String) throws -> Data? {
        guard !failingReads.contains(key) else { throw KeychainError.readFailed(-1) }
        return storage[key]
    }

    func readString(key: String) throws -> String? {
        try read(key: key).flatMap { String(data: $0, encoding: .utf8) }
    }

    func delete(key: String) throws {
        guard !failingDeletes.contains(key) else { throw KeychainError.deleteFailed(-1) }
        storage[key] = nil
        writes.append("delete \(key)")
    }

    func deleteAll() throws {
        storage = [:]
    }
}
