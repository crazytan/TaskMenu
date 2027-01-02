#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif
import AuthenticationServices
import CryptoKit
import Foundation
import os

private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "TaskMenu", category: "Auth")

enum GoogleAuthError: LocalizedError, Sendable {
    case authorizationFailed(String)
    case canceled
    case invalidCallback
    case invalidState
    case secureRandomGenerationFailed(OSStatus)
    case tokenExchangeFailed(String)
    case unableToStartAuthenticationSession
    case missingTasksPermission
    /// Add Account only: Google did not say which account signed in, so its
    /// tokens can't be stored.
    case accountNotIdentified

    var errorDescription: String? {
        switch self {
        case .authorizationFailed(let message):
            return "Authorization failed: \(message)"
        case .canceled:
            return "Sign in was canceled."
        case .invalidCallback:
            return "Google returned an invalid sign-in response."
        case .invalidState:
            return "Google returned a sign-in response that did not match this session."
        case .secureRandomGenerationFailed(let status):
            return "Unable to generate a secure random value for sign in (OSStatus \(status))."
        case .tokenExchangeFailed(let message):
            return "Google token exchange failed: \(message)"
        case .unableToStartAuthenticationSession:
            return "Unable to start the Google sign-in session."
        case .missingTasksPermission:
            return "Google Tasks access was not granted. Please sign in again and allow access to your tasks."
        case .accountNotIdentified:
            return "Google did not say which account signed in. Please try again."
        }
    }
}

enum OAuthCallbackParser {
    static func authorizationCode(
        from callbackURL: URL,
        expectedState: String,
        expectedScheme: String,
        expectedPath: String = Constants.googleRedirectPath
    ) throws -> String {
        guard callbackURL.scheme?.lowercased() == expectedScheme.lowercased(),
              callbackURL.path == expectedPath,
              let components = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false) else {
            throw GoogleAuthError.invalidCallback
        }

        let queryItems = responseQueryItems(from: components)

        if let error = queryItems.first(where: { $0.name == "error" })?.value {
            throw GoogleAuthError.authorizationFailed(error)
        }

        guard queryItems.first(where: { $0.name == "state" })?.value == expectedState else {
            throw GoogleAuthError.invalidState
        }

        guard let code = queryItems.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw GoogleAuthError.invalidCallback
        }

        return code
    }

    private static func responseQueryItems(from components: URLComponents) -> [URLQueryItem] {
        if let queryItems = components.queryItems, !queryItems.isEmpty {
            return queryItems
        }

        guard let fragment = components.fragment,
              let fragmentComponents = URLComponents(string: "?\(fragment)") else {
            return []
        }
        return fragmentComponents.queryItems ?? []
    }
}

@MainActor
protocol WebAuthenticating: AnyObject {
    func authenticate(
        url: URL,
        callbackScheme: String,
        presentationContextProvider: any ASWebAuthenticationPresentationContextProviding
    ) async throws -> URL
}

@MainActor
final class ASWebAuthenticationSessionAuthenticator: WebAuthenticating {
    private var webAuthSession: ASWebAuthenticationSession?

    func authenticate(
        url: URL,
        callbackScheme: String,
        presentationContextProvider: any ASWebAuthenticationPresentationContextProviding
    ) async throws -> URL {
        finishAuthenticationSession()
        defer { webAuthSession = nil }

        return try await withCheckedThrowingContinuation { continuation in
            let session = Self.makeSession(
                url: url,
                callbackScheme: callbackScheme,
                continuation: continuation
            )
            session.presentationContextProvider = presentationContextProvider
            session.prefersEphemeralWebBrowserSession = false

            webAuthSession = session

            guard session.start() else {
                webAuthSession = nil
                continuation.resume(throwing: GoogleAuthError.unableToStartAuthenticationSession)
                return
            }
        }
    }

    private nonisolated static func makeSession(
        url: URL,
        callbackScheme: String,
        continuation: CheckedContinuation<URL, any Error>
    ) -> ASWebAuthenticationSession {
        ASWebAuthenticationSession(
            url: url,
            callback: .customScheme(callbackScheme)
        ) { callbackURL, error in
            if let error {
                continuation.resume(throwing: webAuthenticationError(from: error))
                return
            }

            guard let callbackURL else {
                continuation.resume(throwing: GoogleAuthError.invalidCallback)
                return
            }

            continuation.resume(returning: callbackURL)
        }
    }

