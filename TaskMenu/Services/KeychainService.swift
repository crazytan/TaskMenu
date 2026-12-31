import Foundation
import Security

enum KeychainError: Error, Sendable {
    case saveFailed(OSStatus)
    case readFailed(OSStatus)
    case deleteFailed(OSStatus)
    case unexpectedData
}

protocol KeychainServiceProtocol: Sendable {
    func save(key: String, data: Data) throws
    func save(key: String, string: String) throws
    func read(key: String) throws -> Data?
    func readString(key: String) throws -> String?
    func delete(key: String) throws
    func deleteAll() throws
}

private final class TestKeychainStore: @unchecked Sendable {
    static let shared = TestKeychainStore()

    private let lock = NSLock()
    private var storage: [String: [String: Data]] = [:]

    func save(service: String, key: String, data: Data) {
        lock.lock()
        defer { lock.unlock() }

        var serviceStorage = storage[service] ?? [:]
        serviceStorage[key] = data
        storage[service] = serviceStorage
    }

    func read(service: String, key: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }

        return storage[service]?[key]
    }

    func delete(service: String, key: String) {
        lock.lock()
        defer { lock.unlock() }

        storage[service]?[key] = nil
        if storage[service]?.isEmpty == true {
            storage[service] = nil
        }
    }

    func deleteAll(service: String) {
        lock.lock()
        defer { lock.unlock() }

        storage[service] = nil
    }
}

/// The Security framework calls `KeychainService` makes, replaceable in tests.
struct KeychainItemClient: Sendable {
    var add: @Sendable (_ item: [String: Any]) -> OSStatus
    var update: @Sendable (_ query: [String: Any], _ changes: [String: Any]) -> OSStatus
    var copyMatching: @Sendable (_ query: [String: Any]) -> (status: OSStatus, result: Any?)
    var delete: @Sendable (_ query: [String: Any]) -> OSStatus

    static let system = KeychainItemClient(
        add: { SecItemAdd($0 as CFDictionary, nil) },
        update: { SecItemUpdate($0 as CFDictionary, $1 as CFDictionary) },
        copyMatching: { query in
            var result: AnyObject?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            return (status, result)
        },
        delete: { SecItemDelete($0 as CFDictionary) }
    )
}

struct KeychainService: KeychainServiceProtocol, Sendable {
    let service: String
    /// An explicit group uses only that group's data-protection keychain.
    /// With no group, use only the legacy file-based login keychain. Never
    /// issue an unqualified data-protection query: it can match the shared
    /// credentials and let migration cleanup delete the current sign-in.
    let accessGroup: String?
    private let testStore: TestKeychainStore?
    private let items: KeychainItemClient

    /// Where the released pre-widget Mac app kept its sign-in, or nil on iOS,
    /// where that never existed. iOS has one Keychain: a store with no group
    /// there also matches the shared group's items, so cleaning it up as a
    /// legacy copy would delete the current sign-in.
    static var legacyLoginKeychain: KeychainService? {
        #if os(macOS)
        KeychainService()
        #else
        nil
        #endif
    }

    init(
        service: String = SharedConstants.Keychain.service,
        accessGroup: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        items: KeychainItemClient = .system
    ) {
        self.service = service
        self.accessGroup = accessGroup
        self.items = items
        // Hosted unit tests launch the app target, so avoid touching the login keychain entirely.
        self.testStore = environment["XCTestConfigurationFilePath"] == nil ? nil : .shared
    }

    func save(key: String, data: Data) throws {
        if let testStore {
            testStore.save(service: testStoreKey, key: key, data: data)
            return
        }

        try saveItem(key: key, data: data, useDataProtection: accessGroup != nil)
    }

    func save(key: String, string: String) throws {
        guard let data = string.data(using: .utf8) else {
            throw KeychainError.unexpectedData
        }
        try save(key: key, data: data)
    }

    func read(key: String) throws -> Data? {
        if let testStore {
            return testStore.read(service: testStoreKey, key: key)
        }

        return try copyItem(key: key, useDataProtection: accessGroup != nil)
    }

