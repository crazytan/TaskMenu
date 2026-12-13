import XCTest
@testable import TaskMenu

/// `FilePendingEditStore` against a temporary directory: round trip of every
/// edit kind and of conflicts, missing, corrupt, and newer-schema files,
/// `clear()`, and the Application Support default location.
final class PendingEditStoreTests: XCTestCase {
    private var directoryURL: URL!

    override func setUp() {
        super.setUp()
        directoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("TaskMenu.PendingEditStoreTests.\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directoryURL)
        directoryURL = nil
        super.tearDown()
    }

    private func task(_ id: String, _ title: String, updated: String? = "2026-12-10T10:00:00.000Z") -> TaskItem {
        TaskItem(
            id: id,
            title: title,
            notes: "notes for \(title)",
            status: .needsAction,
            due: "2026-12-14T00:00:00.000Z",
            selfLink: nil,
            parent: nil,
            position: "00000000000000000000",
            updated: updated
        )
    }

    private func makeSnapshot() -> PendingEditSnapshot {
        var renamed = task("t1", "Buy oat milk")
        renamed.isCompleted = true
        var queue = PendingEditQueue()
        queue.enqueue(.createList(listID: "local-L", title: "Groceries"))
        queue.enqueue(.createTask(listID: "local-L", task: task("local-T", "Eggs", updated: nil)))
        queue.enqueue(.update(listID: "list1", before: task("t1", "Buy milk"), after: renamed))
        queue.enqueue(.delete(listID: "list1", task: task("t2", "Old task")))
        queue.enqueue(.move(
            listID: "list1",
            task: task("t3", "Move me"),
            parentID: nil,
            previousID: "t4",
            destinationListID: "list2"
        ))
        let conflict = PendingEditConflict(
            edit: PendingEdit(kind: .update(listID: "list1", before: task("t5", "A"), after: task("t5", "B"))),
            serverTask: task("t5", "C", updated: "2026-12-11T10:00:00.000Z"),
            reason: .changedElsewhere
        )
        return PendingEditSnapshot(accountEmail: "person@example.com", queue: queue, conflicts: [conflict])
    }

    func testLoadReturnsNilWhenNothingWasSaved() {
        XCTAssertNil(FilePendingEditStore(directoryURL: directoryURL).load())
    }

    func testSaveThenLoadRoundTripsEveryEditKindAndConflicts() throws {
        let store = FilePendingEditStore(directoryURL: directoryURL)
        let snapshot = makeSnapshot()
        store.save(snapshot)

        let loaded = try XCTUnwrap(store.load())
        XCTAssertEqual(loaded, snapshot)
        XCTAssertEqual(loaded.schemaVersion, PendingEditSnapshot.currentSchemaVersion)
        XCTAssertEqual(loaded.queue.count, 5)
        XCTAssertEqual(loaded.conflicts.count, 1)
    }

    func testCorruptFileLoadsAsNilAndIsRemoved() throws {
        let store = FilePendingEditStore(directoryURL: directoryURL)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: store.fileURL)

        XCTAssertNil(store.load())
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    func testNewerSchemaLoadsAsNil() {
        let store = FilePendingEditStore(directoryURL: directoryURL)
        var future = makeSnapshot()
        future.schemaVersion = PendingEditSnapshot.currentSchemaVersion + 1
        store.save(future)

        XCTAssertNil(store.load())
    }

    func testClearRemovesTheFile() {
        let store = FilePendingEditStore(directoryURL: directoryURL)
        store.save(makeSnapshot())
        store.clear()

        XCTAssertNil(store.load())
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    func testDefaultLocationIsApplicationSupportNotCaches() {
        let path = FilePendingEditStore().fileURL.path
        let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)

        XCTAssertTrue(applicationSupport.contains { path.hasPrefix($0.path) }, path)
        XCTAssertFalse(caches.contains { path.hasPrefix($0.path) }, path)
    }
}