    private func finishAuthenticationSession() {
        webAuthSession?.cancel()
        webAuthSession = nil
    }
}

@MainActor
final class GoogleAuthService: Sendable {
    /// Current storage location: the shared Keychain access group when
    /// `SharedConstants.keychainAccessGroup` resolves (signed builds), or
    /// the same legacy location as `legacyKeychain` otherwise (unsigned
    /// dev/CI builds) — see the `keychain` default below. All new token and
    /// profile writes go here.
    private let keychain: any KeychainServiceProtocol
    /// The app's pre-widget storage location, only the file-based login
    /// keychain (no data-protection queries). Used as the migration source and,
    /// defensively, cleared alongside `keychain` on sign-out so an old
    /// token can never resurrect a session. Nil on iOS, which has none.
    private let legacyKeychain: (any KeychainServiceProtocol)?
    /// Which account's items this session reads and writes.
    private let slot: GoogleCredentialSlot
    private let accountStore: GoogleAccountStore
    private let session: URLSession
    private let webAuthenticator: any WebAuthenticating
    // Credential-free launches (including --testing-window) never refresh
    // tokens, so do not resolve OAuth configuration until it is needed.
    private lazy var tokenRefresher = GoogleTokenRefresher(session: session)
    private let presentationContextProvider = AuthenticationPresentationContextProvider()

    private(set) var accessToken: String?
    private(set) var refreshToken: String?
    private(set) var tokenExpiration: Date?
    private(set) var accountProfile: GoogleAccountProfile?
    private var refreshTask: Task<Void, any Error>?

    var isSignedIn: Bool {
        refreshToken != nil
    }

    var isTokenExpired: Bool {
        guard let expiration = tokenExpiration else { return true }
        return Date() >= expiration
    }

    /// - Parameters:
    ///   - keychain: Where tokens/profile are read from and written to. The
    ///     default resolves to the shared access group in signed builds and
    ///     uses the file-based login keychain when no group is resolved.
    ///   - legacyKeychain: The app's legacy (pre-widget) storage location,
    ///     used as the one-time migration source and cleared on sign-out.
    ///     Nil, the default on iOS, skips both.
    ///   - slot: The account's place in the Keychain. Only the first slot has
    ///     a legacy copy, so only it migrates.
    ///   - migration: Override for tests. Defaults to a real
    ///     `KeychainMigration`, gated to a safe no-op whenever
    ///     `SharedConstants.keychainAccessGroup` is unresolved.
    init(
        keychain: any KeychainServiceProtocol = KeychainService(accessGroup: SharedConstants.keychainAccessGroup),
        legacyKeychain: (any KeychainServiceProtocol)? = KeychainService.legacyLoginKeychain,
        slot: GoogleCredentialSlot = .first,
        migration: (any KeychainMigrationCoordinating)? = nil,
        session: URLSession = .googleAPI,
        webAuthenticator: (any WebAuthenticating)? = nil
    ) {
        self.keychain = keychain
        self.legacyKeychain = legacyKeychain
        self.slot = slot
        self.accountStore = GoogleAccountStore(keychain: keychain)
        self.session = session
        self.webAuthenticator = webAuthenticator ?? ASWebAuthenticationSessionAuthenticator()

        if slot == .first, let legacyKeychain {
            let migrationCoordinator = migration ?? KeychainMigration(
                legacyKeychain: legacyKeychain,
                sharedKeychain: SharedConstants.keychainAccessGroup != nil ? keychain : nil
            )
            migrationCoordinator.migrateIfNeeded()
        }

        loadTokens()
    }

    // MARK: - Sign In

    func signIn() async throws {
        let tokenResponse: TokenResponse
        do {
            tokenResponse = try await requestTokens(prompt: "consent")
        } catch GoogleAuthError.missingTasksPermission {
            clearOwnCredentials()
            throw GoogleAuthError.missingTasksPermission
        }

        accessToken = tokenResponse.accessToken
        refreshToken = tokenResponse.refreshToken ?? refreshToken
        tokenExpiration = tokenResponse.expiration
        saveTokens()
        await refreshAccountProfile()
    }

