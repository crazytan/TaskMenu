import Foundation
import Observation

/// What something outside the screens asks to open, until they do.
@MainActor
@Observable
final class OpenRequests {
    struct Target: Equatable {
        let selection: Selection
        /// Nil opens just the list.
        var taskID: String?
    }

    var target: Target?

    /// The target, once. While a sheet is open it stays for later.
    func take(isHeld: Bool) -> Target? {
        guard !isHeld else { return nil }
        defer { target = nil }
        return target
    }

    /// A tapped reminder.
    func open(identifier: String) {
        guard let (listID, taskID) = DueDateNotificationService.target(ofIdentifier: identifier) else { return }
        target = Target(selection: .list(listID), taskID: taskID)
    }

    /// A tapped widget.
    func open(_ url: URL) {
        guard case .list(let id) = TaskWidgetDeepLink.parse(url) else { return }
        target = Target(selection: .list(id))
    }
}
