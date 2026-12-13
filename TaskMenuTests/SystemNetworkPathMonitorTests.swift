import XCTest
@testable import TaskMenu

/// The adapter between a network path source and `AppState`: updates reach
/// the main actor, repeats are dropped, and nothing arrives after `stop()`.
@MainActor
final class SystemNetworkPathMonitorTests: XCTestCase {
    private final class FakePathSource: NetworkPathSource, @unchecked Sendable {
        private let lock = NSLock()
        private var handler: (@Sendable (Bool) -> Void)?
        private(set) var startCount = 0
        private(set) var cancelCount = 0

        func start(handler: @escaping @Sendable (Bool) -> Void) {
            lock.withLock {
                self.handler = handler
                startCount += 1
            }
        }

        func cancel() {
            lock.withLock { cancelCount += 1 }
        }

        /// Reports a path from a background queue, as `NWPathMonitor` does.
        func send(_ isSatisfied: Bool) async {
            let handler = lock.withLock { self.handler }
            await withCheckedContinuation { continuation in
                DispatchQueue.global().async {
                    handler?(isSatisfied)
                    continuation.resume()
                }
            }
        }
    }

    private func settle() async {
        for _ in 0..<5 { await Task.yield() }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }

    func testStartStartsTheSourceAndForwardsUpdatesOnTheMainActor() async {
        let source = FakePathSource()
        let monitor = SystemNetworkPathMonitor(source: source)
        var received: [Bool] = []

        monitor.start { isSatisfied in
            MainActor.assertIsolated()
            received.append(isSatisfied)
        }
        await source.send(true)
        await settle()
        await source.send(false)
        await settle()

        XCTAssertEqual(source.startCount, 1)
        XCTAssertEqual(received, [true, false])
    }

    func testRepeatedStatesAreDropped() async {
        let source = FakePathSource()
        let monitor = SystemNetworkPathMonitor(source: source)
        var received: [Bool] = []
        monitor.start { received.append($0) }

        for state in [false, false, true, true, true, false] {
            await source.send(state)
            await settle()
        }

        XCTAssertEqual(received, [false, true, false])
    }

    func testNothingArrivesAfterStop() async {
        let source = FakePathSource()
        let monitor = SystemNetworkPathMonitor(source: source)
        var received: [Bool] = []
        monitor.start { received.append($0) }
        await source.send(true)
        await settle()

        monitor.stop()
        await source.send(false)
        await settle()

        XCTAssertEqual(received, [true])
        XCTAssertEqual(source.cancelCount, 1)
    }

    func testStatusMapping() {
        XCTAssertTrue(NWPathNetworkSource.isUsable(.satisfied))
        XCTAssertFalse(NWPathNetworkSource.isUsable(.unsatisfied))
        XCTAssertFalse(NWPathNetworkSource.isUsable(.requiresConnection))
    }
}
