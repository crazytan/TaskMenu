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
        /// Field changes (title, notes, due date, deadline, completion). `before` is the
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
    /// Set, and saved, just before the edit is sent, and on an edit queued
    /// because its direct request failed. Google may have it even though no
    /// reply came back (a timeout, Wi-Fi dropping, the app quitting
    /// mid-request), so the retry of a create looks for it first, and later
    /// edits are never merged into this one. Optional so a queue saved
    /// before this existed still loads.
    var sendAttempted: Bool?
    /// For a create, what Google already had when it was first sent: the ids
    /// of the list's tasks (or of the lists), plus those this device created
    /// since. The retry after a lost reply takes only another one for its
    /// own. Nil when that was not known, or in a queue saved before this
    /// existed.
    var knownIDs: [String]?
    /// How often Google answered this edit with a temporary error, and since
    /// when: past a limit it is set aside for review, so it cannot hold up
    /// the edits behind it for good (`PendingEditQueue.noteServerError`).
    var failedTries: Int?
    var failingSince: Date?

    /// For a delete, the subtasks the user saw go with the task. Google
    /// deletes whatever is beneath it by then, so one that is new or changed
    /// there is asked about. Nil when that was not known.
    var knownSubtasks: [TaskItem]?

    /// The Google account the edit belongs to, once known: its list may be
    /// gone from the screen by the time it is sent. Optional so a queue saved
    /// before this existed still loads.
    var accountID: String?

    init(id: UUID = UUID(), kind: Kind, sendAttempted: Bool = false, knownIDs: [String]? = nil) {
        self.id = id
        self.kind = kind
        self.sendAttempted = sendAttempted ? true : nil
        self.knownIDs = knownIDs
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
    ///   Updates on either side of a move of the task stay apart.
    /// - Deleting a task created offline drops its create, every later edit
    ///   of it, and its offline-created subtasks: those under it now, not
    ///   one moved out since. Deleting a task Google
    ///   knows replaces its queued updates and moves, and keeps Google's copy
    ///   as the base for the conflict check, and the list Google has it in.
    ///
    /// `sentID` names the edit whose request is in flight. It is never
    /// merged into or dropped: it leaves the queue when Google answers, and
    /// would take a newer change with it. A change to the same task is
    /// queued after it instead, and deleting a task whose create is in
    /// flight queues a delete that follows the create's real id. An edit
    /// already sent once (`sendAttempted`) is kept the same way: Google may
    /// have it, and its retry finds out.
    ///
    /// `attempted` marks the new edit itself as sent once, and
    /// `knownSubtasks` goes with a delete (`PendingEdit.knownSubtasks`).
    ///
    /// When the change takes the task back to the fields Google has, nothing
    /// is left to send: returns Google's copy, whose `updated` stamp the task
    /// on screen has to carry again.
    @discardableResult
    mutating func enqueue(
        _ kind: PendingEdit.Kind,
        id: UUID = UUID(),
        sending sentID: UUID? = nil,
        attempted: Bool = false,
        knownSubtasks: [TaskItem]? = nil
    ) -> TaskItem? {
        func isPinned(_ edit: PendingEdit) -> Bool {
            edit.id == sentID || edit.sendAttempted == true
        }
        switch kind {
        case let .update(listID, before, after):
            if let createIndex = edits.lastIndex(where: { $0.createsTask(after.id) }),
               !isPinned(edits[createIndex]),
               case let .createTask(createListID, created) = edits[createIndex].kind {
                var folded = after
                folded.parent = created.parent
                edits[createIndex].kind = .createTask(listID: createListID, task: folded)
                return nil
            }
            if let updateIndex = edits.lastIndex(where: { $0.updatesTask(after.id) }),
               !isPinned(edits[updateIndex]),
               // A move in between, of the task or of its parent, may take it
               // to another list: the earlier update is sent before that, in
               // the old list.
               edits[updateIndex].listID == listID,
               !edits[(updateIndex + 1)...].contains(where: { $0.movesTask(after.id) }),
               case let .update(_, firstBefore, _) = edits[updateIndex].kind {
                if Self.hasSameFields(firstBefore, after) {
                    edits.remove(at: updateIndex)
                    return firstBefore
                }
                edits[updateIndex].kind = .update(listID: listID, before: firstBefore, after: after)
                return nil
            }
            if Self.hasSameFields(before, after) { return before }
            edits.append(PendingEdit(id: id, kind: kind, sendAttempted: attempted))
        case let .delete(listID, task):
            let offlineIDs = offlineCreatedSubtree(of: task.id)
            let unsentIDs = offlineIDs.filter { id in
                !edits.contains { isPinned($0) && $0.createsTask(id) }
            }
            if unsentIDs.contains(task.id) {
                dropTasks(unsentIDs)
                return nil
            }
            // The first update or move of the task that the delete replaces
            // holds Google's copy and the list Google has it in: a later
            // move to another list is dropped with it, so the delete goes to
            // that list. But when another task moves to another list after
            // it, that may be the parent, taking this one along: the task's
            // own moves stay, and the delete goes to the list it ends up in.
            var base = task
            var deleteListID = listID
            var keepsMoves = false
            if let firstIndex = edits.firstIndex(where: { edit in
                !isPinned(edit) && (edit.updatesTask(task.id) || edit.movesTask(task.id) || edit.completesTask(task.id))
            }) {
                keepsMoves = edits[firstIndex...].contains { $0.movesToAnotherList && !$0.movesTask(task.id) }
                base = deleteBase(of: task, from: firstIndex, isPinned: isPinned)
                if !keepsMoves { deleteListID = edits[firstIndex].listID }
            }
            edits.removeAll { edit in
                !isPinned(edit) && (edit.updatesTask(task.id) || edit.completesTask(task.id)
                    || (!keepsMoves && edit.movesTask(task.id)))
            }
            dropTasks(unsentIDs)
            var delete = PendingEdit(id: id, kind: .delete(listID: deleteListID, task: base), sendAttempted: attempted)
            delete.knownSubtasks = knownSubtasks
            edits.append(delete)
        case let .complete(_, task):
            // Tapped twice before it synced: one completion is enough, unless
            // the task was reopened in between.
            if let last = edits.last(where: { $0.completesTask(task.id) || $0.updatesTask(task.id) }),
               last.completesTask(task.id) {
                return nil
            }
            edits.append(PendingEdit(id: id, kind: kind, sendAttempted: attempted))
        case .createList, .createTask, .move:
            edits.append(PendingEdit(id: id, kind: kind, sendAttempted: attempted))
        }
        return nil
    }

    /// Google's copy of `task` as this app last had it, for the conflict
    /// check of a delete that replaces the queued edits from `index` on. A
    /// widget completion may have been made on a newer copy, which the user
    /// deleting the task here never saw: that one must not vouch for it.
    private func deleteBase(of task: TaskItem, from index: Int, isPinned: (PendingEdit) -> Bool) -> TaskItem {
        let replaced = edits[index...].filter { !isPinned($0) && $0.taskID == task.id }
        for edit in replaced {
            guard case let .complete(_, seen) = edit.kind else { return edit.serverBase ?? task }
            if seen.updated == task.updated { return seen }
        }
        // Shown completed for the widget; Google's copy was still open.
        var base = task
        base.isCompleted = false
        return base
    }

    /// Whether Google certainly does not have `taskID`: its create is still
    /// queued and was never sent.
    func isUnsentCreate(of taskID: String, sending sentID: UUID?) -> Bool {
        edits.contains { $0.createsTask(taskID) && $0.id != sentID && $0.sendAttempted != true }
    }

    /// Another device moved `taskID` from `listID` to `newListID`: its edits
    /// go there, up to one that moves it to another list itself.
    mutating func follow(taskID: String, from listID: String, to newListID: String) {
        for index in edits.indices where edits[index].taskID == taskID && edits[index].listID == listID {
            edits[index].move(toList: newListID)
            if edits[index].movesToAnotherList { return }
        }
    }

    /// Notes each edit's account where it is not known yet.
    mutating func fillAccountIDs(_ accountIDOfList: (String) -> String?) {
        for index in edits.indices where edits[index].accountID == nil {
            edits[index].accountID = accountIDOfList(edits[index].listID)
        }
    }

    /// Takes the edits that match out of the queue, in order.
    mutating func extract(where matches: (PendingEdit) -> Bool) -> PendingEditQueue {
        var extracted = PendingEditQueue()
        extracted.edits = edits.filter(matches)
        edits.removeAll(where: matches)
        return extracted
    }

    /// Whether an edit is sent to `listID`, or moves a task into it.
    func usesList(_ listID: String) -> Bool {
        edits.contains { edit in
            if case let .move(_, _, _, _, destinationListID) = edit.kind, destinationListID == listID { return true }
            return edit.listID == listID
        }
    }

    /// Whether two copies of a task agree on every field an update sends.
    static func hasSameFields(_ lhs: TaskItem, _ rhs: TaskItem) -> Bool {
        lhs.title == rhs.title && lhs.notes == rhs.notes && lhs.status == rhs.status && lhs.due == rhs.due
            && !changesDeadline(from: lhs, to: rhs)
    }

    /// Whether two copies of a task have another deadline. By day: Google may
    /// send an empty deadline where there is none.
    static func changesDeadline(from before: TaskItem, to after: TaskItem) -> Bool {
        before.deadlineDate != after.deadlineDate
    }

    /// Drops every edit that acts on `taskIDs`, tasks Google never got, or
    /// that puts a task under one of them. A task placed after one of them
    /// takes its place instead.
    private mutating func dropTasks(_ taskIDs: Set<String>) {
        for index in edits.indices {
            guard case let .move(listID, task, parentID, previousID?, destinationListID) = edits[index].kind,
                  taskIDs.contains(previousID)
            else { continue }
            var place: String? = previousID
            var end = index
            while let id = place, taskIDs.contains(id) {
                // New tasks come first among their siblings until moved.
                guard let moveIndex = edits[..<end].lastIndex(where: { $0.movesTask(id) }),
                      case let .move(_, _, _, earlierID, _) = edits[moveIndex].kind
                else {
                    place = nil
                    break
                }
                place = earlierID
                end = moveIndex
            }
            edits[index].kind = .move(
                listID: listID,
                task: task,
                parentID: parentID,
                previousID: place,
                destinationListID: destinationListID
            )
        }
        edits.removeAll { edit in
            if let id = edit.taskID, taskIDs.contains(id) { return true }
            if case let .move(_, _, parentID?, _, _) = edit.kind { return taskIDs.contains(parentID) }
            return false
        }
        // Created under a dropped task and moved out since: created at the
        // top level instead, and its own moves take it from there.
        for index in edits.indices {
            guard case let .createTask(listID, task) = edits[index].kind,
                  let parentID = task.parent, taskIDs.contains(parentID)
            else { continue }
            edits[index].kind = .createTask(listID: listID, task: task.with(parent: .some(nil)))
        }
    }

    /// `taskID` (when it was created offline) plus every task created offline
    /// that is beneath it now, at any depth: a queued move may have taken one
    /// out from under it, or put one there.
    private func offlineCreatedSubtree(of taskID: String) -> Set<String> {
        var created: [String: String?] = [:]
        for edit in edits {
            switch edit.kind {
            case let .createTask(_, task):
                created[task.id] = .some(task.parent)
            case let .move(_, task, parentID, _, _) where created[task.id] != nil:
                created[task.id] = .some(parentID)
            default:
                break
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

    /// Puts an edit made before those queued from `index` on in its place,
    /// without merging (a request sent directly that failed only now). Later
    /// updates of the same task keep what they changed and take the rest
    /// from it.
    mutating func insert(_ edit: PendingEdit, at index: Int) {
        edits.insert(edit, at: index)
        if case let .update(_, _, after) = edit.kind {
            rebaseUpdates(of: after.id, onto: after, from: index + 1)
        }
    }

    /// Makes the queued updates of `taskID`, from `index` on, start from
    /// `base`: each keeps the fields it changed and takes the others from the
    /// copy before it. Without this an update, which sends every field,
    /// would put back what an earlier request changed. One left with nothing
    /// to change is dropped, unless it was already sent.
    mutating func rebaseUpdates(of taskID: String, onto base: TaskItem, from index: Int = 0) {
        var current = base
        var emptied: Set<UUID> = []
        for position in edits.indices where position >= index {
            guard case let .update(listID, before, after) = edits[position].kind, after.id == taskID else { continue }
            let newBefore = before.withFields(of: current)
            let newAfter = after.withFields(of: current.applyingChanges(from: before, to: after))
            edits[position].kind = .update(listID: listID, before: newBefore, after: newAfter)
            if Self.hasSameFields(newBefore, newAfter), edits[position].sendAttempted != true {
                emptied.insert(edits[position].id)
            }
            current = newAfter
        }
        edits.removeAll { emptied.contains($0.id) }
    }

    /// The fields `taskID` has once every queued update of it is sent; nil
    /// when none is queued.
    func lastUpdate(of taskID: String) -> TaskItem? {
        guard case let .update(_, _, after)? = edits.last(where: { $0.updatesTask(taskID) })?.kind else { return nil }
        return after
    }

    /// Notes that the edit with `id` is about to be sent (`sendAttempted`),
    /// and for a create what Google has before it (`PendingEdit.knownIDs`).
    mutating func markSendAttempted(id: UUID, knownIDs: [String]? = nil) {
        guard let index = edits.firstIndex(where: { $0.id == id }) else { return }
        edits[index].sendAttempted = true
        edits[index].knownIDs = knownIDs
    }

    /// Takes that back: Google refused the request, so it does not have it.
    mutating func unmarkSendAttempted(id: UUID) {
        guard let index = edits.firstIndex(where: { $0.id == id }) else { return }
        edits[index].sendAttempted = nil
        edits[index].knownIDs = nil
    }

    /// Notes that this device created `id` on Google, so no create still
    /// waiting for its retry takes it for its own.
    mutating func addKnownID(_ id: String) {
        for index in edits.indices where edits[index].knownIDs?.contains(id) == false {
            edits[index].knownIDs?.append(id)
        }
    }

    /// Tries, and time since the first of them, after which an edit Google
    /// keeps answering with a temporary error is set aside. Both, so neither
    /// a short outage nor a burst of retries is enough.
    static let maximumServerErrors = 3
    static let maximumServerErrorTime: TimeInterval = 60 * 60

    /// Counts a temporary error at Google for the edit with `id`. True when
    /// it has failed often and long enough to be set aside.
    mutating func noteServerError(id: UUID, at now: Date) -> Bool {
        guard let index = edits.firstIndex(where: { $0.id == id }) else { return false }
        let tries = (edits[index].failedTries ?? 0) + 1
        let since = edits[index].failingSince ?? now
        edits[index].failedTries = tries
        edits[index].failingSince = since
        return tries >= Self.maximumServerErrors && now.timeIntervalSince(since) >= Self.maximumServerErrorTime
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
        // What is left of it has not been sent.
        edits[index].sendAttempted = nil
        edits[index].knownIDs = nil
        edits[index].failedTries = nil
        edits[index].failingSince = nil
    }

    /// After Google created a task queued with `temporaryID`, points every
    /// later edit that refers to it at `realID`.
    mutating func replaceTaskID(_ temporaryID: String, with realID: String) {
        for index in edits.indices {
            edits[index].replaceTaskID(temporaryID, with: realID)
        }
    }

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

    /// After Google created a list queued with `temporaryID`, points every
    /// later edit that refers to it at `realID`.
    mutating func replaceListID(_ temporaryID: String, with realID: String) {
        for index in edits.indices {
            edits[index].replaceListID(temporaryID, with: realID)
        }
    }
}

extension TaskItem {
    /// The same task with the fields an update sends taken from `other`.
    func withFields(of other: TaskItem) -> TaskItem {
        var copy = self
        copy.title = other.title
        copy.notes = other.notes
        copy.status = other.status
        copy.due = other.due
        copy.deadline = other.deadline
        return copy
    }

    /// The same task with the fields that differ between `before` and
    /// `after` taken from `after`.
    func applyingChanges(from before: TaskItem, to after: TaskItem) -> TaskItem {
        var copy = self
        if before.title != after.title { copy.title = after.title }
        if before.notes != after.notes { copy.notes = after.notes }
        if before.status != after.status { copy.status = after.status }
        if before.due != after.due { copy.due = after.due }
        if PendingEditQueue.changesDeadline(from: before, to: after) { copy.deadline = after.deadline }
        return copy
    }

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
            updated: updated ?? self.updated,
            deadline: deadline
        )
    }
}

extension PendingEdit {
    /// Points the edit at `realID` wherever it names the task `temporaryID`.
    mutating func replaceTaskID(_ temporaryID: String, with realID: String) {
        func swap(_ id: String?) -> String? { id == temporaryID ? realID : id }
        func swapTask(_ task: TaskItem) -> TaskItem {
            task.with(id: swap(task.id), parent: .some(swap(task.parent)))
        }
        knownSubtasks = knownSubtasks?.map(swapTask)
        switch kind {
        case .createList:
            break
        case let .createTask(listID, task):
            kind = .createTask(listID: listID, task: swapTask(task))
        case let .update(listID, before, after):
            kind = .update(listID: listID, before: swapTask(before), after: swapTask(after))
        case let .delete(listID, task):
            kind = .delete(listID: listID, task: swapTask(task))
        case let .complete(listID, task):
            kind = .complete(listID: listID, task: swapTask(task))
        case let .move(listID, task, parentID, previousID, destinationListID):
            kind = .move(
                listID: listID,
                task: swapTask(task),
                parentID: swap(parentID),
                previousID: swap(previousID),
                destinationListID: destinationListID
            )
        }
    }

    /// Points the edit at `realID` wherever it names the list `temporaryID`.
    mutating func replaceListID(_ temporaryID: String, with realID: String) {
        func swap(_ id: String) -> String { id == temporaryID ? realID : id }
        switch kind {
        case let .createList(listID, title):
            kind = .createList(listID: swap(listID), title: title)
        case let .createTask(listID, task):
            kind = .createTask(listID: swap(listID), task: task)
        case let .update(listID, before, after):
            kind = .update(listID: swap(listID), before: before, after: after)
        case let .delete(listID, task):
            kind = .delete(listID: swap(listID), task: task)
        case let .complete(listID, task):
            kind = .complete(listID: swap(listID), task: task)
        case let .move(listID, task, parentID, previousID, destinationListID):
            kind = .move(
                listID: swap(listID),
                task: task,
                parentID: parentID,
                previousID: previousID,
                destinationListID: destinationListID.map(swap)
            )
        }
    }

    /// Sends the edit to another list than the one it was made in.
    mutating func move(toList newListID: String) {
        switch kind {
        case .createList: break
        case let .createTask(_, task): kind = .createTask(listID: newListID, task: task)
        case let .update(_, before, after): kind = .update(listID: newListID, before: before, after: after)
        case let .delete(_, task): kind = .delete(listID: newListID, task: task)
        case let .complete(_, task): kind = .complete(listID: newListID, task: task)
        case let .move(_, task, parentID, previousID, destinationListID):
            kind = .move(
                listID: newListID,
                task: task,
                parentID: parentID,
                previousID: previousID,
                destinationListID: destinationListID
            )
        }
    }

    /// Whether the edit names a list or task that Google has not created.
    /// Its own id does not count when it is the edit that creates it.
    var dependsOnTemporaryID: Bool {
        let ids: [String?] = switch kind {
        case .createList: []
        case let .createTask(listID, task): [listID, task.parent]
        case let .update(listID, _, after): [listID, after.id]
        case let .delete(listID, task), let .complete(listID, task): [listID, task.id]
        case let .move(listID, task, parentID, previousID, destinationListID):
            [listID, task.id, parentID, previousID, destinationListID]
        }
        return ids.contains { $0.map(PendingEditQueue.isTemporaryID) == true }
    }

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
    var listID: String { kind.listID }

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

    var movesToAnotherList: Bool {
        if case .move(_, _, _, _, .some) = kind { return true }
        return false
    }
}

extension PendingEdit.Kind {
    /// The list the edit is sent to.
    var listID: String {
        switch self {
        case let .createList(listID, _): listID
        case let .createTask(listID, _): listID
        case let .update(listID, _, _): listID
        case let .delete(listID, _): listID
        case let .move(listID, _, _, _, _): listID
        case let .complete(listID, _): listID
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

    var edit: PendingEdit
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
                parts.append(after.due == nil ? "Scheduled date removed" : "Scheduled date changed")
            }
            if PendingEditQueue.changesDeadline(from: before, to: after) {
                parts.append(after.deadlineDate == nil ? "Deadline removed" : "Deadline changed")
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
