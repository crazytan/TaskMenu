import Foundation

/// Wording and choices for the offline edit queue's UI: the strip under the
/// list, the conflict review alerts, and the sign-out confirmation. Kept
/// free of AppKit so it can be tested.
enum PendingEditPresentation {
    /// The marker on a task row, or a list in the picker, whose change has
    /// not reached Google yet.
    static let pendingMarkerSymbol = "clock.arrow.circlepath"
    static let pendingMarkerLabel = "Waiting to sync"

    /// What the strip is showing, which picks its symbol and tint.
    enum StripStyle: Equatable {
        case offline
        case syncing(fractionCompleted: Double)
        case conflicts
    }

    static func stripStyle(
        progress: PendingEditSyncProgress?,
        queuedCount: Int,
        conflictCount: Int
    ) -> StripStyle? {
        nil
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
        ConflictAlert(messageText: "", informativeText: "", keepMineTitle: nil, keepGooglesTitle: "", laterTitle: "")
    }

    struct SignOutConfirmation: Equatable {
        var messageText: String
        var informativeText: String
        var confirmTitle: String
        var cancelTitle: String
    }

    /// `action` is the confirming button's title: "Sign Out" or "Disconnect".
    static func signOutConfirmation(unsyncedChangeCount: Int, action: String) -> SignOutConfirmation {
        SignOutConfirmation(messageText: "", informativeText: "", confirmTitle: "", cancelTitle: "")
    }
}
