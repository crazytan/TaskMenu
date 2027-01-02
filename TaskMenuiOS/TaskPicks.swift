import Foundation
import Observation

/// Which tasks the actions act on besides a tapped one: those picked in
/// "Select Tasks", or the one the arrow keys are on.
@MainActor
@Observable
final class TaskPicks {
    /// Whether the list shows selection marks instead of circles to tick.
    private(set) var isSelecting = false
    private(set) var ids: Set<String> = []
    /// The row the arrow keys are on, without `isSelecting`.
    private(set) var cursor: String?
    /// The arrow keys just came to this list, whose screen knows the rows.
    var wantsCursor = false
    /// Where the cursor was, for when its task leaves the list.
    @ObservationIgnored private var cursorIndex = 0

    func startSelecting(_ ids: Set<String> = []) {
        cursor = nil
        self.ids = ids
        isSelecting = true
    }

    func toggle(_ id: String) {
        guard isSelecting else { return }
        ids.formSymmetricDifference([id])
    }

    /// Ends the selection and takes the arrow keys off the list.
    func clear() {
        isSelecting = false
        ids = []
        cursor = nil
    }

    /// Nothing for Esc to end.
    var isEmpty: Bool { !isSelecting && cursor == nil }

    func isPicked(_ id: String) -> Bool { isSelecting ? ids.contains(id) : cursor == id }

    /// Moves one row from the cursor, else from the open task. The first key
    /// goes to the first row, or up to the last one.
    func moveCursor(by step: Int, in rows: [String], openTask: String?) {
        guard !rows.isEmpty else { return clear() }
        let index: Int
        if let current = (cursor ?? openTask).flatMap(rows.firstIndex(of:)) {
            index = current + step
        } else if cursor != nil {
            // Its task was ticked or deleted: the next one took its place.
            index = step > 0 ? cursorIndex : cursorIndex - 1
        } else {
            index = step > 0 ? 0 : rows.count - 1
        }
        isSelecting = false
        ids = []
        cursorIndex = min(max(index, 0), rows.count - 1)
        cursor = rows[cursorIndex]
    }

    func placeCursor(in rows: [String]) {
        guard wantsCursor else { return }
        wantsCursor = false
        if !isSelecting, cursor == nil { moveCursor(by: 1, in: rows, openTask: nil) }
    }

    /// The tasks a key or a button acts on, in the order of the rows.
    func targets(in rows: [TaskItem], openTask: String?) -> [TaskItem] {
        if isSelecting { return rows.filter { ids.contains($0.id) } }
        guard let id = cursor ?? openTask else { return [] }
        return rows.filter { $0.id == id }
    }

    /// A task Google created got its real ID.
    func follow(_ syncedIDs: [String: String]) {
        ids = Set(ids.map { syncedIDs[$0] ?? $0 })
        cursor = cursor.map { syncedIDs[$0] ?? $0 }
    }
}

/// The Mac's rule for one button that ticks or unticks several tasks.
func marksDone(_ tasks: [TaskItem]) -> Bool { !tasks.allSatisfy(\.isCompleted) }
