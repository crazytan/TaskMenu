import Foundation

/// A signed-in account as Google's userinfo endpoint describes it.
struct GoogleAccountProfile: Codable, Equatable, Sendable {
    var email: String?
    /// The stable OpenID account id. Missing in profiles saved by builds that
    /// don't know the field, including an older build run after this one.
    var sub: String?

    var displayEmail: String? {
        return trimmedNonEmpty(email)
    }

    private func trimmedNonEmpty(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }
}

/// One account in `GoogleAccountList`.
struct GoogleAccount: Codable, Equatable, Identifiable, Sendable {
    /// Google's stable account id (the OpenID `sub`), never the email, which
    /// can change.
    let id: String
    var email: String?
}

/// The accounts TaskMenu is signed in to: the content of the `accounts`
/// Keychain item. Holds no tokens.
struct GoogleAccountList: Codable, Equatable, Sendable {
    /// In the user's order.
    var accounts: [GoogleAccount] = []
    var defaultAccountID: String?
    /// The account whose tokens are in the four original Keychain items.
    /// Only a storage place: independent of the order and the default.
    var firstSlotAccountID: String?

    /// The default account if it is still listed, else the first one.
    var resolvedDefaultAccountID: String? {
        if let defaultAccountID, contains(defaultAccountID) {
            return defaultAccountID
        }
        return accounts.first?.id
    }

    func contains(_ accountID: String) -> Bool {
        accounts.contains { $0.id == accountID }
    }

    /// Where a listed account's tokens are; `nil` for an unknown account.
    func slot(of accountID: String) -> GoogleCredentialSlot? {
        guard contains(accountID) else { return nil }
        return accountID == firstSlotAccountID ? .first : .added(accountID)
    }

    mutating func remove(_ accountID: String) {
        accounts.removeAll { $0.id == accountID }
        if firstSlotAccountID == accountID { firstSlotAccountID = nil }
        if defaultAccountID == accountID { defaultAccountID = accounts.first?.id }
    }
}

/// Which Keychain items hold one account's tokens.
enum GoogleCredentialSlot: Equatable, Sendable {
    /// The four original items (`access_token`, `refresh_token`, …), which
    /// builds without multiple accounts read too.
    case first
    /// Items of an account added later, named `<item>.<account id>`.
    case added(String)
}
