import Security
import XCTest
@testable import TaskMenu

/// Tests which Security framework calls `KeychainService` makes, against an
/// in-memory stand-in. `testReal…` uses the real Keychain on a signed host.
final class KeychainServiceItemTests: XCTestCase {
    private let service = "dev.crazytan.TaskMenu.item-test"
    private var fake: FakeKeychainItems!

    override func setUp() {
        super.setUp()
        fake = FakeKeychainItems()
    }

    override func tearDown() {
        fake = nil
        super.tearDown()
    }

    private func makeService(accessGroup: String? = "group") -> KeychainService {
        KeychainService(service: service, accessGroup: accessGroup, environment: [:], items: fake.client)
    }

    // MARK: - Saving

    func testSavingAnExistingItemNeverDeletesIt() throws {
        let keychain = makeService()
        try keychain.save(key: "accounts", string: "old")
        fake.clearCalls()

        try keychain.save(key: "accounts", string: "new")

        XCTAssertEqual(fake.calls, ["update accounts"])
        XCTAssertEqual(try keychain.readString(key: "accounts"), "new")
    }

    func testSavingANewItemAddsIt() throws {
        let keychain = makeService()

        try keychain.save(key: "accounts", string: "first")

        XCTAssertEqual(fake.calls, ["update accounts", "add accounts"])
        XCTAssertEqual(try keychain.readString(key: "accounts"), "first")
    }

    func testSavingSucceedsWhenTheOtherProcessAddsTheItemFirst() throws {
        let keychain = makeService()
        fake.beforeAdd = { fake in fake.insert(key: "access_token", group: "group", value: "widget") }

        try keychain.save(key: "access_token", string: "app")

        XCTAssertEqual(try keychain.readString(key: "access_token"), "app")
    }

    func testFailedSaveThrowsAndKeepsTheOldValue() throws {
        let keychain = makeService()
        try keychain.save(key: "accounts", string: "old")
        fake.updateStatus = errSecInteractionNotAllowed

        XCTAssertThrowsError(try keychain.save(key: "accounts", string: "new"))

        XCTAssertEqual(try keychain.readString(key: "accounts"), "old")
    }

    // MARK: - Deleting Everything

    func testDeleteAllRemovesItemsNoListMentions() throws {
        let keychain = makeService()
        for key in ["access_token", "refresh_token", "accounts", "refresh_token.222", "access_token.leftover"] {
            try keychain.save(key: key, string: "value")
        }

        try keychain.deleteAll()

        XCTAssertTrue(fake.keys(inGroup: "group").isEmpty)
    }

    func testDeleteAllStaysInItsOwnLocation() throws {
        let shared = makeService()
        let legacy = makeService(accessGroup: nil)
        try shared.save(key: "refresh_token.222", string: "shared")
        try legacy.save(key: "refresh_token.222", string: "legacy")

        try legacy.deleteAll()
        XCTAssertEqual(try shared.readString(key: "refresh_token.222"), "shared")
        XCTAssertNil(try legacy.readString(key: "refresh_token.222"))
    }

    func testDeleteAllGoesOnAfterAFailureAndReportsIt() throws {
        let keychain = makeService()
        for key in ["access_token", "refresh_token", "refresh_token.222"] {
            try keychain.save(key: key, string: "value")
        }
        fake.undeletableKeys = ["access_token"]

        XCTAssertThrowsError(try keychain.deleteAll())

        XCTAssertEqual(fake.keys(inGroup: "group"), ["access_token"])
    }

    func testDeleteAllStillRemovesTheOriginalItemsWhenListingFails() throws {
        let keychain = makeService()
        try keychain.save(key: "refresh_token", string: "value")
        fake.listStatus = errSecInteractionNotAllowed

        XCTAssertThrowsError(try keychain.deleteAll())

        XCTAssertTrue(fake.keys(inGroup: "group").isEmpty)
    }

    func testDeleteAllWithNoItemsSucceeds() {
        XCTAssertNoThrow(try makeService().deleteAll())
    }

    // MARK: - Real Keychain

