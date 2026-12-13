import Foundation
import Network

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

/// Where path updates come from: `NWPathMonitor` in the app, a fake in tests.
/// `handler` may run on any queue.
protocol NetworkPathSource: AnyObject, Sendable {
    func start(handler: @escaping @Sendable (_ isSatisfied: Bool) -> Void)
    func cancel()
}

/// The app's `NetworkPathMonitoring`: forwards a path source's updates to
/// the main actor, drops repeats, and stops forwarding once stopped.
@MainActor
final class SystemNetworkPathMonitor: NetworkPathMonitoring {
    private let source: any NetworkPathSource

    init(source: any NetworkPathSource) {
        self.source = source
    }

    func start(onChange: @escaping @MainActor (_ isSatisfied: Bool) -> Void) {}

    func stop() {}
}

/// `NWPathMonitor` as a `NetworkPathSource`.
final class NWPathNetworkSource: NetworkPathSource, @unchecked Sendable {
    static func isUsable(_ status: NWPath.Status) -> Bool { false }

    func start(handler: @escaping @Sendable (_ isSatisfied: Bool) -> Void) {}

    func cancel() {}
}
