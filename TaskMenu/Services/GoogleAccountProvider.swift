import Foundation

/// A finished sign-in that is not stored yet.
struct GoogleAccountSignIn: Equatable, Sendable {
    let account: GoogleAccount
    let tokens: GoogleAccountTokens
}

/// Where `AppState` gets its Google accounts from. The first slot's session is
/// not opened here: it is always the `GoogleAuthService` that `AppState`
/// itself holds.
@MainActor
protocol GoogleAccountProviding: AnyObject {
    func accountList() throws -> GoogleAccountList
    /// Opens the session of an account outside the first slot.
    func makeSession(for account: GoogleAccount) -> GoogleAccountSession
    /// Opens Google's account chooser. Stores nothing. `email` preselects an
    /// account to sign in to again.
    func signIn(email: String?) async throws -> GoogleAccountSignIn
    /// Stores a sign-in and lists its account; one already listed gets the
    /// new sign-in. Returns where it was stored.
    func addAccount(_ signIn: GoogleAccountSignIn) throws -> GoogleCredentialSlot
    /// Deletes one account's credentials and its entry. Doesn't revoke.
    func removeAccount(_ accountID: String) throws
    func reorderAccounts(_ accountIDs: [String]) throws
    func setDefaultAccount(_ accountID: String) throws
}

/// The accounts in the Keychain (`GoogleAccountStore`).
@MainActor
final class KeychainGoogleAccountProvider: GoogleAccountProviding {
    private let store: GoogleAccountStore
    private let makeAuthService: @MainActor (GoogleCredentialSlot) -> GoogleAuthService
    private let makeAPI: @MainActor (GoogleAuthService) -> any TasksAPIProtocol

    /// `keychain` must be the one the app's `GoogleAuthService` uses.
    init(
        keychain: any KeychainServiceProtocol = KeychainService(accessGroup: SharedConstants.keychainAccessGroup),
        makeAuthService: (@MainActor (GoogleCredentialSlot) -> GoogleAuthService)? = nil,
        makeAPI: @escaping @MainActor (GoogleAuthService) -> any TasksAPIProtocol = { GoogleTasksAPI(authService: $0) }
    ) {
        self.store = GoogleAccountStore(keychain: keychain)
        self.makeAuthService = makeAuthService ?? { GoogleAuthService(keychain: keychain, slot: $0) }
        self.makeAPI = makeAPI
    }

    func accountList() throws -> GoogleAccountList {
        try store.accountList()
    }

    func makeSession(for account: GoogleAccount) -> GoogleAccountSession {
        let auth = makeAuthService(.added(account.id))
        return GoogleAccountSession(account: account, auth: auth, api: makeAPI(auth))
    }

    func signIn(email: String?) async throws -> GoogleAccountSignIn {
        // Any slot will do: this sign-in touches none.
        try await signInService.signInAnotherAccount(email: email)
    }

    /// Kept, because it holds the web authentication session while it is open.
    private lazy var signInService = makeAuthService(.added("sign-in"))

    func addAccount(_ signIn: GoogleAccountSignIn) throws -> GoogleCredentialSlot {
        try store.addAccount(signIn.account, tokens: signIn.tokens)
    }

    func removeAccount(_ accountID: String) throws {
        try store.removeAccount(accountID)
    }

    func reorderAccounts(_ accountIDs: [String]) throws {
        try store.reorderAccounts(accountIDs)
    }

    func setDefaultAccount(_ accountID: String) throws {
        try store.setDefaultAccount(accountID)
    }
}
