import Foundation

/// Refresh-only access-token provider for the `TaskMenuWidget` extension.
///
/// Reads OAuth state exclusively from the shared Keychain access group —
/// never the legacy app-only location; migration is exclusively the
/// containing app's responsibility (see `KeychainMigration`). Refreshes
/// through `GoogleTokenRefresher`, the same extension-safe request/response
/// policy `GoogleAuthService` uses, so the "definitive rejection" rule lives
/// in exactly one place. Never presents UI and never imports
/// `AuthenticationServices`/`AppKit`.
actor WidgetGoogleAccessTokenProvider: AccessTokenProviding {
    private let keychain: any KeychainServiceProtocol
    /// The account whose tokens this provider reads, refreshes and clears.
    private let slot: GoogleCredentialSlot
    private let refresher: GoogleTokenRefresher
    private var refreshTask: Task<String, any Error>?

    /// - Parameters:
    ///   - keychain: The shared access-group Keychain. Production callers
    ///     should pass `KeychainService(accessGroup: SharedConstants.keychainAccessGroup)`;
    ///     the default here does exactly that.
    ///   - slot: Which account to use. The default is the original sign-in.
    ///   - refresher: The shared refresh-token request/response policy.
    init(
        keychain: any KeychainServiceProtocol = KeychainService(accessGroup: SharedConstants.keychainAccessGroup),
        slot: GoogleCredentialSlot = .first,
        refresher: GoogleTokenRefresher = GoogleTokenRefresher()
    ) {
        self.keychain = keychain
        self.slot = slot
        self.refresher = refresher
    }

    func validAccessToken() async throws -> String {
        if let cached = cachedAccessTokenIfValid() {
            return cached
        }

        guard let refreshToken = try keychain.readString(key: GoogleAccountStore.key(SharedConstants.Keychain.refreshTokenKey, in: slot)),
              !refreshToken.isEmpty else {
            throw APIError.unauthorized
        }

        // Coalesce concurrent callers within this process onto one refresh.
        if let inFlight = refreshTask {
            return try await inFlight.value
        }

        let task = Task<String, any Error> {
            defer { self.refreshTask = nil }
            return try await self.performRefresh(refreshToken: refreshToken)
        }
        refreshTask = task
        return try await task.value
    }

    // MARK: - Private

    private func cachedAccessTokenIfValid() -> String? {
        // `try?` on an already-Optional-returning throw flattens to a single
        // Optional (SE-0230): a thrown error and a stored nil both read as
        // `nil` here, which is the right behavior either way.
        guard let token = try? keychain.readString(key: GoogleAccountStore.key(SharedConstants.Keychain.accessTokenKey, in: slot)),
              !token.isEmpty else {
            return nil
        }
        guard let expirationString = try? keychain.readString(key: GoogleAccountStore.key(SharedConstants.Keychain.expirationKey, in: slot)),
              let interval = Double(expirationString) else {
            return nil
        }
        let expiration = Date(timeIntervalSince1970: interval)
        guard Date() < expiration else { return nil }
        return token
    }

    private func performRefresh(refreshToken: String) async throws -> String {
        do {
            let result = try await refresher.refresh(refreshToken: refreshToken)
            try requireCurrent(refreshToken)
            persist(result: result)
            return result.accessToken
        } catch GoogleTokenRefresherError.definitiveRejection {
            try requireCurrent(refreshToken)
            // Only this account: the others' sign-ins are still good.
            try? GoogleAccountStore(keychain: keychain).clearCredentials(in: slot)
            throw APIError.unauthorized
        } catch GoogleTokenRefresherError.transient(let apiError) {
            throw apiError
        }
    }

    /// Throws when TaskMenu signed out, or signed in again, while Google was
    /// answering: the answer belongs to a sign-in that is gone.
    private func requireCurrent(_ refreshToken: String) throws {
        let stored = try keychain.readString(key: GoogleAccountStore.key(SharedConstants.Keychain.refreshTokenKey, in: slot))
        guard let stored, !stored.isEmpty else { throw APIError.unauthorized }
        // `.unauthorized` would delete the new sign-in, and a network error
        // would queue the tap as if offline.
        guard stored == refreshToken else { throw CancellationError() }
    }

    private func persist(result: GoogleTokenRefresherResult) {
        do {
            try keychain.save(key: GoogleAccountStore.key(SharedConstants.Keychain.accessTokenKey, in: slot), string: result.accessToken)
            try keychain.save(
                key: GoogleAccountStore.key(SharedConstants.Keychain.expirationKey, in: slot),
                string: String(result.expiration.timeIntervalSince1970)
            )
            // Google omits the refresh token on most refreshes; when that
            // happens, keep the one already stored rather than clearing it.
            if let newRefreshToken = result.refreshToken {
                try keychain.save(key: GoogleAccountStore.key(SharedConstants.Keychain.refreshTokenKey, in: slot), string: newRefreshToken)
            }
        } catch {
            // Best-effort persistence: the freshly refreshed access token is
            // still returned to the caller for this request even if the
            // shared write failed; the next call will refresh again.
        }
    }
}