    func readString(key: String) throws -> String? {
        guard let data = try read(key: key) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func delete(key: String) throws {
        if let testStore {
            testStore.delete(service: testStoreKey, key: key)
            return
        }

        let status = deleteItem(key: key, useDataProtection: accessGroup != nil)
        guard status == errSecSuccess
            || status == errSecItemNotFound
            || status == errSecMissingEntitlement else {
            throw KeychainError.deleteFailed(status)
        }
    }

    /// Deletes every item TaskMenu has in this location, whatever its name:
    /// an interrupted change can leave token items no account list mentions.
    /// Tries them all even if one fails, then throws the first error.
    func deleteAll() throws {
        if let testStore {
            testStore.deleteAll(service: testStoreKey)
            return
        }

        var firstError: (any Error)?
        // The original items by name as well, so they go even if listing fails.
        var keys: Set<String> = [
            SharedConstants.Keychain.accessTokenKey,
            SharedConstants.Keychain.refreshTokenKey,
            SharedConstants.Keychain.expirationKey,
            SharedConstants.Keychain.accountProfileKey,
        ]
        do {
            keys.formUnion(try storedKeys(useDataProtection: accessGroup != nil))
        } catch {
            firstError = error
        }
        // One by one for reliability across macOS versions.
        for key in keys.sorted() {
            do {
                try delete(key: key)
            } catch {
                firstError = firstError ?? error
            }
        }
        if let firstError { throw firstError }
    }

    // MARK: - SecItem Helpers

    /// XCTest in-memory store key: composite of `service` and `accessGroup`
    /// so a shared-group instance and a legacy (no-group) instance sharing
    /// the same `service` string remain distinct stores under test, matching
    /// the two production locations (legacy login vs shared data protection).
    private var testStoreKey: String {
        guard let accessGroup else { return service }
        return "\(service)#\(accessGroup)"
    }

    // The released pre-widget app lacked an application-identifier entitlement
    // and saved to the login keychain. Keep that migration source disjoint
    // from all shared data-protection items, including on subsequent launches.
    private func locationQuery(useDataProtection: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        query[kSecUseDataProtectionKeychain as String] = useDataProtection
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }

    private func baseQuery(key: String, useDataProtection: Bool) -> [String: Any] {
        var query = locationQuery(useDataProtection: useDataProtection)
        query[kSecAttrAccount as String] = key
        return query
    }

    /// Changes an existing item in place and adds it only when there is none.
    /// Deleting it first would let the widget, another process, read in
    /// between and find nothing.
    private func saveItem(key: String, data: Data, useDataProtection: Bool) throws {
        let query = baseQuery(key: key, useDataProtection: useDataProtection)
        let changes: [String: Any] = [kSecValueData as String: data]

        var status = items.update(query, changes)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = useDataProtection
                ? kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
                : kSecAttrAccessibleAfterFirstUnlock
            status = items.add(item)
            if status == errSecDuplicateItem {
                // The other process added it since the update.
                status = items.update(query, changes)
            }
        }
        guard status == errSecSuccess else {
            throw KeychainError.saveFailed(status)
        }
    }

    private func copyItem(key: String, useDataProtection: Bool) throws -> Data? {
        var query = baseQuery(key: key, useDataProtection: useDataProtection)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        let (status, result) = items.copyMatching(query)

        if status == errSecItemNotFound {
            return nil
        }

        guard status == errSecSuccess else {
            throw KeychainError.readFailed(status)
        }

        return result as? Data
    }

    /// The names of all items in this location. Reads attributes only, never
    /// their contents.
    private func storedKeys(useDataProtection: Bool) throws -> [String] {
        var query = locationQuery(useDataProtection: useDataProtection)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll

        let (status, result) = items.copyMatching(query)
        // Without the entitlement there can be no items, as in `delete(key:)`.
        if status == errSecItemNotFound || status == errSecMissingEntitlement {
            return []
        }
        guard status == errSecSuccess else {
            throw KeychainError.readFailed(status)
        }
        let attributes = result as? [[String: Any]] ?? []
        return attributes.compactMap { $0[kSecAttrAccount as String] as? String }
    }

    private func deleteItem(key: String, useDataProtection: Bool) -> OSStatus {
        items.delete(baseQuery(key: key, useDataProtection: useDataProtection))
    }
}
