#if DIRECT_DOWNLOAD_BUILD
import Combine
import XCTest
@testable import TaskMenu

/// Compiles only in TaskMenuDirect.xcodeproj.
@MainActor
final class SoftwareUpdateServiceTests: XCTestCase {
    func testReadinessTracksStartupAndUpdateCheckCompletion() async throws {
        let updater = FakeUpdaterReadiness()
        let service = SoftwareUpdateService(
            readiness: updater.publisher(for: \.canCheckForUpdates).eraseToAnyPublisher(),
            checkForUpdates: {},
            automaticChecks: true,
            setAutomaticChecks: { _ in }
        )
        XCTAssertFalse(service.canCheckForUpdates)

        updater.canCheckForUpdates = true
        try await waitForReadiness(true, in: service)

        updater.canCheckForUpdates = false
        try await waitForReadiness(false, in: service)
    }

    func testAutomaticChecksStartFromUpdaterAndWriteThrough() {
        let applied = AppliedValues()
        let service = makeService(applied: applied)
        XCTAssertTrue(service.automaticallyChecksForUpdates)
        XCTAssertEqual(applied.values, [])

        service.automaticallyChecksForUpdates = false
        service.automaticallyChecksForUpdates = true
        XCTAssertEqual(applied.values, [false, true])
    }

    func testTurningOffTheOldUpdateCheckCarriesOverOnce() throws {
        let defaults = try makeDefaults()
        defaults.set(false, forKey: "automaticUpdateChecksEnabled")
        defaults.set(Date(), forKey: "lastUpdateCheckDate")
        defaults.set("1.8.0", forKey: "lastAlertedUpdateVersion")
        let applied = AppliedValues()
        let service = makeService(applied: applied)

        service.adoptLegacyPreference(from: defaults)
        XCTAssertFalse(service.automaticallyChecksForUpdates)
        XCTAssertNil(defaults.object(forKey: "automaticUpdateChecksEnabled"))
        XCTAssertNil(defaults.object(forKey: "lastUpdateCheckDate"))
        XCTAssertNil(defaults.object(forKey: "lastAlertedUpdateVersion"))

        // The user turns checks back on; the next launch must not undo it.
        service.automaticallyChecksForUpdates = true
        service.adoptLegacyPreference(from: defaults)
        XCTAssertEqual(applied.values, [false, true])
    }

    func testOldUpdateCheckLeftOnChangesNothing() throws {
        let defaults = try makeDefaults()
        defaults.set(true, forKey: "automaticUpdateChecksEnabled")
        let applied = AppliedValues()

        makeService(applied: applied).adoptLegacyPreference(from: defaults)

        XCTAssertEqual(applied.values, [])
    }

    func testNeedsAnHTTPSFeedAndAKey() {
        let feed = "https://example.com/appcast.xml"
        XCTAssertTrue(SoftwareUpdateService.isConfigured(infoDictionary: ["SUFeedURL": feed, "SUPublicEDKey": "key"]))
        XCTAssertFalse(SoftwareUpdateService.isConfigured(infoDictionary: ["SUFeedURL": feed, "SUPublicEDKey": ""]))
        XCTAssertFalse(SoftwareUpdateService.isConfigured(infoDictionary: ["SUFeedURL": "", "SUPublicEDKey": "key"]))
        XCTAssertFalse(SoftwareUpdateService.isConfigured(
            infoDictionary: ["SUFeedURL": "http://example.com/appcast.xml", "SUPublicEDKey": "key"]
        ))
        XCTAssertFalse(SoftwareUpdateService.isConfigured(infoDictionary: [:]))
    }

    private func makeService(applied: AppliedValues) -> SoftwareUpdateService {
        SoftwareUpdateService(
            readiness: Empty().eraseToAnyPublisher(),
            checkForUpdates: {},
            automaticChecks: true,
            setAutomaticChecks: { applied.values.append($0) }
        )
    }

    private func makeDefaults() throws -> UserDefaults {
        let suiteName = "dev.crazytan.TaskMenu.tests.updates.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        return defaults
    }

    private func waitForReadiness(_ expected: Bool, in service: SoftwareUpdateService) async throws {
        let deadline = Date().addingTimeInterval(2)
        while service.canCheckForUpdates != expected, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(service.canCheckForUpdates, expected)
    }
}

@MainActor
private final class AppliedValues {
    var values: [Bool] = []
}

private final class FakeUpdaterReadiness: NSObject {
    @objc dynamic var canCheckForUpdates = false
}
#endif
