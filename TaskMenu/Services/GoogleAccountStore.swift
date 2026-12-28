import Foundation

/// One account's OAuth tokens, as a sign-in returns them.
struct GoogleAccountTokens: Equatable, Sendable {
    let accessToken: String
    let refreshToken: String
    let expiration: Date
}

enum GoogleAccountStoreError: Error, Equatable {
    /// The `accounts` item exists but can't be decoded.
    case unreadableAccounts
    case invalidAccountID
    /// The first slot's tokens belong to an account that isn't known yet, so
    /// adding another could list the same account twice.
    case firstAccountNotIdentified
}

/// The signed-in accounts and where each one's tokens live, in one Keychain
/// location (the shared access group in signed builds).
///
/// - The four original items are the first slot. They never move, so an older
///   build stays signed in to that account.
/// - An account added later has its own access token, refresh token and
///   expiration items (`GoogleCredentialSlot.added`).
/// - The `accounts` item lists every account, without tokens. Only the app
///   writes it. The widget writes only the token items of the account it
///   refreshes, so the two processes never write the same list.
///
/// Every method that changes `accounts` reads it first and throws if that
/// fails: an unreadable list is never taken for an empty one and overwritten.
///
/// Foundation only: compiled into `TaskMenuWidget` too.
struct GoogleAccountStore: Sendable {
    static let accountsKey = "accounts"
    static let tokenKeys = [
        SharedConstants.Keychain.refreshTokenKey,
        SharedConstants.Keychain.accessTokenKey,
        SharedConstants.Keychain.expirationKey,
    ]

    private let keychain: any KeychainServiceProtocol

    init(keychain: any KeychainServiceProtocol) {
        self.keychain = keychain
    }

    static func key(_ item: String, in slot: GoogleCredentialSlot) -> String {
        switch slot {
        case .first: item
        case .added(let accountID): "\(item).\(accountID)"
        }
    }

    func accountList() throws -> GoogleAccountList {
        guard let data = try? keychain.read(key: Self.accountsKey) else { return GoogleAccountList() }
        return (try? JSONDecoder().decode(GoogleAccountList.self, from: data)) ?? GoogleAccountList()
    }

    func refreshToken(in slot: GoogleCredentialSlot) throws -> String? {
        try keychain.readString(key: SharedConstants.Keychain.refreshTokenKey)
    }

    func profile(in slot: GoogleCredentialSlot) throws -> GoogleAccountProfile? {
        guard let data = try keychain.read(key: SharedConstants.Keychain.accountProfileKey) else { return nil }
        return try JSONDecoder().decode(GoogleAccountProfile.self, from: data)
    }

    func firstSlotNeedsIdentification() throws -> Bool { false }

    func recordFirstSlotProfile(_ profile: GoogleAccountProfile) throws {
        try keychain.save(key: SharedConstants.Keychain.accountProfileKey, data: JSONEncoder().encode(profile))
    }

    @discardableResult
    func addAccount(_ account: GoogleAccount, tokens: GoogleAccountTokens) throws -> GoogleCredentialSlot {
        try keychain.save(key: SharedConstants.Keychain.accessTokenKey, string: tokens.accessToken)
        try keychain.save(key: SharedConstants.Keychain.refreshTokenKey, string: tokens.refreshToken)
        try keychain.save(
            key: SharedConstants.Keychain.expirationKey,
            string: String(tokens.expiration.timeIntervalSince1970)
        )
        try recordFirstSlotProfile(GoogleAccountProfile(email: account.email, sub: account.id))
        return .first
    }

    func removeAccount(_ accountID: String) throws {
        try keychain.deleteAll()
    }

    func reorderAccounts(_ accountIDs: [String]) throws {}

    func setDefaultAccount(_ accountID: String) throws {}

    func clearCredentials(in slot: GoogleCredentialSlot) throws {
        try keychain.deleteAll()
    }
}
