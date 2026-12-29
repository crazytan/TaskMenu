import AuthenticationServices
import XCTest
@testable import TaskMenu

@MainActor
final class GoogleAuthServiceTests: XCTestCase {
    nonisolated(unsafe) private static var capturedRequestBody: Data?
    private var keychain: InMemoryKeychainService!

    override func setUp() async throws {
        MockURLProtocol.reset()
        Self.capturedRequestBody = nil
        keychain = InMemoryKeychainService()
    }

    override func tearDown() async throws {
        MockURLProtocol.reset()
        Self.capturedRequestBody = nil
        try? keychain.deleteAll()
    }

    // MARK: - isSignedIn

    func testIsSignedInWhenNoTokens() {
        let auth = GoogleAuthService(keychain: keychain)
        XCTAssertFalse(auth.isSignedIn)
    }

    func testIsSignedInWhenRefreshTokenExists() throws {
        try keychain.save(key: Constants.Keychain.refreshTokenKey, string: "refresh-token-value")
        let auth = GoogleAuthService(keychain: keychain)
        XCTAssertTrue(auth.isSignedIn)
    }

    func testIsSignedInWithOnlyAccessToken() throws {
        try keychain.save(key: Constants.Keychain.accessTokenKey, string: "access-token-value")
        let auth = GoogleAuthService(keychain: keychain)
        // Without a refresh token, the user is not considered signed in
        XCTAssertFalse(auth.isSignedIn)
    }

    // MARK: - isTokenExpired

    func testIsTokenExpiredWhenNoExpiration() {
        let auth = GoogleAuthService(keychain: keychain)
        XCTAssertTrue(auth.isTokenExpired)
    }

    func testIsTokenExpiredWhenExpirationInPast() throws {
        let pastDate = Date().addingTimeInterval(-3600)
        try keychain.save(key: Constants.Keychain.expirationKey, string: String(pastDate.timeIntervalSince1970))
        let auth = GoogleAuthService(keychain: keychain)
        XCTAssertTrue(auth.isTokenExpired)
    }

    func testIsTokenNotExpiredWhenExpirationInFuture() throws {
        let futureDate = Date().addingTimeInterval(3600)
        try keychain.save(key: Constants.Keychain.expirationKey, string: String(futureDate.timeIntervalSince1970))
        let auth = GoogleAuthService(keychain: keychain)
        XCTAssertFalse(auth.isTokenExpired)
    }

    // MARK: - Token Loading

    func testLoadTokensFromKeychain() throws {
        try keychain.save(key: Constants.Keychain.accessTokenKey, string: "my-access-token")
        try keychain.save(key: Constants.Keychain.refreshTokenKey, string: "my-refresh-token")
        let expiration = Date().addingTimeInterval(7200)
        try keychain.save(key: Constants.Keychain.expirationKey, string: String(expiration.timeIntervalSince1970))
        try keychain.save(
            key: Constants.Keychain.accountProfileKey,
            data: JSONEncoder().encode(GoogleAccountProfile(email: "tan@example.com"))
        )

        let auth = GoogleAuthService(keychain: keychain)
        XCTAssertEqual(auth.accessToken, "my-access-token")
        XCTAssertEqual(auth.refreshToken, "my-refresh-token")
        XCTAssertNotNil(auth.tokenExpiration)
        XCTAssertEqual(auth.accountProfile?.displayEmail, "tan@example.com")
        XCTAssertEqual(auth.accountProfile?.email, "tan@example.com")
    }

    func testLoadTokensWithInvalidExpirationString() throws {
        try keychain.save(key: Constants.Keychain.expirationKey, string: "not-a-number")
        let auth = GoogleAuthService(keychain: keychain)
        XCTAssertNil(auth.tokenExpiration)
    }

    func testLoadTokensClearsAllOnKeychainError() {
        let failingKeychain = FailingKeychainService()
        let auth = GoogleAuthService(keychain: failingKeychain)
        XCTAssertNil(auth.accessToken)
        XCTAssertNil(auth.refreshToken)
        XCTAssertNil(auth.tokenExpiration)
        XCTAssertFalse(auth.isSignedIn)
    }

    func testSaveTokensWithEmptyAccessTokenLeavesNoKeychainEntry() async throws {
        try keychain.save(key: Constants.Keychain.accessTokenKey, string: "previous-access-token")

        let webAuthenticator = MockWebAuthenticator { authURL, callbackScheme in
            let state = try XCTUnwrap(queryItem("state", in: authURL))
            return URL(string: "\(callbackScheme):\(Constants.googleRedirectPath)?code=auth-code-value&state=\(state)")!
        }
        let session = MockURLProtocol.mockSession()
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!

            if request.url?.absoluteString == Constants.googleTokenURL {
                let json = #"{"access_token":"","refresh_token":"new-refresh-token","expires_in":3600,"token_type":"Bearer"}"#
                return (response, json.data(using: .utf8)!)
            }

            let json = #"{"email":"tan@example.com"}"#
            return (response, json.data(using: .utf8)!)
        }

        let auth = GoogleAuthService(keychain: keychain, session: session, webAuthenticator: webAuthenticator)
        try await auth.signIn()

