import Foundation
import Network

/// Asks the system, before a request, whether there is a network at all.
/// The extension lives on between taps, so its session may still hold a
/// connection opened before Wi-Fi went off. A request sent over that one
/// fails only after about 7 seconds instead of at once.
enum TaskWidgetNetworkCheck {
    /// Only a path the system calls unsatisfied is offline: with one it could
    /// still bring up (a VPN on demand), the request goes ahead. So does it
    /// when the system has not answered in `patience`.
    static func isOffline(patience: DispatchTimeInterval = .milliseconds(300)) async -> Bool {
        let monitor = NWPathMonitor()
        defer { monitor.cancel() }
        let queue = DispatchQueue(label: "TaskMenu.WidgetNetworkCheck")
        return await withCheckedContinuation { continuation in
            let answer = Answer(continuation)
            monitor.pathUpdateHandler = { path in
                answer.give(isOffline(path.status))
            }
            monitor.start(queue: queue)
            queue.asyncAfter(deadline: .now() + patience) { answer.give(false) }
        }
    }

    static func isOffline(_ status: NWPath.Status) -> Bool {
        status == .unsatisfied
    }

    /// Resumes once, with the first answer.
    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Bool, Never>?

        init(_ continuation: CheckedContinuation<Bool, Never>) {
            self.continuation = continuation
        }

        func give(_ isOffline: Bool) {
            let waiting = lock.withLock {
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(returning: isOffline)
        }
    }
}
