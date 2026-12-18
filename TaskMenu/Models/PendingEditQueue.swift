import Foundation

/// One change made while TaskMenu could not reach Google, waiting to be sent.
/// Task snapshots carry Google's `updated` stamp as it was when the change
/// was made, so the replay can tell whether Google's copy changed since.
struct PendingEdit: Codable, Sendable, Equatable, Identifiable {
    enum Kind: Codable, Sendable, Equatable {
        /// A list created offline; `listID` is temporary until Google answers.
        case createList(listID: String, title: String)
        /// A task created offline. `task.id` is temporary, and `task.parent`
        /// may be another temporary id. A non-default status is sent as an
        /// update right after the create.
        case createTask(listID: String, task: TaskItem)
        /// Field changes (title, notes, due date, completion). `before` is the
        /// task as Google last sent it.
        case update(listID: String, before: TaskItem, after: TaskItem)
        /// A delete; `task` is the task as Google last sent it.
        case delete(listID: String, task: TaskItem)
        /// A reorder within `listID`, or a move to `destinationListID`.
        case move(
            listID: String,
            task: TaskItem,
            parentID: String?,
            previousID: String?,
            destinationListID: String?
        )
        /// A completion made from the widget for a task the app had not
        /// loaded, so it has no full copy to send as an update. Replayed as a
        /// status-only change, which leaves the task's notes alone. `task` is
        /// the task as the widget last saw it (no notes).
        case complete(listID: String, task: TaskItem)
    }

    let id: UUID
    var kind: Kind

    init(id: UUID = UUID(), kind: Kind) {
        self.id = id
        self.kind = kind
    }
}

/// The ordered queue of `PendingEdit`s, with the coalescing and
/// temporary-id rules the replay relies on. Pure value type: no I/O.
struct PendingEditQueue: Codable, Sendable, Equatable {
    private(set) var edits: [PendingEdit] = []

    var isEmpty: Bool { edits.isEmpty }
    var count: Int { edits.count }

    /// Shared with the widget, which hands completions of these tasks to the queue.
    static let temporaryIDPrefix = TaskWidgetCompletionCoordinator.temporaryIDPrefix

    static func makeTemporaryID() -> String {
        temporaryIDPrefix + UUID().uuidString
    }

    static func isTemporaryID(_ id: String) -> Bool {
        id.hasPrefix(temporaryIDPrefix)
    }

    /// Adds a change, merging it with earlier ones where the result on
    /// Google would be the same.
    ///
    /// - An update of a task created offline is folded into its create.
    /// - Successive updates of one task become one, keeping the first
    ///   `before` (Google's copy); one that ends where it started is dropped.
    /// - Deleting a task created offline drops its create, every later edit
    ///   of it, and its offline-created subtasks. Deleting a task Google
    ///   knows replaces its queued updates and moves, and keeps Google's copy
    ///   as the base for the conflict check.
    mutating func enqueue(_ kind: PendingEdit.Kind, id: UUID = UUID()) {
        switch kind {
        case let .update(listID, before, after):
            if let createIndex = edits.lastIndex(where: { $0.createsTask(after.id) }),
               case let .createTask(createListID, created) = edits[createIndex].kind {
                var folded = after
                folded.parent = created.parent
                edits[createIndex].kind = .createTask(listID: createListID, task: folded)
                return
            }
            if let updateIndex = edits.lastIndex(where: { $0.updatesTask(after.id) }),
               case let .update(_, firstBefore, _) = edits[updateIndex].kind {
                if Self.hasSameFields(firstBefore, after) {
                    edits.remove(at: updateIndex)
                } else {
                    edits[updateIndex].kind = .update(listID: listID, before: firstBefore, after: after)
                }
                return
            }
            if Self.hasSameFields(before, after) { return }
            edits.append(PendingEdit(id: id, kind: kind))
        case let .delete(listID, task):
            let offlineIDs = offlineCreatedSubtree(of: task.id)
            if offlineIDs.contains(task.id) {
                edits.removeAll { edit in offlineIDs.contains { edit.refersToTask($0) } }
                return
            }
            var base = task
            if let firstUpdate = edits.first(where: { $0.updatesTask(task.id) }),
               case let .update(_, before, _) = firstUpdate.kind {
                base = before
            } else if let firstMove = edits.first(where: { $0.movesTask(task.id) }),
                      case let .move(_, moved, _, _, _) = firstMove.kind {
                base = moved
            } else if let firstCompletion = edits.first(where: { $0.completesTask(task.id) }),
                      case let .complete(_, completed) = firstCompletion.kind {
                base = completed
            }
            edits.removeAll { edit in
                edit.updatesTask(task.id) || edit.movesTask(task.id) || edit.completesTask(task.id)
                    || offlineIDs.contains { edit.refersToTask($0) }
            }
            edits.append(PendingEdit(id: id, kind: .delete(listID: listID, task: base)))
        case let .complete(_, task):
            // Tapped twice before it synced: one completion is enough.
            if edits.contains(where: { $0.completesTask(task.id) }) { return }
            edits.append(PendingEdit(id: id, kind: kind))
        case .createList, .createTask, .move:
            edits.append(PendingEdit(id: id, kind: kind))
        }
    }

