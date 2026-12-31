import AppKit
import UserNotifications

/// Shows the menu bar popover and opens a task in it.
@MainActor
protocol ReminderTaskPresenting: AnyObject {
    func presentForReminder()
    /// The task's list, then the task in its editor. Only the list when the
    /// task is gone.
    func openTask(_ taskID: String, inList listID: String) async
}

/// What a click on a due-date reminder does.
@MainActor
enum ReminderClickRouter {
    static func route(
        identifier: String,
        activate: () -> Void,
        appState: any DeepLinkAppStateRouting,
        presenter: any ReminderTaskPresenting
    ) async {
        guard let target = DueDateNotificationService.target(ofIdentifier: identifier) else { return }
        activate()
        if appState.isSignedIn, appState.taskLists.isEmpty {
            // The click launched the app.
            await appState.bootstrapSignedInState()
        }
        presenter.presentForReminder()
        guard appState.isSignedIn, appState.taskLists.contains(where: { $0.id == target.listID }) else { return }
        await presenter.openTask(target.taskID, inList: target.listID)
    }
}

/// Hands clicked reminders on. It says nothing about reminders that come
/// while TaskMenu is in front, which macOS then handles as without it.
final class ReminderClickDelegate: NSObject, UNUserNotificationCenterDelegate {
    private let onClick: @MainActor (_ identifier: String) -> Void

    init(onClick: @escaping @MainActor (_ identifier: String) -> Void) {
        self.onClick = onClick
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            let identifier = response.notification.request.identifier
            Task { @MainActor [onClick] in onClick(identifier) }
        }
        completionHandler()
    }
}
