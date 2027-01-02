import Foundation

/// A question drawn inside the popover, over the dimmed task UI. An `NSAlert`
/// or a sheet is a window of its own, which closes the transient popover.
struct InAppAlert: Equatable, Sendable {
    enum Icon: Equatable, Sendable {
        /// A red warning triangle, for something that can't be undone.
        case warning
        /// The two arrows of the settings sync, for a choice that is safe.
        case sync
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
    /// In this order: side by side, or below each other when more than two.
    let buttons: [Button]

    /// Asked before anything typed is dropped. Return and Escape keep it.
    static func discard(title: String, message: String) -> InAppAlert {
        InAppAlert(
            icon: .warning,
            title: title,
            message: message,
            buttons: [Button(title: "Keep Editing", role: .cancel), Button(title: "Discard", role: .destructive)]
        )
    }

    static let discardNewTask = discard(title: "Discard this new task?", message: "It has not been added yet.")
    static let discardSubtask = discard(title: "Discard this subtask?", message: "It has not been added yet.")
    static let discardListName = discard(title: "Discard this name?", message: "It has not been saved yet.")
}

/// Asks one question at a time and hands back the answer. Holds no views:
/// `TaskPopoverViewController` draws `current` as a card (`AlertOverlayView`)
/// and sends the pressed button to `answer(_:)`.
@MainActor
final class AlertService {
    typealias ID = Int
    /// How a view asks before it drops something typed.
    typealias ConfirmDiscard = @MainActor (InAppAlert, @escaping @MainActor () -> Void) -> Void

    /// The question showing, if any.
    private(set) var current: InAppAlert?
    /// Called right after `current` changes, before an answer's callback, so
    /// the card is gone by the time the callback moves focus or asks again.
    var onChange: (() -> Void)?

    private var currentID: ID = 0
    private var onAnswer: (@MainActor (InAppAlert.Button) -> Void)?

    /// Shows `alert` and calls `onAnswer` once with the button pressed.
    /// Returns an ID for `dismiss(_:)`, or nil, without asking, while another
    /// question waits: one being read is never replaced.
    @discardableResult
    func present(
        _ alert: InAppAlert,
        onAnswer: @escaping @MainActor (InAppAlert.Button) -> Void
    ) -> ID? {
        guard current == nil else { return nil }
        currentID += 1
        self.onAnswer = onAnswer
        current = alert
        onChange?()
        return currentID
    }

    /// Asks `question`, and calls `discard` only if that is the answer.
    func confirmDiscard(_ question: InAppAlert, discard: @escaping @MainActor () -> Void) {
        present(question) { button in
            if button.role == .destructive { discard() }
        }
    }

    /// Takes the question down and reports `button`; does nothing when none
    /// is showing, so a double click answers once.
    func answer(_ button: InAppAlert.Button) {
        guard current != nil else { return }
        let onAnswer = onAnswer
        clear()
        onAnswer?(button)
    }

    /// Return and Escape.
    func cancel() {
        answer(current?.buttons.first { $0.role == .cancel } ?? .cancel)
    }

    /// Takes down question `id`, if it is still the one showing, unanswered.
    func dismiss(_ id: ID) {
        guard id == currentID else { return }
        dismissCurrent()
    }

    /// Takes down whatever is showing, unanswered.
    func dismissCurrent() {
        guard current != nil else { return }
        clear()
    }

    private func clear() {
        current = nil
        onAnswer = nil
        onChange?()
    }
}
