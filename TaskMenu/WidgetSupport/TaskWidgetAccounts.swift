import Foundation

/// TaskMenu's accounts as the widget needs them: their order, their emails
/// and where each one's sign-in is. Read from the shared Keychain when it is
/// needed; the shared snapshot has only the account IDs.
struct TaskWidgetAccounts: Sendable {
    /// Names a picked list that is gone from the snapshot while
    /// `mayNeedSignIn(forList:in:)`, which also takes its title.
    static let signedOutListTitle = "Signed-out list"

    private let store: GoogleAccountStore
    private let list: GoogleAccountList

    init(keychain: any KeychainServiceProtocol) {
        store = GoogleAccountStore(keychain: keychain)
        list = (try? store.accountList()) ?? GoogleAccountList()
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

    /// Whether a list may be gone from the snapshot because Google refused its
    /// account's sign-in, which takes that account's lists out. Nothing says
    /// whose list it was, so any account without a sign-in counts. One that
    /// can't be read now, as on a locked device, doesn't.
    func mayNeedSignIn(forList listID: String, in snapshot: TaskWidgetSnapshot) -> Bool {
        guard !snapshot.lists.contains(where: { $0.id == listID }) else { return false }
        return list.accounts.contains { account in
            guard let slot = list.slot(of: account.id) else { return false }
            do { return try store.refreshToken(in: slot) == nil } catch { return false }
        }
    }

    /// Where the sign-in for a list is. Nil when its account was removed, or
    /// may have to sign in again. Any other list the snapshot doesn't have is
    /// taken for one of the default account.
    func slot(ofList listID: String, in snapshot: TaskWidgetSnapshot) -> GoogleCredentialSlot? {
        guard !mayNeedSignIn(forList: listID, in: snapshot) else { return nil }
        return slot(ofAccount: snapshot.lists.first { $0.id == listID }?.accountID ?? list.resolvedDefaultAccountID)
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
