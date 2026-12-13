import XCTest
@testable import TaskMenu

/// `FileTaskCacheStore` against a temporary directory: round trip, missing,
/// corrupt, and newer-schema files, and `clear()`.
final class TaskCacheStoreTests: XCTestCase {
    private var directoryURL: URL!

    override func setUp() {
        super.setUp()
        directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("TaskMenu.TaskCacheStoreTests.\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directoryURL)
        directoryURL = nil
        super.tearDown()
    }

    private func makeSnapshot(savedAt: Date = Date(timeIntervalSince1970: 1_800_000_000)) -> TaskCacheSnapshot {
        TaskCacheSnapshot(
            accountEmail: "person@example.com",
            savedAt: savedAt,
            taskLists: [TaskList(id: "list1", title: "Inbox", selfLink: nil, updated: nil)],
            tasksByListID: ["list1": [TaskItem(
                id: "t1",
                title: "Buy milk",
                notes: "2 litres",
                status: .needsAction,
                due: "2026-12-14T00:00:00.000Z",
                selfLink: nil,
                parent: nil,
                position: "00000000000000000000",
                updated: nil
            )]]
        )
    }

    func testLoadReturnsNilWhenNothingWasSaved() {
        XCTAssertNil(FileTaskCacheStore(directoryURL: directoryURL).load())
    }

    func testSaveThenLoadRoundTrips() throws {
        let store = FileTaskCacheStore(directoryURL: directoryURL)
        store.save(makeSnapshot())

        let loaded = try XCTUnwrap(store.load())
        XCTAssertEqual(loaded.schemaVersion, TaskCacheSnapshot.currentSchemaVersion)
        XCTAssertEqual(loaded.accountEmail, "person@example.com")
        XCTAssertEqual(loaded.savedAt, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(loaded.taskLists.map(\.id), ["list1"])
        let task = try XCTUnwrap(loaded.tasksByListID["list1"]?.first)
        XCTAssertEqual(task.title, "Buy milk")
        XCTAssertEqual(task.notes, "2 litres")
        XCTAssertEqual(task.due, "2026-12-14T00:00:00.000Z")
    }

    func testSaveReplacesThePreviousSnapshot() throws {
        let store = FileTaskCacheStore(directoryURL: directoryURL)
        store.save(makeSnapshot())
        var newer = makeSnapshot(savedAt: Date(timeIntervalSince1970: 1_900_000_000))
        newer.taskLists = []
        newer.tasksByListID = [:]
        store.save(newer)

        let loaded = try XCTUnwrap(store.load())
        XCTAssertEqual(loaded.savedAt, Date(timeIntervalSince1970: 1_900_000_000))
        XCTAssertTrue(loaded.taskLists.isEmpty)
    }

    func testCorruptFileLoadsAsNilAndIsRemoved() throws {
        let store = FileTaskCacheStore(directoryURL: directoryURL)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: store.fileURL)

        XCTAssertNil(store.load())
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    func testNewerSchemaLoadsAsNil() throws {
        let store = FileTaskCacheStore(directoryURL: directoryURL)
        var future = makeSnapshot()
        future.schemaVersion = TaskCacheSnapshot.currentSchemaVersion + 1
        store.save(future)

        XCTAssertNil(store.load())
    }

    func testClearRemovesTheSnapshot() {
        let store = FileTaskCacheStore(directoryURL: directoryURL)
        store.save(makeSnapshot())
        store.clear()

        XCTAssertNil(store.load())
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path))
    }
}
