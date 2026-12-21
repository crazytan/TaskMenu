import Foundation

/// A question drawn inside the popover, over the dimmed task UI. An `NSAlert`
/// or a sheet is a window of its own, which closes the transient popover.
struct InAppAlert: Equatable, Sendable {
    enum Icon: Equatable, Sendable {
        /// A red warning triangle, for something that can't be undone.
        case warning
        /// The icon of the app that opens `url`.
        case application(opening: URL)
    }

    struct Button: Equatable, Sendable {
        enum Role: Equatable, Sendable {
            /// Answered by Return and Escape too.
            case cancel
            /// Red; takes a deliberate press, never Return.
            case destructive
            /// Any other choice; also takes a deliberate press.
            case regular
        }

        let title: String
        let role: Role

        static let cancel = Button(title: "Cancel", role: .cancel)
    }

    let icon: Icon
    let title: String
    let message: String
    /// Side by side in this order.
    let buttons: [Button]
}

/// Asks one question at a time.
@MainActor
final class AlertService {
    typealias ID = Int

    private(set) var current: InAppAlert?
    var onChange: (() -> Void)?

    @discardableResult
    func present(
        _ alert: InAppAlert,
        onAnswer: @escaping @MainActor (InAppAlert.Button) -> Void
    ) -> ID? {
        nil
    }

    func answer(_ button: InAppAlert.Button) {}

    func cancel() {}

    func dismiss(_ id: ID) {}

    func dismissCurrent() {}
}
