import BackgroundTasks
import UIKit

/// Refreshes while the app is not on screen, so tasks added elsewhere get
/// their reminders. iOS picks the moment, from how often the app is used; it
/// never runs one after the user closed the app in the app switcher.
@MainActor
enum BackgroundRefresh {
    /// Listed in Info.plist (`BGTaskSchedulerPermittedIdentifiers`).
    nonisolated static let identifier = (Bundle.main.bundleIdentifier ?? "dev.crazytan.TaskMenu.iOS") + ".refresh"
    /// iOS waits at least this long, usually much longer.
    static let interval: TimeInterval = 30 * 60

    /// The switch in Settings; on until it is turned off.
    nonisolated static let isOnKey = "refreshesInBackground"
    static var isOn: Bool { UserDefaults.standard.object(forKey: isOnKey) as? Bool ?? true }

    /// Replaces the request made before, if any. Turned off it takes that back.
    static func schedule(for state: AppState) {
        guard isOn else { return BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier) }
        guard !state.isDemoMode else { return }
        // Before the first unlock after a restart the sign-in cannot be read.
        guard state.isSignedIn || !UIApplication.shared.isProtectedDataAvailable else { return }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: interval)
        // Fails where the user turned Background App Refresh off.
        try? BGTaskScheduler.shared.submit(request)
    }

    static func run(_ state: AppState) async {
        guard isOn else { return }
        schedule(for: state)
        // Ticked in a widget without a connection: sent with the rest.
        state.importWidgetCompletions()
        await untilCancelled { await state.refreshInBackground() }
    }

    /// iOS cancels the task when its time is up and stops an app that has not
    /// returned soon after, so this does not wait for `work` to notice.
    static func untilCancelled(_ work: @escaping @MainActor () async -> Void) async {
        let (finished, signal) = AsyncStream.makeStream(of: Never.self)
        let task = Task {
            await work()
            signal.finish()
        }
        for await _ in finished {}
        task.cancel()
    }
}
