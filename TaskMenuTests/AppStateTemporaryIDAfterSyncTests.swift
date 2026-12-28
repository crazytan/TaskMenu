import XCTest
@testable import TaskMenu

/// A copy of a task created offline that is still held with its temporary
/// id after the sync gave it a real one, as an open editor holds it (#30
/// review, case 3). Saving, completing or deleting it reaches the real task.
@MainActor
final class AppStateTemporaryIDAfterSyncTests: OfflineEditTestCase {
    private func createOffline(_ title: String, in state: AppState) async throws -> TaskItem {
        let createdResult = await state.addTask(title: title)
        return try XCTUnwrap(createdResult)
    }

    // Case 3: the editor opened before the sync saves after it.
    func testSavingAnEditorOpenedBeforeTheSyncReachesTheRealTask() async throws {
        let state = await makeOfflineState()
        var editorCopy = try await createOffline("Water plants", in: state)
        await goOnline(state)

        editorCopy.notes = "Twice a week"
        await state.updateTask(editorCopy)

        let writes = await api.writes
        XCTAssertEqual(writes, ["create list1 Water plants", "update srv-1 Water plants"])
        let server = await api.serverTasks(in: "list1")
        XCTAssertEqual(server.first { $0.id == "srv-1" }?.notes, "Twice a week")
        XCTAssertEqual(liveTask("srv-1", in: state)?.notes, "Twice a week")
        XCTAssertNil(state.errorMessage)
    }

    func testCompletingAStaleCopyAfterTheSyncReachesTheRealTask() async throws {
        let state = await makeOfflineState()
        let staleCopy = try await createOffline("Water plants", in: state)
        await goOnline(state)

        await state.toggleTask(staleCopy)

        let writes = await api.writes
        XCTAssertEqual(writes, ["create list1 Water plants", "update srv-1 Water plants completed"])
        XCTAssertEqual(liveTask("srv-1", in: state)?.isCompleted, true)
        XCTAssertNil(state.errorMessage)
    }

    func testDeletingAStaleCopyAfterTheSyncDeletesTheRealTask() async throws {
        let state = await makeOfflineState()
        let staleCopy = try await createOffline("Water plants", in: state)
        await goOnline(state)

        await state.deleteTask(staleCopy)

        let writes = await api.writes
        XCTAssertEqual(writes, ["create list1 Water plants", "delete srv-1"])
        XCTAssertNil(liveTask("srv-1", in: state))
        XCTAssertNil(state.errorMessage)
    }

    func testAddingASubtaskUnderAStaleCopyAfterTheSyncUsesTheRealParent() async throws {
        let state = await makeOfflineState()
        let staleCopy = try await createOffline("Trip", in: state)
        await goOnline(state)

        _ = await state.addSubtask(title: "Pack", parentId: staleCopy.id)

        let writes = await api.writes
        XCTAssertEqual(writes, ["create list1 Trip", "create list1 Pack under srv-1"])
        XCTAssertEqual(state.subtasks(of: "srv-1").map(\.title), ["Pack"])
    }
}
