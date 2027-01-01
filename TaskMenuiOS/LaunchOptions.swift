import Foundation

/// The launch switches of the testing mode, named like the Mac app's. Every
/// one of them needs `--testing-window`; a normal launch ignores them.
struct LaunchOptions: Equatable {
    var isTesting = false
    /// `--signed-out`: the sign-in screen.
    var isSignedOut = false
    /// `--demo`: straight into demo mode.
    var isDemo = false
    /// `--offline`: every Google call fails like a lost connection, and the
    /// app opens on tasks saved 25 minutes ago.
    var isOffline = false
    /// `--conflict`: a change that clashes with one made on another device.
    var hasConflict = false
    /// `--reminders`: real notifications for the made-up tasks.
    var hasReminders = false
    /// `--widget-offline`: only the widget cannot reach Google, so a task
    /// ticked there waits for the app.
    var isWidgetOffline = false
    /// `--accounts 2`: a second fake account, `work@example.com`.
    var hasTwoAccounts = false
    /// `--expired-account`: Google refuses the second account's sign-in.
    var isSecondAccountExpired = false
    /// `--settings`: opens Settings.
    var opensSettings = false
    /// `--list <id>`: opens that seeded list once the lists have loaded.
    var listID: String?
    /// `--side-by-side`: two lists on iPad.
    var showsTwoLists = false
    /// `--secondary-list <id>`: the list on the right.
    var secondListID: String?
    /// `--task <id>`: opens the details of that task of the list.
    var taskID: String?
    /// `--view <name>`: opens a view: today, scheduled, all or completed.
    var view: FixedView?

    static let unitTestHost = LaunchOptions(isTesting: true, isSignedOut: true)
}

extension LaunchOptions {
    init(arguments: [String]) {
        guard arguments.contains("--testing-window") else { return }
        func value(of flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        isTesting = true
        isSignedOut = arguments.contains("--signed-out")
        isDemo = arguments.contains("--demo")
        isOffline = arguments.contains("--offline")
        hasConflict = arguments.contains("--conflict")
        hasReminders = arguments.contains("--reminders")
        isWidgetOffline = arguments.contains("--widget-offline")
        isSecondAccountExpired = arguments.contains("--expired-account")
        hasTwoAccounts = isSecondAccountExpired || value(of: "--accounts") == "2"
        opensSettings = arguments.contains("--settings")
        listID = value(of: "--list")
        showsTwoLists = arguments.contains("--side-by-side")
        secondListID = value(of: "--secondary-list")
        taskID = value(of: "--task")
        view = value(of: "--view").flatMap { name in FixedView.allCases.first { $0.name.lowercased() == name } }
    }
}