    /// Signs in to an account of the user's choice next to the ones already
    /// here. Changes and stores nothing, neither in this session nor in the
    /// Keychain: the caller passes the result to `GoogleAccountStore`, and
    /// only once Google has said which account it is.
    ///
    /// `email` preselects the account to sign in to again.
    func signInAnotherAccount(email: String? = nil) async throws -> GoogleAccountSignIn {
        let tokenResponse = try await requestTokens(prompt: "select_account consent", loginHint: email)
        let profile = try await fetchAccountProfile(accessToken: tokenResponse.accessToken)
        guard let accountID = profile.sub, !accountID.isEmpty else {
            throw GoogleAuthError.accountNotIdentified
        }
        guard let refreshToken = tokenResponse.refreshToken, !refreshToken.isEmpty else {
            throw GoogleAuthError.tokenExchangeFailed("Google did not return a refresh token.")
        }
        return GoogleAccountSignIn(
            account: GoogleAccount(id: accountID, email: profile.displayEmail),
            tokens: GoogleAccountTokens(
                accessToken: tokenResponse.accessToken,
                refreshToken: refreshToken,
                expiration: tokenResponse.expiration
            )
        )
    }

    /// Google's sign-in page, then its answer exchanged for tokens.
    private func requestTokens(prompt: String, loginHint: String? = nil) async throws -> TokenResponse {
        let codeVerifier = try generateCodeVerifier()
        let codeChallenge = generateCodeChallenge(from: codeVerifier)
        let state = try generateState()
        let nonce = try generateState()
        let redirectScheme = Constants.googleRedirectScheme
        let redirectURI = Constants.googleRedirectURI

        var components = URLComponents(string: Constants.googleAuthURL)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: Constants.googleClientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: Constants.googleAuthScopes),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: prompt),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "nonce", value: nonce),
        ]
        if let loginHint {
            components.queryItems?.append(URLQueryItem(name: "login_hint", value: loginHint))
        }

        guard let authURL = components.url else {
            throw GoogleAuthError.invalidCallback
        }

        let callbackURL = try await webAuthenticator.authenticate(
            url: authURL,
            callbackScheme: redirectScheme,
            presentationContextProvider: presentationContextProvider
        )
        let authCode = try OAuthCallbackParser.authorizationCode(
            from: callbackURL,
            expectedState: state,
            expectedScheme: redirectScheme
        )

        return try await exchangeCodeForTokens(
            code: authCode,
            codeVerifier: codeVerifier,
            redirectURI: redirectURI
        )
    }

    /// Revokes every account's access, then signs out of all of them as
    /// `signOut()` does. Always signs out locally. Returns `false` when a
    /// revocation failed or the stored accounts could not be read, so an OAuth
    /// grant may remain active on a Google account.
    @discardableResult
    func disconnect() async -> Bool {
        var revocationSucceeded = true
        var tokensToRevoke = [revocableToken].compactMap { $0 }
        do {
            let list = try accountStore.accountList()
            for otherSlot in list.accounts.compactMap({ list.slot(of: $0.id) }) where otherSlot != slot {
                if let token = try accountStore.refreshToken(in: otherSlot) {
                    tokensToRevoke.append(token)
                }
            }
        } catch {
            revocationSucceeded = false
            logger.error("Failed to read the accounts to revoke: \(error.localizedDescription)")
        }
        for token in tokensToRevoke {
            do {
                try await revokeToken(token)
            } catch {
                revocationSucceeded = false
                logger.error("Failed to revoke Google OAuth token: \(error.localizedDescription)")
            }
        }
        signOut()
        return revocationSucceeded
    }

    /// Signs out of every account: deletes all of TaskMenu's Keychain items,
    /// including any an interrupted change left behind.
    func signOut() {
        forgetSession()
        // Clear both locations so a legacy copy that migration has not yet
        // reached (or a shared copy from a partially-signed-in state)
        // cannot resurrect the session.
        do {
            try keychain.deleteAll()
        } catch {
            logger.error("Failed to delete the Keychain items: \(error.localizedDescription)")
        }
        try? legacyKeychain?.deleteAll()
    }

    /// Reads this account's credentials again after a sign-in stored new ones
    /// (`GoogleAccountStore.addAccount`).
    func reloadCredentials() {
        forgetSession()
        loadTokens()
    }

    /// What revoking this account's access takes (`revoke(_:)`).
    var revocableToken: String? { refreshToken ?? accessToken }

    /// Revokes the access behind `token`, of an account already removed here.
    /// Returns `false` when Google didn't confirm it.
    func revoke(_ token: String) async -> Bool {
        do {
            try await revokeToken(token)
            return true
        } catch {
            logger.error("Failed to revoke Google OAuth token: \(error.localizedDescription)")
            return false
        }
    }

    /// Ends this account's session after Google refused it. Other accounts,
    /// and this one's entry in the account list, stay.
    func clearOwnCredentials() {
        forgetSession()
        do {
            try accountStore.clearCredentials(in: slot)
        } catch {
            logger.error("Failed to delete the account's Keychain items: \(error.localizedDescription)")
        }
        // By name, not `deleteAll()`: in unsigned builds this is the location
        // the other accounts are in too.
        if slot == .first, let legacyKeychain {
            try? GoogleAccountStore(keychain: legacyKeychain).clearCredentials(in: .first)
        }
    }

    private func forgetSession() {
        accessToken = nil
        refreshToken = nil
        tokenExpiration = nil
        accountProfile = nil
    }

    // MARK: - Token Management

    func validAccessToken() async throws -> String {
        if let token = accessToken, !isTokenExpired {
            return token
        }

        guard let refresh = refreshToken else {
            throw APIError.unauthorized
        }

        // Coalesce concurrent callers onto a single in-flight refresh request.
        let task: Task<Void, any Error>
        if let inFlight = refreshTask {
            task = inFlight
        } else {
            task = Task {
                defer { self.refreshTask = nil }
                try await self.refreshAccessToken(refreshToken: refresh)
            }
            refreshTask = task
        }
        try await task.value

        guard let token = accessToken else {
            throw APIError.unauthorized
        }
        return token
    }

    /// Whether the account list doesn't name this sign-in's account yet, which
    /// `refreshAccountProfile()` settles.
    var needsAccountIdentification: Bool {
        slot == .first && isSignedIn && (try? accountStore.firstSlotNeedsIdentification()) == true
    }

    func refreshAccountProfile() async {
        do {
            let token = try await validAccessToken()
            let profile = try await fetchAccountProfile(accessToken: token)
            // Signed out meanwhile: saving it would put the account back.
            guard accessToken == token else { return }
            accountProfile = profile
            saveAccountProfile()
        } catch {
            logger.error("Failed to load Google account profile: \(error.localizedDescription)")
        }
    }

    // MARK: - Private

    private func exchangeCodeForTokens(
        code: String,
        codeVerifier: String,
        redirectURI: String
    ) async throws -> TokenResponse {
        var request = URLRequest(url: URL(string: Constants.googleTokenURL)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let params = [
            "code": code,
            "client_id": Constants.googleClientId,
            "code_verifier": codeVerifier,
            "grant_type": "authorization_code",
            "redirect_uri": redirectURI,
        ]
        request.httpBody = params.urlEncodedString().data(using: .utf8)

        let (data, response) = try await session.data(for: request)
        try validateTokenResponse(response, data: data)
        let tokenResponse = try JSONDecoder().decode(TokenResponse.self, from: data)

        // Google supports partial consent. A successful token exchange alone
        // does not prove the user granted Tasks access. Older responses may
        // omit scope; the Tasks API's scope-error handling covers that case.
        if let scope = tokenResponse.scope,
           !scope.split(whereSeparator: { $0.isWhitespace }).contains(Substring(Constants.googleTasksScope)) {
            throw GoogleAuthError.missingTasksPermission
        }
        return tokenResponse
    }

    private func refreshAccessToken(refreshToken: String) async throws {
        do {
            let result = try await tokenRefresher.refresh(refreshToken: refreshToken)
            // Signed out, removed or signed in again meanwhile: the answer is
            // about a sign-in that is gone.
            guard self.refreshToken == refreshToken else { return }
            accessToken = result.accessToken
            // Google omits the refresh token on most refreshes; keep the
            // existing one stored in that case.
            self.refreshToken = result.refreshToken ?? self.refreshToken
            tokenExpiration = result.expiration
            saveTokens()
        } catch GoogleTokenRefresherError.definitiveRejection {
            guard self.refreshToken == refreshToken else { return }
            clearOwnCredentials()
            throw APIError.unauthorized
        } catch GoogleTokenRefresherError.transient(let apiError) {
            // Transient failures (5xx, 429, undecodable bodies, network) must not destroy the stored refresh token.
            throw apiError
        }
    }

    private func revokeToken(_ token: String) async throws {
        var request = URLRequest(url: URL(string: Constants.googleRevocationURL)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = ["token": token].urlEncodedString().data(using: .utf8)

        let (_, response) = try await session.data(for: request)
        if let httpResponse = response as? HTTPURLResponse, !(200..<300).contains(httpResponse.statusCode) {
            throw APIError.unauthorized
        }
    }

    private func fetchAccountProfile(accessToken: String) async throws -> GoogleAccountProfile {
        var request = URLRequest(url: URL(string: Constants.googleUserInfoURL)!)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw APIError.networkError(error)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.networkError(URLError(.badServerResponse))
        }

        switch httpResponse.statusCode {
        case 200...299:
            return try JSONDecoder().decode(GoogleAccountProfile.self, from: data)
        case 401:
            throw APIError.unauthorized
        default:
            throw APIError.serverError(httpResponse.statusCode, String(data: data, encoding: .utf8))
        }
    }

    private func validateTokenResponse(_ response: URLResponse, data: Data) throws {
        guard let httpResponse = response as? HTTPURLResponse else { return }
        guard httpResponse.statusCode == 200 else {
            throw GoogleAuthError.tokenExchangeFailed(
                tokenErrorMessage(from: data, statusCode: httpResponse.statusCode)
            )
        }
    }

    private func tokenErrorMessage(from data: Data, statusCode: Int) -> String {
        if let tokenError = try? JSONDecoder().decode(TokenErrorResponse.self, from: data) {
            return tokenExchangeFailureMessage(
                error: tokenError.error,
                description: tokenError.errorDescription
            )
        }

        if let body = String(data: data, encoding: .utf8),
           !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "HTTP \(statusCode): \(body)"
        }

        return "HTTP \(statusCode)"
    }

    private func tokenExchangeFailureMessage(error: String, description: String?) -> String {
        let message: String
        if let description, !description.isEmpty {
            message = "\(error): \(description)"
        } else {
            message = error
        }

        if message.lowercased().contains("client_secret") {
            let bundleID = Bundle.main.bundleIdentifier ?? "this app"
            return "\(message) Use a Google iOS OAuth client ID for bundle ID \(bundleID), not a Web OAuth client."
        }

        return message
    }

    private func key(_ item: String) -> String {
        GoogleAccountStore.key(item, in: slot)
    }

    private func saveTokens() {
        do {
            if let accessToken, !accessToken.isEmpty {
                try keychain.save(key: key(Constants.Keychain.accessTokenKey), string: accessToken)
            } else {
                try keychain.delete(key: key(Constants.Keychain.accessTokenKey))
            }
            if let refreshToken {
                try keychain.save(key: key(Constants.Keychain.refreshTokenKey), string: refreshToken)
            }
            if let expiration = tokenExpiration {
                try keychain.save(key: key(Constants.Keychain.expirationKey), string: String(expiration.timeIntervalSince1970))
            }
        } catch {
            logger.error("Failed to save tokens to keychain: \(error.localizedDescription)")
        }
    }

    /// An added account's profile is written with the account itself.
    private func saveAccountProfile() {
        guard slot == .first, let accountProfile else { return }
        do {
            try accountStore.recordFirstSlotProfile(accountProfile)
        } catch {
            logger.error("Failed to save Google account profile to keychain: \(error.localizedDescription)")
        }
    }

    private func loadTokens() {
        do {
            let storedAccessToken = try keychain.readString(key: key(Constants.Keychain.accessTokenKey))
            accessToken = (storedAccessToken?.isEmpty == true) ? nil : storedAccessToken
            refreshToken = try keychain.readString(key: key(Constants.Keychain.refreshTokenKey))
            if let expStr = try keychain.readString(key: key(Constants.Keychain.expirationKey)),
               let interval = Double(expStr) {
                tokenExpiration = Date(timeIntervalSince1970: interval)
            }
        } catch {
            logger.error("Failed to load tokens from keychain: \(error.localizedDescription)")
            accessToken = nil
            refreshToken = nil
            tokenExpiration = nil
        }
        loadAccountProfile()
    }

    private func loadAccountProfile() {
        do {
            accountProfile = try accountStore.profile(in: slot)
        } catch {
            logger.error("Failed to load Google account profile from keychain: \(error.localizedDescription)")
            accountProfile = nil
        }
    }

    // MARK: - PKCE

    private func generateCodeVerifier() throws -> String {
        try secureRandomData(count: 32).base64URLEncoded()
    }

    private func generateCodeChallenge(from verifier: String) -> String {
        let data = Data(verifier.utf8)
        let hash = SHA256.hash(data: data)
        return Data(hash).base64URLEncoded()
    }

    private func generateState() throws -> String {
        try secureRandomData(count: 32).base64URLEncoded()
    }

    private func secureRandomData(count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        guard status == errSecSuccess else {
            // A zeroed buffer would make the PKCE verifier and CSRF state predictable; abort sign-in.
            throw GoogleAuthError.secureRandomGenerationFailed(status)
        }
        return Data(bytes)
    }
}

