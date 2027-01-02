import UIKit

@MainActor
enum BackgroundTime {
    /// Leaving the app right after a change: iOS would suspend it before the
    /// request to Google, or the save of the lists, is done.
    static func finishRecentWork(for duration: Duration = .seconds(10)) {
        var id = UIBackgroundTaskIdentifier.invalid
        let end = {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
        id = UIApplication.shared.beginBackgroundTask { end() }
        Task {
            try? await Task.sleep(for: duration)
            end()
        }
    }
}