    /// Whether two copies of a task agree on every field an update sends.
    static func hasSameFields(_ lhs: TaskItem, _ rhs: TaskItem) -> Bool {
        lhs.title == rhs.title && lhs.notes == rhs.notes && lhs.status == rhs.status && lhs.due == rhs.due
    }

    /// `taskID` (when it was created offline) plus every task created offline
    /// beneath it, at any depth.
    private func offlineCreatedSubtree(of taskID: String) -> Set<String> {
        var created: [String: String?] = [:]
        for edit in edits {
            if case let .createTask(_, task) = edit.kind {
                created[task.id] = task.parent
            }
        }
        var result: Set<String> = created[taskID] != nil ? [taskID] : []
        var frontier: Set<String> = [taskID]
        while !frontier.isEmpty {
            let children = created.compactMap { id, parent in
                parent.flatMap { frontier.contains($0) ? id : nil }
            }.filter { !result.contains($0) }
            result.formUnion(children)
            frontier = Set(children)
        }
        return result
    }

    /// Removes the edit with `id`, if it is still queued.
    mutating func remove(id: UUID) {
        edits.removeAll { $0.id == id }
    }

    /// Replaces what the edit with `id` does, keeping its place in the queue
    /// (a replay that got part of the way, such as a create whose follow-up
    /// completion still has to be sent).
    mutating func replace(id: UUID, with kind: PendingEdit.Kind) {
        guard let index = edits.firstIndex(where: { $0.id == id }) else { return }
        edits[index].kind = kind
    }

    /// After Google created a task queued with `temporaryID`, points every
    /// later edit that refers to it at `realID`.
    mutating func replaceTaskID(_ temporaryID: String, with realID: String) {
        func swap(_ id: String?) -> String? { id == temporaryID ? realID : id }
        func swapTask(_ task: TaskItem) -> TaskItem {
            var copy = TaskItem(
                id: task.id == temporaryID ? realID : task.id,
                title: task.title,
                notes: task.notes,
                status: task.status,
                due: task.due,
                selfLink: task.selfLink,
                parent: task.parent,
                position: task.position,
                updated: task.updated
            )
            copy.parent = swap(task.parent)
            return copy
        }
        for index in edits.indices {
            switch edits[index].kind {
            case .createList:
                break
            case let .createTask(listID, task):
                edits[index].kind = .createTask(listID: listID, task: swapTask(task))
            case let .update(listID, before, after):
                edits[index].kind = .update(listID: listID, before: swapTask(before), after: swapTask(after))
            case let .delete(listID, task):
                edits[index].kind = .delete(listID: listID, task: swapTask(task))
            case let .complete(listID, task):
                edits[index].kind = .complete(listID: listID, task: swapTask(task))
            case let .move(listID, task, parentID, previousID, destinationListID):
                edits[index].kind = .move(
                    listID: listID,
                    task: swapTask(task),
                    parentID: swap(parentID),
                    previousID: swap(previousID),
                    destinationListID: destinationListID
                )
            }
        }
    }

    /// After Google created a list queued with `temporaryID`, points every
    /// later edit that refers to it at `realID`.
    /// Records that Google's copy of `taskID` now carries `updated` because
    /// this device wrote it, so the edits still queued for that task are not
    /// mistaken for edits made against an older copy.
    mutating func rebase(taskID: String, updated: String?) {
        func rebased(_ task: TaskItem) -> TaskItem {
            task.id == taskID ? task.with(updated: .some(updated)) : task
        }
        for index in edits.indices {
            switch edits[index].kind {
            case .createList, .createTask:
                break
            case let .update(listID, before, after):
                edits[index].kind = .update(listID: listID, before: rebased(before), after: after)
            case let .delete(listID, task):
                edits[index].kind = .delete(listID: listID, task: rebased(task))
            case let .complete(listID, task):
                edits[index].kind = .complete(listID: listID, task: rebased(task))
            case let .move(listID, task, parentID, previousID, destinationListID):
                edits[index].kind = .move(
                    listID: listID,
                    task: rebased(task),
                    parentID: parentID,
                    previousID: previousID,
                    destinationListID: destinationListID
                )
            }
        }
    }

    mutating func replaceListID(_ temporaryID: String, with realID: String) {
        func swap(_ id: String) -> String { id == temporaryID ? realID : id }
        for index in edits.indices {
            switch edits[index].kind {
            case let .createList(listID, title):
                edits[index].kind = .createList(listID: swap(listID), title: title)
            case let .createTask(listID, task):
                edits[index].kind = .createTask(listID: swap(listID), task: task)
            case let .update(listID, before, after):
                edits[index].kind = .update(listID: swap(listID), before: before, after: after)
            case let .delete(listID, task):
                edits[index].kind = .delete(listID: swap(listID), task: task)
            case let .complete(listID, task):
                edits[index].kind = .complete(listID: swap(listID), task: task)
            case let .move(listID, task, parentID, previousID, destinationListID):
                edits[index].kind = .move(
                    listID: swap(listID),
                    task: task,
                    parentID: parentID,
                    previousID: previousID,
                    destinationListID: destinationListID.map(swap)
                )
            }
        }
    }
}

