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

    /// The target, once.
    func take() -> Target? {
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
        switch TaskWidgetDeepLink.parse(url) {
        case .list(let id): target = Target(selection: .list(id))
        case .view(let view): target = Target(selection: .view(view.id))
        case nil: break
        }
    }
}
