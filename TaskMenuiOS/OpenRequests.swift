import Foundation
import Observation

/// What something outside the screens asks to open, until they do.
@MainActor
@Observable
final class OpenRequests {
    struct Target: Equatable {
        let selection: Selection
    }

    var target: Target?

    /// The target, once.
    func take() -> Target? {
        defer { target = nil }
        return target
    }

    /// A tapped widget.
    func open(_ url: URL) {
        guard case .list(let id) = TaskWidgetDeepLink.parse(url) else { return }
        target = Target(selection: .list(id))
    }
}