extension TaskItem {
    /// The same task with another id, parent, or `updated` stamp.
    func with(id: String? = nil, parent: String?? = nil, updated: String?? = nil) -> TaskItem {
        TaskItem(
            id: id ?? self.id,
            title: title,
            notes: notes,
            status: status,
            due: due,
            selfLink: selfLink,
            parent: parent ?? self.parent,
            position: position,
            updated: updated ?? self.updated
        )
    }
}

extension PendingEdit {
    /// The task the edit acts on; nil for a list creation.
    var taskID: String? {
        switch kind {
        case .createList: nil
        case let .createTask(_, task): task.id
        case let .update(_, _, after): after.id
        case let .delete(_, task): task.id
        case let .move(_, task, _, _, _): task.id
        case let .complete(_, task): task.id
        }
    }

    /// The list the edit is sent to.
    var listID: String {
        switch kind {
        case let .createList(listID, _): listID
        case let .createTask(listID, _): listID
        case let .update(listID, _, _): listID
        case let .delete(listID, _): listID
        case let .move(listID, _, _, _, _): listID
        case let .complete(listID, _): listID
        }
    }

    /// Google's copy of the task when the edit was made, for the conflict
    /// check; nil for creates and for tasks created offline.
    var serverBase: TaskItem? {
        let base: TaskItem
        switch kind {
        case .createList, .createTask: return nil
        case let .update(_, before, _): base = before
        case let .delete(_, task): base = task
        case let .move(_, task, _, _, _): base = task
        case let .complete(_, task): base = task
        }
        return PendingEditQueue.isTemporaryID(base.id) ? nil : base
    }

    func createsTask(_ id: String) -> Bool {
        if case let .createTask(_, task) = kind { return task.id == id }
        return false
    }

    func updatesTask(_ id: String) -> Bool {
        if case let .update(_, _, after) = kind { return after.id == id }
        return false
    }

    func movesTask(_ id: String) -> Bool {
        if case let .move(_, task, _, _, _) = kind { return task.id == id }
        return false
    }

    func completesTask(_ id: String) -> Bool {
        if case let .complete(_, task) = kind { return task.id == id }
        return false
    }

    /// Whether the edit acts on `id` or places a task next to or under it.
    func refersToTask(_ id: String) -> Bool {
        switch kind {
        case .createList: return false
        case let .createTask(_, task): return task.id == id || task.parent == id
        case let .update(_, _, after): return after.id == id
        case let .delete(_, task): return task.id == id
        case let .move(_, task, parentID, previousID, _):
            return task.id == id || parentID == id || previousID == id
        case let .complete(_, task): return task.id == id
        }
    }
}

/// A queued change the replay did not apply, kept until the user chooses.
struct PendingEditConflict: Codable, Sendable, Equatable, Identifiable {
    enum Reason: Codable, Sendable, Equatable {
        /// Google's copy changed after the edit was made.
        case changedElsewhere
        /// The task is gone on Google.
        case deletedElsewhere
        /// Google rejected the edit for another reason.
        case failed(message: String)
    }

    let edit: PendingEdit
    /// Google's copy when the conflict was found; nil when it is gone.
    let serverTask: TaskItem?
    let reason: Reason

    var id: UUID { edit.id }

    /// The task's title, as the user knows it: after the edit for an update.
    var title: String {
        switch edit.kind {
        case let .createList(_, title): title
        case let .createTask(_, task): task.title
        case let .update(_, _, after): after.title
        case let .delete(_, task): task.title
        case let .move(_, task, _, _, _): task.title
        case let .complete(_, task): task.title
        }
    }

    /// What the queued change does, for the Review list, e.g.
    /// "Title: Buy milk → Buy oat milk".
    var changeDescription: String {
        switch edit.kind {
        case .createList:
            return "Created list"
        case .createTask:
            return "Created"
        case let .update(_, before, after):
            var parts: [String] = []
            if before.title != after.title {
                parts.append("Title: \(before.title) → \(after.title)")
            }
            if before.status != after.status {
                parts.append(after.isCompleted ? "Marked completed" : "Marked not completed")
            }
            if before.notes != after.notes {
                parts.append("Notes changed")
            }
            if before.due != after.due {
                parts.append(after.due == nil ? "Due date removed" : "Due date changed")
            }
            return parts.isEmpty ? "Edited" : parts.joined(separator: "; ")
        case .delete:
            return "Deleted"
        case let .move(_, _, _, _, destinationListID):
            return destinationListID == nil ? "Reordered" : "Moved to another list"
        case .complete:
            return "Marked completed from the widget"
        }
    }
}

/// How far the replay in flight has got.
struct PendingEditSyncProgress: Equatable, Sendable {
    var completed: Int
    var total: Int

    var fractionCompleted: Double {
        total == 0 ? 1 : Double(completed) / Double(total)
    }
}
