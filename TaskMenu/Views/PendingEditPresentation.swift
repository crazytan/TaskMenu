import Foundation

/// Wording and choices for the offline edit queue's UI: the strip under the
/// list, the conflict review alerts, and the sign-out confirmation. Kept
/// free of AppKit so it can be tested.
enum PendingEditPresentation {
    #if os(macOS)
    static let deviceName = "this Mac"
    #else
    static let deviceName = "this device"
    #endif

    /// The marker on a task row, or a list in the picker, whose change has
    /// not reached Google yet.
    static let pendingMarkerSymbol = "icloud.and.arrow.up"
    static let pendingMarkerLabel = "Waiting to sync"

    /// What the strip is showing, which picks its symbol and tint.
    enum StripStyle: Equatable {
        case offline
        /// Queued while online, for the next try, or a sign-out waiting for
        /// requests in flight.
        case waiting
        case syncing(fractionCompleted: Double)
        case conflicts
    }

    static func stripStyle(
        progress: PendingEditSyncProgress?,
        isOffline: Bool,
        queuedCount: Int,
        conflictCount: Int,
        isSignOutWaiting: Bool = false
    ) -> StripStyle? {
        if let progress { return .syncing(fractionCompleted: progress.fractionCompleted) }
        if queuedCount > 0 { return isOffline ? .offline : .waiting }
        if isSignOutWaiting { return .waiting }
        if conflictCount > 0 { return .conflicts }
        return nil
    }

    struct ConflictAlert: Equatable {
        var messageText: String
        var informativeText: String
        /// Nil when the change cannot be sent anyway (a move or delete of a
        /// task Google no longer has).
        var keepMineTitle: String?
        var keepGooglesTitle: String
        var laterTitle: String
    }

    static func conflictAlert(for conflict: PendingEditConflict) -> ConflictAlert {
        let change = "Your change: \(conflict.changeDescription)."
        switch conflict.reason {
        case .changedElsewhere:
            var informative = change
            if let serverTask = conflict.serverTask {
                informative += "\nGoogle Tasks now has: “\(serverTask.title)”."
                let changes = changesElsewhere(for: conflict.edit, serverTask: serverTask)
                if !changes.isEmpty {
                    informative += "\nAlso changed there: \(changes.joined(separator: ", "))."
                }
            }
            return ConflictAlert(
                messageText: "“\(conflict.title)” was changed on another device",
                informativeText: informative,
                keepMineTitle: "Keep Mine",
                keepGooglesTitle: "Keep Google's",
                laterTitle: "Later"
            )
        case .deletedElsewhere:
            let canRecreate: Bool
            if case .update = conflict.edit.kind { canRecreate = true } else { canRecreate = false }
            return ConflictAlert(
                messageText: "“\(conflict.title)” was deleted on another device",
                informativeText: change + (canRecreate
                    ? "\nKeep Mine adds the task back with your change."
                    : "\nThe task no longer exists, so this change can't be saved."),
                keepMineTitle: canRecreate ? "Keep Mine" : nil,
                keepGooglesTitle: canRecreate ? "Keep Google's" : "Discard",
                laterTitle: "Later"
            )
        case let .failed(message):
            var informative = change + "\nGoogle Tasks said: \(message)"
            if case .createTask = conflict.edit.kind {
                informative += "\nIf its parent task or list is gone, Try Again adds it without the parent, or to your first list."
            }
            return ConflictAlert(
                messageText: "“\(conflict.title)” could not be saved",
                informativeText: informative,
                keepMineTitle: "Try Again",
                keepGooglesTitle: "Discard",
                laterTitle: "Later"
            )
        }
    }

    /// What Google's copy of a task has besides its title that the copy the
    /// change was made on did not.
    private static func changesElsewhere(for edit: PendingEdit, serverTask: TaskItem) -> [String] {
        guard let base = edit.serverBase else { return [] }
        var changes: [String] = []
        // The widget never has the notes and the deadline.
        let knowsAllFields = if case .complete = edit.kind { false } else { true }
        if knowsAllFields, (base.notes ?? "") != (serverTask.notes ?? "") { changes.append("notes") }
        if base.due != serverTask.due { changes.append("scheduled date") }
        if knowsAllFields, PendingEditQueue.changesDeadline(from: base, to: serverTask) { changes.append("deadline") }
        if base.isCompleted != serverTask.isCompleted {
            changes.append(serverTask.isCompleted ? "marked completed" : "marked not completed")
        }
        // Then only the subtasks can be why a delete was held back.
        if case .delete = edit.kind, changes.isEmpty, base.title == serverTask.title { changes.append("its subtasks") }
        return changes
    }

    /// Asked before another account's sign-in deletes unsent changes.
    static func otherAccountAlert(for edits: OtherAccountEdits) -> InAppAlert {
        let isOne = edits.count == 1
        let them = isOne ? "it" : "them"
        let made = isOne ? "It was made by" : "They were made by"
        let have = isOne ? "hasn't" : "haven't"
        return InAppAlert(
            icon: .warning,
            title: isOne ? "Delete 1 unsynced change?" : "Delete \(edits.count) unsynced changes?",
            message: "\(made) \(edits.ownerEmail ?? "another account") and \(have) reached Google Tasks yet. "
                + "Signing in as \(edits.currentEmail) deletes \(them) from \(deviceName). "
                + "Cancel signs out and keeps \(them) for \(edits.ownerEmail ?? "that account").",
            buttons: [.cancel, InAppAlert.Button(title: "Sign In Anyway", role: .destructive)]
        )
    }

    struct SignOutConfirmation: Equatable {
        var messageText: String
        var informativeText: String
        /// "Sync and Sign Out"; nil when nothing is queued (only conflicts).
        var syncFirstTitle: String?
        /// "Sign Out Anyway": discards the unsynced changes.
        var discardTitle: String
        var cancelTitle: String
    }

    static func signOutConfirmation(queuedCount: Int, conflictCount: Int, action: String) -> SignOutConfirmation {
        let total = queuedCount + conflictCount
        let isOne = total == 1
        let phrase = action == "Disconnect" ? "Disconnect" : "Sign out"
        let changes = isOne ? "1 unsynced change" : "\(total) unsynced changes"
        let them = isOne ? "it" : "them"
        let anyway = "\(action) Anyway"
        let informative: String
        let syncFirstTitle: String?
        if queuedCount > 0 {
            syncFirstTitle = "Sync and \(action)"
            informative = (isOne ? "It hasn't" : "They haven't")
                + " reached Google Tasks yet. \(syncFirstTitle ?? "") sends \(them) first; \(anyway) deletes \(them) from \(deviceName)."
        } else {
            syncFirstTitle = nil
            informative = (isOne ? "It conflicts" : "They conflict")
                + " with edits made elsewhere. Review \(them) first, or \(anyway) to delete \(them) from \(deviceName)."
        }
        return SignOutConfirmation(
            messageText: "\(phrase) and discard \(changes)?",
            informativeText: informative,
            syncFirstTitle: syncFirstTitle,
            discardTitle: anyway,
            cancelTitle: "Cancel"
        )
    }
}

/// What removing one account asks first.
enum AccountRemovalPresentation {
    static func message(unsyncedChangeCount count: Int) -> String {
        let base = "TaskMenu signs out of this account and revokes its access. "
            + "Its tasks stay in Google Tasks, and your other accounts are not affected."
        guard count > 0 else { return base }
        let changes = count == 1
            ? "1 change to it hasn’t reached Google Tasks yet and will be lost."
            : "\(count) changes to it haven’t reached Google Tasks yet and will be lost."
        return "\(changes) \(base)"
    }
}
