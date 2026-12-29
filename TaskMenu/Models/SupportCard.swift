import Foundation
import Observation

/// Decides when the task list shows its one thank-you card, which asks for a
/// tip once and never again.
///
/// It counts completed tasks and remembers the first day of use in this Mac's
/// preferences only; nothing is sent anywhere. Both start with the first
/// version that has the card, so an update doesn't show it to everyone at once.
@MainActor
@Observable
final class SupportCard {
    static let requiredCompletions = 50
    static let requiredDays = 14

    /// Whether the card is on screen. It only turns true as the popover opens,
    /// so the list never moves under someone who is using it.
    private(set) var isShown = false

    @ObservationIgnored private let userDefaults: UserDefaults

    init(userDefaults: UserDefaults) {
        self.userDefaults = userDefaults
    }

    private var isAnswered: Bool {
        userDefaults.bool(forKey: Constants.UserDefaults.supportCardAnsweredKey)
    }

    private var completions: Int {
        userDefaults.integer(forKey: Constants.UserDefaults.supportCardCompletionsKey)
    }

    private var firstUse: Date? {
        userDefaults.object(forKey: Constants.UserDefaults.supportCardFirstUseKey) as? Date
    }

    /// The popover opened on a signed-in account's tasks.
    func popoverOpened(at now: Date) {
        guard !isAnswered else { return }
        guard let firstUse else {
            userDefaults.set(now, forKey: Constants.UserDefaults.supportCardFirstUseKey)
            return
        }
        isShown = completions >= Self.requiredCompletions
            && now.timeIntervalSince(firstUse) >= Double(Self.requiredDays) * 24 * 60 * 60
    }

    /// A task was checked off, or that was undone.
    func taskToggled(isCompleted: Bool) {
        guard !isAnswered else { return }
        userDefaults.set(
            max(0, completions + (isCompleted ? 1 : -1)),
            forKey: Constants.UserDefaults.supportCardCompletionsKey
        )
    }

    /// The card was answered either way, or a tip was left from elsewhere.
    /// The counts have no use after that.
    func answer() {
        userDefaults.set(true, forKey: Constants.UserDefaults.supportCardAnsweredKey)
        userDefaults.removeObject(forKey: Constants.UserDefaults.supportCardCompletionsKey)
        userDefaults.removeObject(forKey: Constants.UserDefaults.supportCardFirstUseKey)
        isShown = false
    }
}
