import XCTest
@testable import TaskMenu

/// Opens the data every past release left behind (`Fixtures/`, recorded by
/// that release's own code with `UpgradeFixtureRecorder`) with the current
/// code: sign-in, settings, saved lists and tasks, and the widget's copy must
/// carry over, and offline edits must work on top of them.
@MainActor
final class UpgradeTests: XCTestCase {
    /// One fixture unpacked where the app would find it.
    @MainActor
    private struct Installation {
        let version: String
        let directory: URL
        let userDefaults: UserDefaults
        let keychain: InMemoryKeychainService
        let api: ServerTasksAPI
        let monitor: FakeNetworkMonitor

        func launch() -> AppState {
            AppState(
                authService: GoogleAuthService(keychain: keychain, session: MockURLProtocol.mockSession()),
                api: api,
                userDefaults: userDefaults,
                dueDateNotificationService: TestDueDateNotificationService(),
                widgetSnapshotPublisher: TaskWidgetSnapshotPublisher(
                    store: TaskWidgetSnapshotStore(directoryURL: directory)
                ),
                taskCacheStore: FileTaskCacheStore(directoryURL: directory),
                taskCacheSaveDelay: .zero,
                pendingEditStore: FilePendingEditStore(directoryURL: directory),
                networkMonitor: monitor
            )
        }
    }

