import XCTest
@testable import TaskMenu

/// The built app must match the project it came from: Sparkle and its settings
/// in TaskMenuDirect.xcodeproj, none of it in TaskMenu.xcodeproj.
final class DistributionChannelTests: XCTestCase {
    func testSparkleIsPresentOnlyInTheDirectDownloadBuild() throws {
        let frameworks = try XCTUnwrap(Bundle.main.privateFrameworksURL)
        let hasSparkle = FileManager.default.fileExists(
            atPath: frameworks.appendingPathComponent("Sparkle.framework").path
        )
        #if DIRECT_DOWNLOAD_BUILD
        XCTAssertTrue(hasSparkle)
        XCTAssertEqual(infoString("SUFeedURL"), "https://taskmenu.crazytan.dev/appcast.xml")
        XCTAssertEqual(infoString("SUEnableInstallerLauncherService"), "YES")
        XCTAssertEqual(infoString("SUEnableAutomaticChecks"), "YES")
        #else
        XCTAssertFalse(hasSparkle)
        for key in ["SUFeedURL", "SUPublicEDKey", "SUEnableInstallerLauncherService", "SUEnableAutomaticChecks"] {
            XCTAssertEqual(infoString(key), "", key)
        }
        #endif
    }

    private func infoString(_ key: String) -> String? {
        Bundle.main.object(forInfoDictionaryKey: key) as? String
    }
}
