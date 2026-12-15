import Foundation

/// Tells `AppState` when the Mac gains or loses a usable network path, so
/// queued offline edits replay as soon as the connection returns. A usable
/// path does not prove Google is reachable: a failed request still counts
/// as offline.
@MainActor
protocol NetworkPathMonitoring: AnyObject {
    /// Starts reporting; `onChange` runs on the main actor with whether the
    /// path is usable, first with the current state.
    func start(onChange: @escaping @MainActor (_ isSatisfied: Bool) -> Void)
    func stop()
}
