import XCTest
@testable import TaskMenu

/// The Simulator's real Keychain, under a service name of its own, not the
/// in-memory stand-in.
@MainActor
final class IOSKeychainTests: XCTestCase {
    /// iOS has no separate login Keychain. Treating the app's own one as the
    /// "legacy" store would delete the sign-in on the next launch.
    func testASignInSurvivesRelaunches() throws {
        XCTAssertNil(KeychainService.legacyLoginKeychain)
        let keychain = KeychainService(
            service: "TaskMenuiOSTests.\(UUID().uuidString)",
            accessGroup: SharedConstants.keychainAccessGroup,
            environment: [:]
        )
        let key = SharedConstants.Keychain.refreshTokenKey
        try keychain.save(key: key, string: "token")
        defer { try? keychain.delete(key: key) }
        for _ in 0..<3 {
            // As a launch does: with a legacy store, this would also migrate it.
            XCTAssertTrue(GoogleAuthService(keychain: keychain).isSignedIn)
        }
        XCTAssertEqual(try keychain.readString(key: key), "token")
    }
}