    private func forEachPastRelease(_ body: @MainActor (Installation) async throws -> Void) async throws {
        let urls = (Bundle(for: Self.self).urls(forResourcesWithExtension: "json", subdirectory: nil) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(UpgradeFixture.filePrefix) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        XCTAssertFalse(urls.isEmpty, "no upgrade fixtures in the test bundle")

        for url in urls {
            let fixture = try JSONDecoder().decode(UpgradeFixture.self, from: Data(contentsOf: url))
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("TaskMenu.UpgradeTests.\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for (name, text) in fixture.files {
                try Data(text.utf8).write(to: directory.appendingPathComponent(name))
            }
            let suiteName = "dev.crazytan.TaskMenu.tests.upgrade.\(UUID().uuidString)"
            let userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            defer { userDefaults.removePersistentDomain(forName: suiteName) }
            let preferences = try PropertyListSerialization.propertyList(
                from: Data(fixture.preferences.utf8), format: nil
            )
            userDefaults.setPersistentDomain(try XCTUnwrap(preferences as? [String: Any]), forName: suiteName)
            let keychain = InMemoryKeychainService()
            for (key, value) in fixture.keychain {
                try keychain.save(key: key, string: value)
            }
            // Google still has what the old version last saw.
            let saved = try XCTUnwrap(
                FileTaskCacheStore(directoryURL: directory).load(),
                "\(fixture.version): saved tasks can't be read"
            )
            try await body(Installation(
                version: fixture.version,
                directory: directory,
                userDefaults: userDefaults,
                keychain: keychain,
                api: ServerTasksAPI(taskLists: saved.taskLists, tasksByListID: saved.tasksByListID),
                monitor: FakeNetworkMonitor()
            ))
        }
    }

    func testSignInSettingsAndSavedTasksCarryOver() async throws {
        try await forEachPastRelease { installation in
            let version = installation.version
            await installation.api.setOffline(true)
            let state = installation.launch()

            XCTAssertTrue(state.isSignedIn, version)
            XCTAssertEqual(state.googleAccountProfile?.email, UpgradeFixtureRecorder.accountEmail, version)

            XCTAssertEqual(state.primaryPane.sortOrder, .dueDate, version)
            XCTAssertTrue(state.primaryPane.isSortReversed, version)
            XCTAssertEqual(state.secondaryPane.sortOrder, .lastModified, version)
            XCTAssertFalse(state.secondaryPane.isSortReversed, version)
            XCTAssertTrue(state.sideBySideListsEnabled, version)
            XCTAssertEqual(state.menuBarCounterMode, .dueToday, version)
            XCTAssertFalse(state.dueDateNotificationsEnabled, version)
            XCTAssertEqual(
                installation.userDefaults.object(forKey: "automaticUpdateChecksEnabled") as? Bool, false, version
            )
            XCTAssertTrue(state.reduceTransparency, version)
            XCTAssertFalse(state.notesPreviewEnabled, version)

            XCTAssertEqual(state.taskLists.map(\.title), ["Inbox", "Work"], version)
            XCTAssertEqual(state.primaryPane.selectedListId, "work", version)
            XCTAssertEqual(state.secondaryPane.selectedListId, "inbox", version)
            let work = state.tasks(in: "work")
            XCTAssertEqual(work.map(\.title), ["Added in the app", "Write report", "Review \"draft\" & notes"], version)
            XCTAssertEqual(work.map(\.isCompleted), [false, true, false], version)
            XCTAssertEqual(work.map(\.due), [nil, "2026-12-04T00:00:00.000Z", nil], version)
            let inbox = state.tasks(in: "inbox")
            XCTAssertEqual(inbox.map(\.title), ["Plan trip ✈️", "Book flights", "Buy milk"], version)
            XCTAssertEqual(inbox.map(\.parent), [nil, "trip", nil], version)
            XCTAssertEqual(inbox.first?.notes, "Ask **Sam** about dates\n- [ ] hotel", version)
        }
    }

    /// First launch after the update has no connection: edits on the old
    /// version's saved tasks wait, survive a quit, and reach Google once.
    func testOfflineEditsWorkOnThePastReleasesSavedTasks() async throws {
        try await forEachPastRelease { installation in
            let version = installation.version
            await installation.api.setOffline(true)
            installation.monitor.send(false)
            let state = installation.launch()
            await state.bootstrapSignedInState()

            var review = try XCTUnwrap(state.tasks(in: "work").first { $0.id == "review" })
            review.title = "Review the final"
            await state.updateTask(review, in: state.primaryPane)
            let milk = try XCTUnwrap(state.tasks(in: "inbox").first { $0.id == "milk" })
            await state.toggleTask(milk, in: state.secondaryPane)
            _ = await state.addTask(title: "Added offline", in: state.primaryPane)
            XCTAssertEqual(state.pendingEditCount, 3, version)
            let sentOffline = await installation.api.writes
            XCTAssertEqual(sentOffline, [], version)

            let relaunched = installation.launch()
            XCTAssertEqual(relaunched.pendingEditCount, 3, version)
            XCTAssertTrue(relaunched.tasks(in: "work").contains { $0.title == "Added offline" }, version)

            await installation.api.setOffline(false)
            installation.monitor.send(true)
            await relaunched.bootstrapSignedInState()
            await relaunched.waitForPendingEditSync()

            XCTAssertEqual(relaunched.pendingEditCount, 0, version)
            XCTAssertTrue(relaunched.pendingEditConflicts.isEmpty, version)
            let writes = await installation.api.writes
            XCTAssertEqual(writes.count, 3, "\(version): \(writes)")
            let work = await installation.api.serverTasks(in: "work")
            XCTAssertEqual(Set(work.map(\.title)), ["Added offline", "Added in the app", "Write report", "Review the final"], version)
            let inbox = await installation.api.serverTasks(in: "inbox")
            XCTAssertEqual(inbox.first { $0.id == "milk" }?.isCompleted, true, version)
            XCTAssertEqual(inbox.first { $0.id == "trip" }?.notes, "Ask **Sam** about dates\n- [ ] hotel", version)
        }
    }

    func testTheWidgetsCopyCarriesOverAndLearnsItsAccount() async throws {
        try await forEachPastRelease { installation in
            let version = installation.version
            let store = TaskWidgetSnapshotStore(directoryURL: installation.directory)
            let before = store.read()
            XCTAssertEqual(before.authentication, .signedIn, version)
            XCTAssertEqual(before.defaultListID, "work", version)
            XCTAssertEqual(before.lists.map(\.title), ["Inbox", "Work"], version)
            XCTAssertEqual(before.lists.map { $0.tasks.map(\.id) }, [["trip", "trip-flights", "milk"], ["added", "review"]], version)

            let state = installation.launch()
            await state.bootstrapSignedInState()

            let after = store.read()
            XCTAssertEqual(after.accountKey, TaskWidgetAccountKey.make(email: UpgradeFixtureRecorder.accountEmail), version)
            XCTAssertEqual(after.lists.map(\.id), ["inbox", "work"], version)
        }
    }
}
