import UserNotifications

/// What iOS asks about reminders: how to show one while the app is open, and
/// what a tap does.
///
/// The completion handlers are called on the main thread, where UIKit wants
/// them; the `async` versions of these methods may not do that.
final class ReminderDelegate: NSObject, UNUserNotificationCenterDelegate {
    private let openRequests: OpenRequests

    init(openRequests: OpenRequests) { self.openRequests = openRequests }

    /// The 9 AM reminder shows as usual. One that comes at once, for a task
    /// just made due today or just loaded, only goes to Notification Center:
    /// the task is already on screen.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler(
            notification.request.trigger is UNCalendarNotificationTrigger ? [.banner, .list, .sound] : [.list]
        )
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            let identifier = response.notification.request.identifier
            Task { @MainActor [openRequests] in openRequests.open(identifier: identifier) }
        }
        completionHandler()
    }
}
