import Foundation

/// TaskMenu's accounts as the widget needs them: their order, their emails
/// and where each one's sign-in is. Read from the shared Keychain when it is
/// needed; the shared snapshot has only the account IDs.
struct TaskWidgetAccounts: Sendable {
    private let list: GoogleAccountList

    init(keychain: any KeychainServiceProtocol) {
        list = (try? GoogleAccountStore(keychain: keychain).accountList()) ?? GoogleAccountList()
    }

    /// In the user's order. Empty until the only account is identified.
    var ids: [String] { list.accounts.map(\.id) }

    /// The account of a list saved without one: the only one there was, or
    /// the one an older version shared.
    func id(of listSnapshot: TaskWidgetListSnapshot) -> String? {
        listSnapshot.accountID ?? list.resolvedDefaultAccountID
    }

    func email(of accountID: String?) -> String? {
        list.accounts.first { $0.id == accountID }?.email
    }

    /// Where the sign-in for a list is. Nil when its account was removed. A
    /// list the snapshot doesn't have is taken for one of the default account.
    func slot(ofList listID: String, in snapshot: TaskWidgetSnapshot) -> GoogleCredentialSlot? {
        slot(ofAccount: snapshot.lists.first { $0.id == listID }?.accountID ?? list.resolvedDefaultAccountID)
    }

    func slot(ofAccount accountID: String?) -> GoogleCredentialSlot? {
        guard let accountID, !list.accounts.isEmpty else { return .first }
        return list.slot(of: accountID)
    }

    /// Google refused the sign-in in `slot`: deletes it, so that TaskMenu asks
    /// for a new one, and its account's tasks. The other accounts stay; when
    /// none is signed in, everything goes. Returns whether the snapshot changed.
    static func handleRejection(
        of slot: GoogleCredentialSlot, keychain: any KeychainServiceProtocol, store: TaskWidgetSnapshotStore
    ) -> Bool {
        let accountStore = GoogleAccountStore(keychain: keychain)
        try? accountStore.clearCredentials(in: slot)
        let list = TaskWidgetAccounts(keychain: keychain).list
        let signedIn = list.accounts.filter { account in
            guard let other = list.slot(of: account.id), other != slot else { return false }
            return ((try? accountStore.refreshToken(in: other)) ?? nil) != nil
        }
        guard !signedIn.isEmpty, let rejected = list.accounts.first(where: { list.slot(of: $0.id) == slot }) else {
            return (try? store.clear()) != nil
        }
        return (try? store.removeLists(ofAccount: rejected.id, defaultAccountID: list.resolvedDefaultAccountID)) != nil
    }
}
