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
    private var onChange: (@MainActor (Bool) -> Void)?
    private var lastReported: Bool?
    /// Bumped by `start` and `stop`, so an update already on its way to the
    /// main actor from an earlier start is dropped.
    private var generation = 0

    init(source: any NetworkPathSource = NWPathNetworkSource()) {
        self.source = source
    }

    func start(onChange: @escaping @MainActor (_ isSatisfied: Bool) -> Void) {
        generation += 1
        let generation = generation
        self.onChange = onChange
        lastReported = nil
        source.start { [weak self] isSatisfied in
            Task { @MainActor in
                self?.report(isSatisfied, generation: generation)
            }
        }
    }

    func stop() {
        generation += 1
        onChange = nil
        source.cancel()
    }

    private func report(_ isSatisfied: Bool, generation: Int) {
        guard generation == self.generation, let onChange, isSatisfied != lastReported else { return }
        lastReported = isSatisfied
        onChange(isSatisfied)
    }
}

/// `NWPathMonitor` as a `NetworkPathSource`.
/// `@unchecked Sendable`: `NWPathMonitor` is thread-safe, and the monitor
/// is only replaced under `lock`.
final class NWPathNetworkSource: NetworkPathSource, @unchecked Sendable {
    private let lock = NSLock()
    private var monitor: NWPathMonitor?
    private let queue = DispatchQueue(label: "TaskMenu.NetworkPath")

    /// Only a satisfied path is usable; `requiresConnection` (e.g. a VPN on
    /// demand not yet up) is treated as offline until it connects.
    static func isUsable(_ status: NWPath.Status) -> Bool {
        status == .satisfied
    }

    func start(handler: @escaping @Sendable (_ isSatisfied: Bool) -> Void) {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            handler(Self.isUsable(path.status))
        }
        let previous = lock.withLock {
            defer { self.monitor = monitor }
            return self.monitor
        }
        previous?.cancel()
        monitor.start(queue: queue)
    }

    func cancel() {
        let monitor = lock.withLock {
            defer { self.monitor = nil }
            return self.monitor
        }
        monitor?.cancel()
    }
}
