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

    static let temporaryIDPrefix = "local-"

    static func makeTemporaryID() -> String {
        temporaryIDPrefix + UUID().uuidString
    }

    static func isTemporaryID(_ id: String) -> Bool {
        id.hasPrefix(temporaryIDPrefix)
    }

    /// Adds a change, merging it with earlier ones where the result on
    /// Google would be the same.
    mutating func enqueue(_ kind: PendingEdit.Kind, id: UUID = UUID()) {
        edits.append(PendingEdit(id: id, kind: kind))
    }

    /// Removes the edit with `id`, if it is still queued.
    mutating func remove(id: UUID) {
        edits.removeAll { $0.id == id }
    }

    /// After Google created a task queued with `temporaryID`, points every
    /// later edit that refers to it at `realID`.
    mutating func replaceTaskID(_ temporaryID: String, with realID: String) {}

    /// After Google created a list queued with `temporaryID`, points every
    /// later edit that refers to it at `realID`.
    mutating func replaceListID(_ temporaryID: String, with realID: String) {}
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

    /// The task's title, as the user knows it.
    var title: String { "" }

    /// What the queued change does, for the Review list, e.g.
    /// "Title: Buy milk → Buy oat milk".
    var changeDescription: String { "" }
}
