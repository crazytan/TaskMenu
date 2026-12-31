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

    // MARK: - Reading

    /// An empty list when there is no `accounts` item. Throws when the item
    /// can't be read or decoded.
    func accountList() throws -> GoogleAccountList {
        guard let data = try keychain.read(key: Self.accountsKey) else { return GoogleAccountList() }
        do {
            return try JSONDecoder().decode(GoogleAccountList.self, from: data)
        } catch {
            throw GoogleAccountStoreError.unreadableAccounts
        }
    }

    func refreshToken(in slot: GoogleCredentialSlot) throws -> String? {
        let token = try keychain.readString(key: Self.key(SharedConstants.Keychain.refreshTokenKey, in: slot))
        return token?.isEmpty == false ? token : nil
    }

    /// The first slot's profile is its own item, which older builds read. An
    /// added account's is its entry in `accounts`.
    func profile(in slot: GoogleCredentialSlot) throws -> GoogleAccountProfile? {
        switch slot {
        case .first:
            guard let data = try keychain.read(key: SharedConstants.Keychain.accountProfileKey) else { return nil }
            return try JSONDecoder().decode(GoogleAccountProfile.self, from: data)
        case .added(let accountID):
            return try accountList().accounts.first { $0.id == accountID }
                .map { GoogleAccountProfile(email: $0.email, sub: $0.id) }
        }
    }

    /// The account the widget shows: the default one. The first slot while no
    /// account is listed yet, or the list can't be read.
    var widgetSlot: GoogleCredentialSlot {
        guard let list = try? accountList(), let accountID = list.resolvedDefaultAccountID else { return .first }
        return list.slot(of: accountID) ?? .first
    }

    // MARK: - First Slot

    /// Whether the first slot holds a sign-in that `accounts` doesn't name
    /// yet, or names wrongly. That is so after upgrading, and after an older
    /// build signed in: it drops `sub` when it saves the profile. Fetch the
    /// profile and pass it to `recordFirstSlotProfile(_:)`.
    func firstSlotNeedsIdentification() throws -> Bool {
        guard try refreshToken(in: .first) != nil else { return false }
        let list = try accountList()
        // An undecodable profile is replaced by the fetched one.
        guard let accountID = (try? profile(in: .first))?.sub else { return true }
        return accountID != list.firstSlotAccountID
    }

    /// Saves the profile Google returned for the first slot's tokens and
    /// makes `accounts` name that account:
    /// - An account listed for this slot before has lost its tokens to the
    ///   new one, so its entry goes.
    /// - If the new one was also added separately, the two become one entry.
    ///   The first slot's sign-in is the newer, so it is the one kept.
    func recordFirstSlotProfile(_ profile: GoogleAccountProfile) throws {
        try keychain.save(key: SharedConstants.Keychain.accountProfileKey, data: JSONEncoder().encode(profile))
        // Without an id (Google always sends one) the account can't be listed.
        guard let accountID = profile.sub else { return }
        try Self.validate(accountID)

        var list = try accountList()
        let previousID = list.firstSlotAccountID
        if previousID != accountID, list.contains(accountID) {
            try clearCredentials(in: .added(accountID))
        }

        let account = GoogleAccount(id: accountID, email: profile.email)
        let previousIndex = list.accounts.firstIndex { $0.id == previousID }
        if let index = list.accounts.firstIndex(where: { $0.id == accountID }) {
            list.accounts[index] = account
        } else {
            list.accounts.insert(account, at: previousIndex ?? 0)
        }
        if let previousID, previousID != accountID {
            list.accounts.removeAll { $0.id == previousID }
            if list.defaultAccountID == previousID { list.defaultAccountID = accountID }
        }
        list.firstSlotAccountID = accountID
        if list.defaultAccountID == nil { list.defaultAccountID = accountID }
        try save(list)
    }

    // MARK: - Changing Accounts

    /// Stores a sign-in and lists its account, last in the order. An account
    /// already listed keeps its place and gets the new tokens. The first slot
    /// is used when no account has it.
    ///
    /// Tokens are written first and `accounts` last: a crash in between leaves
    /// token items nobody lists, never a listed account without a sign-in.
    @discardableResult
    func addAccount(_ account: GoogleAccount, tokens: GoogleAccountTokens) throws -> GoogleCredentialSlot {
        try Self.validate(account.id)
        var list = try accountList()
        guard try !firstSlotNeedsIdentification() else {
            throw GoogleAccountStoreError.firstAccountNotIdentified
        }

        let listedSlot = list.slot(of: account.id)
        let slot = listedSlot ?? (list.firstSlotAccountID == nil ? .first : .added(account.id))
        do {
            try save(tokens, in: slot)
            if slot == .first {
                let profile = GoogleAccountProfile(email: account.email, sub: account.id)
                try keychain.save(
                    key: SharedConstants.Keychain.accountProfileKey,
                    data: JSONEncoder().encode(profile)
                )
            }
            if let index = list.accounts.firstIndex(where: { $0.id == account.id }) {
                list.accounts[index] = account
            } else {
                list.accounts.append(account)
            }
            if slot == .first { list.firstSlotAccountID = account.id }
            if list.defaultAccountID == nil { list.defaultAccountID = account.id }
            try save(list)
        } catch {
            // A new account that couldn't be listed leaves nothing behind.
            if listedSlot == nil { try? clearCredentials(in: slot) }
            throw error
        }
        return slot
    }

    /// Deletes one account's tokens, then its entry in `accounts`. No other
    /// account's items are touched, and nothing moves into a freed first slot.
    /// If a token can't be deleted, the account stays listed.
    func removeAccount(_ accountID: String) throws {
        var list = try accountList()
        guard let slot = list.slot(of: accountID) else { return }
        try clearCredentials(in: slot)
        list.remove(accountID)
        try save(list)
    }

    /// Puts the accounts in the given order. Ids that aren't listed are
    /// ignored, and listed ones that are missing keep their order at the end.
    func reorderAccounts(_ accountIDs: [String]) throws {
        var list = try accountList()
        var remaining = list.accounts
        var ordered: [GoogleAccount] = []
        for accountID in accountIDs {
            if let index = remaining.firstIndex(where: { $0.id == accountID }) {
                ordered.append(remaining.remove(at: index))
            }
        }
        list.accounts = ordered + remaining
        try save(list)
    }

    /// Does nothing for an account that isn't listed.
    func setDefaultAccount(_ accountID: String) throws {
        var list = try accountList()
        guard list.contains(accountID) else { return }
        list.defaultAccountID = accountID
        try save(list)
    }

    /// Deletes one account's tokens and leaves `accounts` alone: what the app
    /// and the widget do when Google rejects a sign-in. A listed account
    /// without tokens is one that has to sign in again.
    ///
    /// Tries every item even if one fails, then throws the first error.
    func clearCredentials(in slot: GoogleCredentialSlot) throws {
        var items = Self.tokenKeys
        if slot == .first { items.append(SharedConstants.Keychain.accountProfileKey) }
        var firstError: (any Error)?
        for item in items {
            do {
                try keychain.delete(key: Self.key(item, in: slot))
            } catch {
                firstError = firstError ?? error
            }
        }
        if let firstError { throw firstError }
    }

    // MARK: - Private

    private func save(_ tokens: GoogleAccountTokens, in slot: GoogleCredentialSlot) throws {
        try keychain.save(
            key: Self.key(SharedConstants.Keychain.refreshTokenKey, in: slot),
            string: tokens.refreshToken
        )
        try keychain.save(
            key: Self.key(SharedConstants.Keychain.accessTokenKey, in: slot),
            string: tokens.accessToken
        )
        try keychain.save(
            key: Self.key(SharedConstants.Keychain.expirationKey, in: slot),
            string: String(tokens.expiration.timeIntervalSince1970)
        )
    }

    private func save(_ list: GoogleAccountList) throws {
        guard !list.accounts.isEmpty else {
            try keychain.delete(key: Self.accountsKey)
            return
        }
        try keychain.save(key: Self.accountsKey, data: JSONEncoder().encode(list))
    }

    /// Ids become part of item names, so accept only what Google's look like
    /// (digits) plus letters, `-` and `_`.
    private static func validate(_ accountID: String) throws {
        let isValid = !accountID.isEmpty && accountID.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_")
        }
        guard isValid else { throw GoogleAccountStoreError.invalidAccountID }
    }
}