    /// Uses a disposable service, never TaskMenu's own items. Skipped on an
    /// unsigned host, like the signed tests in `WidgetKeychainMigrationTests`.
    func testRealKeychainSavesInPlaceAndDeletesEverything() throws {
        guard let group = SharedConstants.keychainAccessGroup else {
            throw XCTSkip("Requires a signed host with the shared Keychain group")
        }
        let service = "dev.crazytan.TaskMenu.item-test.\(UUID().uuidString)"
        let shared = KeychainService(service: service, accessGroup: group, environment: [:])
        let legacy = KeychainService(service: service, environment: [:])
        defer {
            try? shared.deleteAll()
            try? legacy.deleteAll()
        }
        do {
            try shared.save(key: "accounts", string: "old")
        } catch KeychainError.saveFailed(let status) where status == errSecMissingEntitlement {
            throw XCTSkip("Host has no shared Keychain entitlement")
        }

        for keychain in [shared, legacy] {
            try keychain.save(key: "accounts", string: "old")
            try keychain.save(key: "accounts", string: "new")
            try keychain.save(key: "refresh_token.222", string: "leftover")
            XCTAssertEqual(try keychain.readString(key: "accounts"), "new")
        }

        try legacy.deleteAll()
        XCTAssertNil(try legacy.readString(key: "accounts"))
        XCTAssertNil(try legacy.readString(key: "refresh_token.222"))
        XCTAssertEqual(try shared.readString(key: "refresh_token.222"), "leftover")

        try shared.deleteAll()
        XCTAssertNil(try shared.readString(key: "accounts"))
        XCTAssertNil(try shared.readString(key: "refresh_token.222"))
    }
}

/// Stands in for the Security framework: items by access group and name.
private final class FakeKeychainItems: @unchecked Sendable {
    private struct ID: Hashable {
        let group: String
        let key: String
    }

    var beforeAdd: ((FakeKeychainItems) -> Void)?
    var updateStatus: OSStatus?
    var listStatus: OSStatus?
    var undeletableKeys: Set<String> = []
    private(set) var calls: [String] = []
    private var storage: [ID: Data] = [:]

    func clearCalls() {
        calls = []
    }

    func insert(key: String, group: String, value: String) {
        storage[ID(group: group, key: key)] = Data(value.utf8)
    }

    func keys(inGroup group: String) -> [String] {
        storage.keys.filter { $0.group == group }.map(\.key).sorted()
    }

    private func id(_ query: [String: Any]) -> ID {
        ID(
            group: query[kSecAttrAccessGroup as String] as? String ?? "",
            key: query[kSecAttrAccount as String] as? String ?? ""
        )
    }

    var client: KeychainItemClient {
        KeychainItemClient(
            add: { [self] item in
                beforeAdd?(self)
                let id = id(item)
                calls.append("add \(id.key)")
                guard storage[id] == nil else { return errSecDuplicateItem }
                storage[id] = item[kSecValueData as String] as? Data
                return errSecSuccess
            },
            update: { [self] query, changes in
                let id = id(query)
                calls.append("update \(id.key)")
                if let updateStatus { return updateStatus }
                guard storage[id] != nil else { return errSecItemNotFound }
                storage[id] = changes[kSecValueData as String] as? Data
                return errSecSuccess
            },
            copyMatching: { [self] query in
                let id = id(query)
                guard query[kSecAttrAccount as String] == nil else {
                    guard let data = storage[id] else { return (errSecItemNotFound, nil) }
                    return (errSecSuccess, data)
                }
                if let listStatus { return (listStatus, nil) }
                let keys = keys(inGroup: id.group)
                guard !keys.isEmpty else { return (errSecItemNotFound, nil) }
                return (errSecSuccess, keys.map { [kSecAttrAccount as String: $0] })
            },
            delete: { [self] query in
                let id = id(query)
                calls.append("delete \(id.key)")
                guard !undeletableKeys.contains(id.key) else { return errSecInteractionNotAllowed }
                return storage.removeValue(forKey: id) == nil ? errSecItemNotFound : errSecSuccess
            }
        )
    }
}