        XCTAssertNil(try keychain.readString(key: Constants.Keychain.accessTokenKey))
    }

    func testLoadTokensTreatsEmptyStoredAccessTokenAsNil() throws {
        try keychain.save(key: Constants.Keychain.accessTokenKey, string: "")
        try keychain.save(key: Constants.Keychain.refreshTokenKey, string: "refresh-token-value")

        let auth = GoogleAuthService(keychain: keychain)

        XCTAssertNil(auth.accessToken)
    }

    // MARK: - Sign Out

    func testSignOutClearsTokens() throws {
        try keychain.save(key: Constants.Keychain.accessTokenKey, string: "access")
        try keychain.save(key: Constants.Keychain.refreshTokenKey, string: "refresh")
        try keychain.save(key: Constants.Keychain.expirationKey, string: String(Date().timeIntervalSince1970))

        let auth = GoogleAuthService(keychain: keychain)
        XCTAssertTrue(auth.isSignedIn)

        auth.signOut()

        XCTAssertNil(auth.accessToken)
        XCTAssertNil(auth.refreshToken)
        XCTAssertNil(auth.tokenExpiration)
        XCTAssertFalse(auth.isSignedIn)
    }

    func testSignOutClearsKeychain() throws {
        try keychain.save(key: Constants.Keychain.accessTokenKey, string: "access")
        try keychain.save(key: Constants.Keychain.refreshTokenKey, string: "refresh")
        try keychain.save(
            key: Constants.Keychain.accountProfileKey,
            data: JSONEncoder().encode(GoogleAccountProfile(email: "tan@example.com"))
        )

        let auth = GoogleAuthService(keychain: keychain)
        auth.signOut()

        // Verify keychain was also cleared
        XCTAssertNil(try keychain.readString(key: Constants.Keychain.accessTokenKey))
        XCTAssertNil(try keychain.readString(key: Constants.Keychain.refreshTokenKey))
        XCTAssertNil(try keychain.readString(key: Constants.Keychain.expirationKey))
        XCTAssertNil(try keychain.read(key: Constants.Keychain.accountProfileKey))
    }

    // MARK: - Legacy Keychain / Migration Integration

    func testSignOutAlsoClearsInjectedLegacyKeychain() throws {
        let legacy = InMemoryKeychainService()
        try legacy.save(key: Constants.Keychain.accessTokenKey, string: "legacy-access")
        try legacy.save(key: Constants.Keychain.refreshTokenKey, string: "legacy-refresh")
        try keychain.save(key: Constants.Keychain.refreshTokenKey, string: "shared-refresh")

        let auth = GoogleAuthService(keychain: keychain, legacyKeychain: legacy)
        XCTAssertTrue(auth.isSignedIn)

        auth.signOut()

        XCTAssertNil(try keychain.readString(key: Constants.Keychain.refreshTokenKey))
        XCTAssertNil(try legacy.readString(key: Constants.Keychain.accessTokenKey))
        XCTAssertNil(try legacy.readString(key: Constants.Keychain.refreshTokenKey))
    }

    func testInitInvokesProvidedMigrationCoordinator() {
        final class SpyMigration: KeychainMigrationCoordinating, @unchecked Sendable {
            private(set) var migrateCallCount = 0
            func migrateIfNeeded() -> [String: KeychainItemMigrationState] {
                migrateCallCount += 1
                return [:]
            }
        }

        let spy = SpyMigration()
        _ = GoogleAuthService(keychain: keychain, migration: spy)

        XCTAssertEqual(spy.migrateCallCount, 1)
    }

    func testConformsToAccessTokenProvidingProtocol() async throws {
        try keychain.save(key: Constants.Keychain.accessTokenKey, string: "protocol-token")
        let futureDate = Date().addingTimeInterval(3600)
        try keychain.save(key: Constants.Keychain.expirationKey, string: String(futureDate.timeIntervalSince1970))

        let auth = GoogleAuthService(keychain: keychain)
        let provider: any AccessTokenProviding = auth

        let token = try await provider.validAccessToken()
        XCTAssertEqual(token, "protocol-token")
    }

    // MARK: - validAccessToken

    func testValidAccessTokenThrowsWhenNoRefreshToken() async {
        let auth = GoogleAuthService(keychain: keychain)
        do {
            _ = try await auth.validAccessToken()
            XCTFail("Expected APIError.unauthorized")
        } catch {
            guard case APIError.unauthorized = error else {
                XCTFail("Expected APIError.unauthorized, got \(error)")
                return
            }
        }
    }

    func testValidAccessTokenReturnsNonExpiredToken() async throws {
        try keychain.save(key: Constants.Keychain.accessTokenKey, string: "valid-token")
        let futureDate = Date().addingTimeInterval(3600)
        try keychain.save(key: Constants.Keychain.expirationKey, string: String(futureDate.timeIntervalSince1970))

        let auth = GoogleAuthService(keychain: keychain)
        let token = try await auth.validAccessToken()
        XCTAssertEqual(token, "valid-token")
    }

    // MARK: - Token Refresh

    private func seedExpiredTokens() throws {
        try keychain.save(key: Constants.Keychain.accessTokenKey, string: "expired-access-token")
        try keychain.save(key: Constants.Keychain.refreshTokenKey, string: "stored-refresh-token")
        let pastDate = Date().addingTimeInterval(-3600)
        try keychain.save(key: Constants.Keychain.expirationKey, string: String(pastDate.timeIntervalSince1970))
    }

    func testRefreshServerErrorDoesNotSignOutOrDeleteRefreshToken() async throws {
        try seedExpiredTokens()
        let session = MockURLProtocol.mockSession()
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
            return (response, Data("Service Unavailable".utf8))
        }

        let auth = GoogleAuthService(keychain: keychain, session: session)

        do {
            _ = try await auth.validAccessToken()
            XCTFail("Expected APIError.serverError")
        } catch {
            guard case APIError.serverError(let code, _) = error else {
                XCTFail("Expected APIError.serverError, got \(error)")
                return
            }
            XCTAssertEqual(code, 503)
        }

        XCTAssertTrue(auth.isSignedIn)
        XCTAssertEqual(auth.refreshToken, "stored-refresh-token")
        XCTAssertEqual(try keychain.readString(key: Constants.Keychain.refreshTokenKey), "stored-refresh-token")
    }

    func testRefreshBadRequestWithUndecodableBodyDoesNotSignOut() async throws {
        try seedExpiredTokens()
        let session = MockURLProtocol.mockSession()
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
            return (response, Data("gateway glitch".utf8))
        }

        let auth = GoogleAuthService(keychain: keychain, session: session)

        do {
            _ = try await auth.validAccessToken()
            XCTFail("Expected APIError.serverError")
        } catch {
            guard case APIError.serverError(400, _) = error else {
                XCTFail("Expected APIError.serverError, got \(error)")
                return
            }
        }

        XCTAssertTrue(auth.isSignedIn)
        XCTAssertEqual(try keychain.readString(key: Constants.Keychain.refreshTokenKey), "stored-refresh-token")
    }

    func testRefreshInvalidGrantSignsOutAndClearsKeychain() async throws {
        try seedExpiredTokens()
        let session = MockURLProtocol.mockSession()
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
            let json = #"{"error":"invalid_grant","error_description":"Token has been expired or revoked."}"#
            return (response, json.data(using: .utf8)!)
        }

        let auth = GoogleAuthService(keychain: keychain, session: session)

        do {
            _ = try await auth.validAccessToken()
            XCTFail("Expected APIError.unauthorized")
        } catch {
            guard case APIError.unauthorized = error else {
                XCTFail("Expected APIError.unauthorized, got \(error)")
                return
            }
        }

        XCTAssertFalse(auth.isSignedIn)
        XCTAssertNil(try keychain.readString(key: Constants.Keychain.refreshTokenKey))
    }

    func testConcurrentValidAccessTokenCallsShareOneRefreshRequest() async throws {
        try seedExpiredTokens()
        let session = MockURLProtocol.mockSession()
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = #"{"access_token":"refreshed-access-token","expires_in":3600,"token_type":"Bearer"}"#
            return (response, json.data(using: .utf8)!)
        }

        let auth = GoogleAuthService(keychain: keychain, session: session)

        async let first = auth.validAccessToken()
        async let second = auth.validAccessToken()
        let tokens = try await [first, second]

        XCTAssertEqual(tokens, ["refreshed-access-token", "refreshed-access-token"])
        XCTAssertEqual(MockURLProtocol.requestLog.count, 1)
    }

    // MARK: - OAuth Callback Parsing

    func testOAuthCallbackParserReturnsCodeWhenStateMatches() throws {
        let callbackURL = URL(string: "\(Constants.googleRedirectScheme):\(Constants.googleRedirectPath)?code=auth-code-value&state=expected-state")!

        let code = try OAuthCallbackParser.authorizationCode(
            from: callbackURL,
            expectedState: "expected-state",
            expectedScheme: Constants.googleRedirectScheme
        )

        XCTAssertEqual(code, "auth-code-value")
    }

    func testOAuthCallbackParserRejectsMismatchedState() {
        let callbackURL = URL(string: "\(Constants.googleRedirectScheme):\(Constants.googleRedirectPath)?code=auth-code-value&state=unexpected-state")!

        XCTAssertThrowsError(
            try OAuthCallbackParser.authorizationCode(
                from: callbackURL,
                expectedState: "expected-state",
                expectedScheme: Constants.googleRedirectScheme
            )
        ) { error in
            guard case GoogleAuthError.invalidState = error else {
                XCTFail("Expected GoogleAuthError.invalidState, got \(error)")
                return
            }
        }
    }

    func testOAuthCallbackParserReportsAuthorizationErrors() {
        let callbackURL = URL(string: "\(Constants.googleRedirectScheme):\(Constants.googleRedirectPath)?error=access_denied&state=expected-state")!

        XCTAssertThrowsError(
            try OAuthCallbackParser.authorizationCode(
                from: callbackURL,
                expectedState: "expected-state",
                expectedScheme: Constants.googleRedirectScheme
            )
        ) { error in
            guard case GoogleAuthError.authorizationFailed("access_denied") = error else {
                XCTFail("Expected GoogleAuthError.authorizationFailed, got \(error)")
                return
            }
        }
    }

    func testOAuthCallbackParserReportsAuthorizationErrorBeforeCheckingState() {
        let callbackURL = URL(string: "\(Constants.googleRedirectScheme):\(Constants.googleRedirectPath)?error=access_denied&state=unexpected-state")!

        XCTAssertThrowsError(
            try OAuthCallbackParser.authorizationCode(
                from: callbackURL,
                expectedState: "expected-state",
                expectedScheme: Constants.googleRedirectScheme
            )
        ) { error in
            guard case GoogleAuthError.authorizationFailed("access_denied") = error else {
                XCTFail("Expected GoogleAuthError.authorizationFailed, got \(error)")
                return
            }
        }
    }

    func testOAuthCallbackParserReportsAuthorizationErrorWhenStateMissing() {
        let callbackURL = URL(string: "\(Constants.googleRedirectScheme):\(Constants.googleRedirectPath)?error=access_denied")!

        XCTAssertThrowsError(
            try OAuthCallbackParser.authorizationCode(
                from: callbackURL,
                expectedState: "expected-state",
                expectedScheme: Constants.googleRedirectScheme
            )
        ) { error in
            guard case GoogleAuthError.authorizationFailed("access_denied") = error else {
                XCTFail("Expected GoogleAuthError.authorizationFailed, got \(error)")
                return
            }
        }
    }

    func testOAuthCallbackParserRejectsMissingCode() {
        let callbackURL = URL(string: "\(Constants.googleRedirectScheme):\(Constants.googleRedirectPath)?state=expected-state")!

        XCTAssertThrowsError(
            try OAuthCallbackParser.authorizationCode(
                from: callbackURL,
                expectedState: "expected-state",
                expectedScheme: Constants.googleRedirectScheme
            )
        ) { error in
            guard case GoogleAuthError.invalidCallback = error else {
                XCTFail("Expected GoogleAuthError.invalidCallback, got \(error)")
                return
            }
        }
    }

    func testOAuthCallbackParserRejectsUnexpectedScheme() {
        let callbackURL = URL(string: "unexpected.scheme:\(Constants.googleRedirectPath)?code=auth-code-value&state=expected-state")!

        XCTAssertThrowsError(
            try OAuthCallbackParser.authorizationCode(
                from: callbackURL,
                expectedState: "expected-state",
                expectedScheme: Constants.googleRedirectScheme
            )
        ) { error in
            guard case GoogleAuthError.invalidCallback = error else {
                XCTFail("Expected GoogleAuthError.invalidCallback, got \(error)")
                return
            }
        }
    }

    func testOAuthCallbackParserRejectsUnexpectedPath() {
        let callbackURL = URL(string: "\(Constants.googleRedirectScheme):/wrong-path?code=auth-code-value&state=expected-state")!

        XCTAssertThrowsError(
            try OAuthCallbackParser.authorizationCode(
                from: callbackURL,
                expectedState: "expected-state",
                expectedScheme: Constants.googleRedirectScheme
            )
        ) { error in
            guard case GoogleAuthError.invalidCallback = error else {
                XCTFail("Expected GoogleAuthError.invalidCallback, got \(error)")
                return
            }
        }
    }

    // MARK: - Sign In

    func testSignInUsesWebAuthCallbackAndPublicClientTokenExchange() async throws {
        let webAuthenticator = MockWebAuthenticator { authURL, callbackScheme in
            let state = try XCTUnwrap(queryItem("state", in: authURL))
            return URL(string: "\(callbackScheme):\(Constants.googleRedirectPath)?code=auth-code-value&state=\(state)")!
        }
        let session = MockURLProtocol.mockSession()
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!

            if request.url?.absoluteString == Constants.googleTokenURL {
                Self.capturedRequestBody = requestBodyData(from: request)
                let json = #"{"access_token":"new-access-token","refresh_token":"new-refresh-token","expires_in":3600,"token_type":"Bearer"}"#
                return (response, json.data(using: .utf8)!)
            }

            let json = #"{"email":"tan@example.com"}"#
            return (response, json.data(using: .utf8)!)
        }

        let auth = GoogleAuthService(keychain: keychain, session: session, webAuthenticator: webAuthenticator)
        try await auth.signIn()

        let authURL = try XCTUnwrap(webAuthenticator.requestedURL)
        XCTAssertEqual(webAuthenticator.requestedCallbackScheme, Constants.googleRedirectScheme)
        XCTAssertEqual(queryItem("client_id", in: authURL), Constants.googleClientId)
        XCTAssertEqual(queryItem("redirect_uri", in: authURL), Constants.googleRedirectURI)
        XCTAssertEqual(queryItem("response_type", in: authURL), "code")
        XCTAssertEqual(queryItem("scope", in: authURL), Constants.googleAuthScopes)
        XCTAssertEqual(queryItem("code_challenge_method", in: authURL), "S256")
        XCTAssertEqual(queryItem("access_type", in: authURL), "offline")
        XCTAssertEqual(queryItem("prompt", in: authURL), "consent")
        XCTAssertNotNil(queryItem("state", in: authURL))
        XCTAssertNotNil(queryItem("nonce", in: authURL))
        XCTAssertNotNil(queryItem("code_challenge", in: authURL))

        XCTAssertEqual(auth.accessToken, "new-access-token")
        XCTAssertEqual(auth.refreshToken, "new-refresh-token")
        XCTAssertEqual(auth.accountProfile?.displayEmail, "tan@example.com")
        XCTAssertEqual(auth.accountProfile?.email, "tan@example.com")
        XCTAssertFalse(auth.isTokenExpired)

        let tokenRequest = try XCTUnwrap(MockURLProtocol.requestLog.first)
        XCTAssertEqual(tokenRequest.url?.absoluteString, Constants.googleTokenURL)
        let body = formParameters(from: try XCTUnwrap(Self.capturedRequestBody))
        XCTAssertEqual(body["code"], "auth-code-value")
        XCTAssertEqual(body["client_id"], Constants.googleClientId)
        XCTAssertEqual(body["grant_type"], "authorization_code")
        XCTAssertEqual(body["redirect_uri"], Constants.googleRedirectURI)
        XCTAssertNotNil(body["code_verifier"])
        XCTAssertNil(body["client_secret"])

        let profileRequest = try XCTUnwrap(MockURLProtocol.requestLog.last)
        XCTAssertEqual(profileRequest.url?.absoluteString, Constants.googleUserInfoURL)
        XCTAssertEqual(profileRequest.value(forHTTPHeaderField: "Authorization"), "Bearer new-access-token")
    }

    func testSignInRejectsPartialConsentWithoutSavingTokensOrFetchingProfile() async throws {
        for scope in ["openid email", "", Constants.googleTasksScope + ".readonly"] {
            MockURLProtocol.reset()
            // Stale credentials must not survive a partial-consent response.
            try keychain.save(key: Constants.Keychain.refreshTokenKey, string: "old-refresh")
            let webAuthenticator = MockWebAuthenticator { authURL, callbackScheme in
                let state = try XCTUnwrap(queryItem("state", in: authURL))
                return URL(string: "\(callbackScheme):\(Constants.googleRedirectPath)?code=auth-code-value&state=\(state)")!
            }
            MockURLProtocol.requestHandler = { request in
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                let body = try JSONSerialization.data(withJSONObject: [
                    "access_token": "partial-access", "refresh_token": "partial-refresh",
                    "expires_in": 3600, "scope": scope,
                ])
                return (response, body)
            }
            let auth = GoogleAuthService(keychain: keychain, session: MockURLProtocol.mockSession(), webAuthenticator: webAuthenticator)
            do {
                try await auth.signIn()
                XCTFail("Expected missingTasksPermission")
            } catch GoogleAuthError.missingTasksPermission {
                XCTAssertFalse(auth.isSignedIn)
                XCTAssertNil(auth.accessToken)
                XCTAssertNil(try keychain.readString(key: Constants.Keychain.refreshTokenKey))
                XCTAssertNil(try keychain.readString(key: Constants.Keychain.accessTokenKey))
                XCTAssertEqual(MockURLProtocol.requestLog.count, 1)
            }
        }
    }

    func testSignInAcceptsGrantedTasksScope() async throws {
        let webAuthenticator = MockWebAuthenticator { authURL, callbackScheme in
            let state = try XCTUnwrap(queryItem("state", in: authURL))
            return URL(string: "\(callbackScheme):\(Constants.googleRedirectPath)?code=auth-code-value&state=\(state)")!
        }
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json: String
            if request.url?.absoluteString == Constants.googleTokenURL {
                json = #"{"access_token":"full-access","refresh_token":"full-refresh","expires_in":3600,"scope":"email https://www.googleapis.com/auth/tasks openid"}"#
            } else {
                json = #"{"email":"tan@example.com"}"#
            }
            return (response, Data(json.utf8))
        }
        let auth = GoogleAuthService(keychain: keychain, session: MockURLProtocol.mockSession(), webAuthenticator: webAuthenticator)
        try await auth.signIn()
        XCTAssertTrue(auth.isSignedIn)
        XCTAssertEqual(try keychain.readString(key: Constants.Keychain.refreshTokenKey), "full-refresh")
        XCTAssertEqual(auth.accountProfile?.email, "tan@example.com")
    }

    func testSignInReportsGoogleTokenExchangeError() async throws {
        let webAuthenticator = MockWebAuthenticator { authURL, callbackScheme in
            let state = try XCTUnwrap(queryItem("state", in: authURL))
            return URL(string: "\(callbackScheme):\(Constants.googleRedirectPath)?code=auth-code-value&state=\(state)")!
        }
        let session = MockURLProtocol.mockSession()
        MockURLProtocol.requestHandler = { request in
            Self.capturedRequestBody = requestBodyData(from: request)
            let response = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
            let json = #"{"error":"invalid_client","error_description":"Unauthorized"}"#
            return (response, json.data(using: .utf8)!)
        }

        let auth = GoogleAuthService(keychain: keychain, session: session, webAuthenticator: webAuthenticator)

        do {
            try await auth.signIn()
            XCTFail("Expected token exchange failure")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("invalid_client"))
            XCTAssertTrue(error.localizedDescription.contains("Unauthorized"))
            XCTAssertNil(auth.accessToken)
            XCTAssertNil(auth.refreshToken)
        }
    }

    func testSignInExplainsWebOAuthClientSecretError() async throws {
        let webAuthenticator = MockWebAuthenticator { authURL, callbackScheme in
            let state = try XCTUnwrap(queryItem("state", in: authURL))
            return URL(string: "\(callbackScheme):\(Constants.googleRedirectPath)?code=auth-code-value&state=\(state)")!
        }
        let session = MockURLProtocol.mockSession()
        MockURLProtocol.requestHandler = { request in
            Self.capturedRequestBody = requestBodyData(from: request)
            let response = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: nil, headerFields: nil)!
            let json = #"{"error":"invalid_request","error_description":"client_secret is missing."}"#
            return (response, json.data(using: .utf8)!)
        }

        let auth = GoogleAuthService(keychain: keychain, session: session, webAuthenticator: webAuthenticator)

        do {
            try await auth.signIn()
            XCTFail("Expected token exchange failure")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("client_secret is missing"))
            XCTAssertTrue(error.localizedDescription.contains("iOS OAuth client ID"))
            XCTAssertTrue(error.localizedDescription.contains("not a Web OAuth client"))
        }
    }

    func testDisconnectRevokesRefreshTokenBeforeClearingTokens() async throws {
        try keychain.save(key: Constants.Keychain.accessTokenKey, string: "access-token")
        try keychain.save(key: Constants.Keychain.refreshTokenKey, string: "refresh-token")

        let session = MockURLProtocol.mockSession()
        MockURLProtocol.requestHandler = { request in
            Self.capturedRequestBody = requestBodyData(from: request)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }

        let auth = GoogleAuthService(keychain: keychain, session: session)
        let revoked = await auth.disconnect()

        XCTAssertTrue(revoked)
        XCTAssertFalse(auth.isSignedIn)
        XCTAssertNil(auth.accessToken)
        XCTAssertNil(auth.refreshToken)
        XCTAssertNil(try keychain.readString(key: Constants.Keychain.accessTokenKey))
        XCTAssertNil(try keychain.readString(key: Constants.Keychain.refreshTokenKey))

        let revokeRequest = try XCTUnwrap(MockURLProtocol.requestLog.last)
        XCTAssertEqual(revokeRequest.url?.absoluteString, Constants.googleRevocationURL)
        let body = formParameters(from: try XCTUnwrap(Self.capturedRequestBody))
        XCTAssertEqual(body["token"], "refresh-token")
    }

    func testDisconnectReturnsFalseWhenRevocationFailsButStillSignsOutLocally() async throws {
        try keychain.save(key: Constants.Keychain.refreshTokenKey, string: "refresh-token")

        let session = MockURLProtocol.mockSession()
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }

        let auth = GoogleAuthService(keychain: keychain, session: session)
        let revoked = await auth.disconnect()

        XCTAssertFalse(revoked)
        XCTAssertFalse(auth.isSignedIn)
        XCTAssertNil(auth.refreshToken)
        XCTAssertNil(try keychain.readString(key: Constants.Keychain.refreshTokenKey))
    }

    func testDisconnectReturnsTrueWhenNoTokenNeedsRevocation() async {
        let session = MockURLProtocol.mockSession()
        let auth = GoogleAuthService(keychain: keychain, session: session)

        let revoked = await auth.disconnect()

        XCTAssertTrue(revoked)
        XCTAssertTrue(MockURLProtocol.requestLog.isEmpty)
    }

    // MARK: - Several Accounts

    private func respond(status: Int = 200, profile: String = "{}") {
        MockURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            switch request.url?.absoluteString {
            case Constants.googleUserInfoURL:
                return (response, Data(profile.utf8))
            case Constants.googleTokenURL where status == 200:
                return (response, Data(#"{"access_token":"new-access","expires_in":3600}"#.utf8))
            default:
                return (response, Data(#"{"error":"invalid_grant"}"#.utf8))
            }
        }
    }

    func testProfileOfAnUpgradedSignInListsItsAccount() async throws {
        try keychain.save(key: "refresh_token", string: "refresh")
        try keychain.save(key: "account_profile", data: Data(#"{"email":"tan@example.com"}"#.utf8))
        respond(profile: #"{"email":"tan@example.com","sub":"111"}"#)
        let auth = GoogleAuthService(keychain: keychain, session: MockURLProtocol.mockSession())
        XCTAssertTrue(auth.needsAccountIdentification)

        await auth.refreshAccountProfile()

        XCTAssertFalse(auth.needsAccountIdentification)
        XCTAssertEqual(auth.accountProfile, GoogleAccountProfile(email: "tan@example.com", sub: "111"))
        XCTAssertEqual(try keychain.readString(key: "refresh_token"), "refresh")
        let list = try GoogleAccountStore(keychain: keychain).accountList()
        XCTAssertEqual(list.accounts, [GoogleAccount(id: "111", email: "tan@example.com")])
        XCTAssertEqual(list.slot(of: "111"), .first)
    }

    func testSigningOutDuringTheProfileRequestLeavesNothingBehind() async throws {
        try keychain.save(key: "refresh_token", string: "refresh")
        try keychain.save(key: "access_token", string: "access")
        try keychain.save(key: "token_expiration", string: String(Date().addingTimeInterval(3600).timeIntervalSince1970))
        let started = expectation(description: "profile requested")
        let answer = DispatchSemaphore(value: 0)
        MockURLProtocol.requestHandler = { request in
            started.fulfill()
            _ = answer.wait(timeout: .now() + 10)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"email":"tan@example.com","sub":"111"}"#.utf8))
        }
        let auth = GoogleAuthService(keychain: keychain, session: MockURLProtocol.mockSession())
        let request = Task { await auth.refreshAccountProfile() }
        await fulfillment(of: [started], timeout: 10)

        auth.signOut()
        answer.signal()
        await request.value

        XCTAssertNil(auth.accountProfile)
        for key in ["refresh_token", "access_token", "account_profile", "accounts"] {
            XCTAssertNil(try keychain.read(key: key), key)
        }
    }

    func testSigningOutDuringATokenRefreshLeavesNothingBehind() async throws {
        try keychain.save(key: "refresh_token", string: "refresh")
        let started = expectation(description: "refresh requested")
        let answer = DispatchSemaphore(value: 0)
        MockURLProtocol.requestHandler = { request in
            started.fulfill()
            _ = answer.wait(timeout: .now() + 10)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"access_token":"late","expires_in":3600,"refresh_token":"late"}"#.utf8))
        }
        let auth = GoogleAuthService(keychain: keychain, session: MockURLProtocol.mockSession())
        let refresh = Task { try await auth.validAccessToken() }
        await fulfillment(of: [started], timeout: 10)

        auth.signOut()
        answer.signal()
        _ = await refresh.result

        XCTAssertFalse(auth.isSignedIn)
        for key in ["refresh_token", "access_token", "token_expiration"] {
            XCTAssertNil(try keychain.read(key: key), key)
        }
    }

    func testAddedAccountSignsInFromItsOwnItems() async throws {
        let shared = try twoAccountKeychain()
        respond()
        let auth = GoogleAuthService(keychain: shared, slot: .added("222"), session: MockURLProtocol.mockSession())

        XCTAssertEqual(auth.accountProfile?.email, "second@example.com")
        let token = try await auth.validAccessToken()

        XCTAssertEqual(token, "new-access")
        XCTAssertEqual(try shared.readString(key: "access_token.222"), "new-access")
        XCTAssertEqual(try shared.readString(key: "access_token"), "first-access")
    }

    func testRejectedRefreshRemovesOnlyThatAccountsTokens() async throws {
        for (slot, gone, kept) in [
            (GoogleCredentialSlot.first, "refresh_token", "refresh_token.222"),
            (.added("222"), "refresh_token.222", "refresh_token"),
        ] {
            let shared = try twoAccountKeychain()
            // Unsigned builds keep both locations in the login keychain.
            let auth = GoogleAuthService(
                keychain: shared, legacyKeychain: shared, slot: slot,
                migration: KeychainMigration(legacyKeychain: shared, sharedKeychain: nil),
                session: MockURLProtocol.mockSession()
            )
            XCTAssertTrue(auth.isSignedIn)
            XCTAssertNotNil(try shared.readString(key: gone))
            respond(status: 400)

            _ = try? await auth.validAccessToken()

            XCTAssertFalse(auth.isSignedIn)
            XCTAssertNil(try shared.readString(key: gone))
            XCTAssertNotNil(try shared.readString(key: kept))
            XCTAssertEqual(try GoogleAccountStore(keychain: shared).accountList().accounts.map(\.id), ["111", "222"])
        }
    }

    func testSignOutDeletesEveryAccountAndLeftovers() throws {
        let shared = try twoAccountKeychain()
        try shared.save(key: "refresh_token.333", string: "leftover")

        GoogleAuthService(keychain: shared).signOut()

        for key in ["refresh_token", "refresh_token.222", "refresh_token.333", "accounts", "account_profile"] {
            XCTAssertNil(try shared.read(key: key), key)
        }
    }

    func testDisconnectRevokesEveryAccount() async throws {
        let shared = try twoAccountKeychain()
        nonisolated(unsafe) var revoked: Set<String> = []
        MockURLProtocol.requestHandler = { request in
            if let token = formParameters(from: requestBodyData(from: request) ?? Data())["token"] { revoked.insert(token) }
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data())
        }

        let succeeded = await GoogleAuthService(keychain: shared, session: MockURLProtocol.mockSession()).disconnect()

        XCTAssertTrue(succeeded)
        XCTAssertEqual(revoked, ["first-refresh", "second-refresh"])
        XCTAssertNil(try shared.read(key: "refresh_token.222"))
        XCTAssertNil(try shared.read(key: "accounts"))
    }

    func testDisconnectWithAnUnreadableListReportsItAndStillDeletesEverything() async throws {
        let shared = try twoAccountKeychain()
        try shared.save(key: "accounts", string: "damaged")
        respond()

        let succeeded = await GoogleAuthService(keychain: shared, session: MockURLProtocol.mockSession()).disconnect()

        XCTAssertFalse(succeeded, "the second account's access may still be active")
        XCTAssertNil(try shared.read(key: "refresh_token"))
        XCTAssertNil(try shared.read(key: "refresh_token.222"))
        XCTAssertNil(try shared.read(key: "accounts"))
    }

    // MARK: - Signing in to another account

    /// Google's answers to a sign-in: the token response, then the profile.
    private func respondToSignIn(
        tokens: String = #"{"access_token":"third-access","refresh_token":"third-refresh","expires_in":3600}"#,
        profile: String = #"{"email":"third@example.com","sub":"333"}"#
    ) {
        MockURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            let response = try XCTUnwrap(
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
            )
            let isTokenRequest = url.absoluteString == Constants.googleTokenURL
            return (response, Data((isTokenRequest ? tokens : profile).utf8))
        }
    }

    private func makeAuthenticator() -> MockWebAuthenticator {
        MockWebAuthenticator { authURL, callbackScheme in
            let state = try XCTUnwrap(queryItem("state", in: authURL))
            return try XCTUnwrap(
                URL(string: "\(callbackScheme):\(Constants.googleRedirectPath)?code=auth-code-value&state=\(state)")
            )
        }
    }

    func testSigningInToAnotherAccountStoresNothing() async throws {
        let shared = try twoAccountKeychain()
        respondToSignIn()
        let authenticator = makeAuthenticator()
        let auth = GoogleAuthService(
            keychain: shared, session: MockURLProtocol.mockSession(), webAuthenticator: authenticator
        )

        let signIn = try await auth.signInAnotherAccount(email: "third@example.com")

        XCTAssertEqual(signIn.account, GoogleAccount(id: "333", email: "third@example.com"))
        XCTAssertEqual(signIn.tokens.refreshToken, "third-refresh")
        let url = try XCTUnwrap(authenticator.requestedURL)
        XCTAssertEqual(queryItem("prompt", in: url), "select_account consent")
        XCTAssertEqual(queryItem("login_hint", in: url), "third@example.com")
        XCTAssertEqual(auth.refreshToken, "first-refresh")
        XCTAssertEqual(auth.accountProfile?.email, "first@example.com")
        XCTAssertEqual(try shared.readString(key: "refresh_token"), "first-refresh")
        XCTAssertNil(try shared.read(key: "refresh_token.333"))
    }

    func testAnIncompleteAnswerIsRefusedAndTheFirstAccountStaysSignedIn() async throws {
        let withoutTasks = #"{"access_token":"a","refresh_token":"r","expires_in":3600,"scope":"openid email"}"#
        let withoutRefresh = #"{"access_token":"a","expires_in":3600}"#
        let complete = #"{"access_token":"a","refresh_token":"r","expires_in":3600}"#
        let cases = [
            (withoutTasks, #"{"email":"third@example.com","sub":"333"}"#),
            (withoutRefresh, #"{"email":"third@example.com","sub":"333"}"#),
            (complete, #"{"email":"third@example.com"}"#),
        ]
        for (tokens, profile) in cases {
            let shared = try twoAccountKeychain()
            respondToSignIn(tokens: tokens, profile: profile)
            let auth = GoogleAuthService(
                keychain: shared, session: MockURLProtocol.mockSession(), webAuthenticator: makeAuthenticator()
            )

            do {
                _ = try await auth.signInAnotherAccount()
                XCTFail("Expected a refusal of \(tokens) \(profile)")
            } catch is GoogleAuthError {
                // expected
            }

            XCTAssertTrue(auth.isSignedIn)
            XCTAssertEqual(try shared.readString(key: "refresh_token"), "first-refresh")
        }
    }

    func testReloadingPicksUpANewSignIn() throws {
        let shared = try twoAccountKeychain()
        let auth = GoogleAuthService(keychain: shared, slot: .added("222"))
        try shared.save(key: "refresh_token.222", string: "renewed")

        auth.reloadCredentials()

        XCTAssertEqual(auth.refreshToken, "renewed")
    }
}

@MainActor
private final class MockWebAuthenticator: WebAuthenticating {
    typealias CallbackFactory = @MainActor (URL, String) throws -> URL

    private let callbackFactory: CallbackFactory
    private(set) var requestedURL: URL?
    private(set) var requestedCallbackScheme: String?

    init(callbackFactory: @escaping CallbackFactory) {
        self.callbackFactory = callbackFactory
    }

    func authenticate(
        url: URL,
        callbackScheme: String,
        presentationContextProvider: any ASWebAuthenticationPresentationContextProviding
    ) async throws -> URL {
        requestedURL = url
        requestedCallbackScheme = callbackScheme
        return try callbackFactory(url, callbackScheme)
    }
}

private func queryItem(_ name: String, in url: URL) -> String? {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems?
        .first(where: { $0.name == name })?
        .value
}

private func formParameters(from body: Data) -> [String: String] {
    guard let bodyString = String(data: body, encoding: .utf8),
          let components = URLComponents(string: "?\(bodyString)") else {
        return [:]
    }

    var params: [String: String] = [:]
    for item in components.queryItems ?? [] {
        params[item.name] = item.value
    }
    return params
}

private func requestBodyData(from request: URLRequest) -> Data? {
    if let httpBody = request.httpBody {
        return httpBody
    }

    guard let stream = request.httpBodyStream else { return nil }
    stream.open()
    defer { stream.close() }

    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 1024)
    while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        guard count > 0 else { break }
        data.append(buffer, count: count)
    }
    return data.isEmpty ? nil : data
}