/// `GoogleTasksAPI` depends on this narrow protocol rather than the concrete
/// type, so it works unmodified against `WidgetGoogleAccessTokenProvider` in
/// the extension too.
extension GoogleAuthService: AccessTokenProviding {}

/// Convenience initializer for existing call sites (e.g. `AppState`)
/// constructed with the concrete `GoogleAuthService`. Declared here rather
/// than in `GoogleTasksAPI.swift` — which is shared with `TaskMenuWidget` —
/// so that file never references the app-only `GoogleAuthService` type.
extension GoogleTasksAPI {
    init(authService: GoogleAuthService, session: URLSession = .googleAPI, baseURL: String = SharedConstants.googleTasksBaseURL) {
        self.init(tokenProvider: authService, session: session, baseURL: baseURL)
    }
}

@MainActor
private final class AuthenticationPresentationContextProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    #if os(macOS)
    private var fallbackWindow: NSWindow?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        if let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible }) {
            return window
        }

        if let fallbackWindow {
            return fallbackWindow
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
            styleMask: [],
            backing: .buffered,
            defer: false
        )
        fallbackWindow = window
        return window
    }
    #elseif os(Linux)
    /// The sign-in page opens in the browser, which needs no window.
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { ASPresentationAnchor() }
    #else
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        // The set is unordered: with two iPad windows, take the active one.
        let all = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scenes = all.filter { $0.activationState == .foregroundActive }
            + all.filter { $0.activationState != .foregroundActive }
        return scenes.compactMap(\.keyWindow).first ?? scenes.first.map(UIWindow.init(windowScene:)) ?? UIWindow()
    }
    #endif
}

private func webAuthenticationError(from error: Error) -> Error {
    let nsError = error as NSError
    if nsError.domain == ASWebAuthenticationSessionError.errorDomain,
       nsError.code == ASWebAuthenticationSessionError.Code.canceledLogin.rawValue {
        return GoogleAuthError.canceled
    }
    return error
}

// MARK: - Token Response

private struct TokenResponse: Codable {
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Int
    let tokenType: String?
    let scope: String?

    var expiration: Date { Date().addingTimeInterval(TimeInterval(expiresIn)) }

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case tokenType = "token_type"
        case scope
    }
}

private struct TokenErrorResponse: Codable {
    let error: String
    let errorDescription: String?

    enum CodingKeys: String, CodingKey {
        case error
        case errorDescription = "error_description"
    }
}

// MARK: - Helpers

private extension Dictionary where Key == String, Value == String {
    func urlEncodedString() -> String {
        map { key, value in
            let escapedKey = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key
            let escapedValue = value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
            return "\(escapedKey)=\(escapedValue)"
        }.joined(separator: "&")
    }
}

private extension Data {
    func base64URLEncoded() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
