import Foundation

/// One account `AppState` works with: its sign-in and its Tasks client.
@MainActor
final class GoogleAccountSession {
    /// Nil while the first slot's account is not identified yet
    /// (`GoogleAuthService.needsAccountIdentification`).
    var account: GoogleAccount?
    /// Nil for the testing window's fake accounts.
    let auth: GoogleAuthService?
    let api: any TasksAPIProtocol
    /// Google refused the sign-in, or there is none. The account stays listed
    /// and its lists are hidden until the user signs in again.
    var needsSignIn: Bool
    /// The email of an account that is not in the list, for when Google
    /// refuses the sign-in and `auth` forgets it: its unsent edits are saved
    /// under it.
    var lastKnownEmail: String?

    init(account: GoogleAccount?, auth: GoogleAuthService?, api: any TasksAPIProtocol) {
        self.account = account
        self.auth = auth
        self.api = api
        self.needsSignIn = auth.map { !$0.isSignedIn } ?? false
    }

    var email: String? { account?.email ?? auth?.accountProfile?.displayEmail ?? lastKnownEmail }
}

/// An account as Settings and the list picker show it.
struct SignedInAccount: Equatable, Identifiable, Sendable {
    let id: String
    var email: String?
    /// The one the widget shows.
    var isDefault: Bool
    var needsSignIn: Bool

    var displayName: String { email ?? "Google Account" }
}
