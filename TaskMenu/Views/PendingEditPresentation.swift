import Foundation

/// Wording for the offline edit queue, kept free of AppKit so it can be
/// tested.
enum PendingEditPresentation {
    /// The marker on a task row, or a list in the picker, whose change has
    /// not reached Google yet.
    static let pendingMarkerSymbol = "clock.arrow.circlepath"
    static let pendingMarkerLabel = "Waiting to sync"
}
