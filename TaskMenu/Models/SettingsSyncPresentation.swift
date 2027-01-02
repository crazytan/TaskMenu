import Foundation

/// The settings sync in words, for Settings and the popover’s questions.
@MainActor
enum SettingsSyncPresentation {
    static let deleteQuestion = "Delete the synced settings from Google Tasks?"
    static let deleteExplanation = """
        This deletes the \u{201C}\(SettingsSync.listTitle)\u{201D} list and turns the sync off on all your devices. \
        Each device keeps the settings it has.
        """

    /// The one-time question on a new device.
    struct Offer: Equatable {
        let title = "Keep your settings the same on all your devices?"
        let message: String
        let acceptTitle = "Sync Settings"
        let declineTitle = "Not Now"

        var alert: InAppAlert {
            InAppAlert(icon: .sync, title: title, message: message, buttons: [
                .init(title: declineTitle, role: .cancel), .init(title: acceptTitle, role: .regular)
            ])
        }
    }

    /// Nil when there is nothing to ask.
    static func offer(in state: AppState) -> Offer? {
        let accountIDs = state.settingsSync.offeredAccountIDs
        guard let account = state.accounts.first(where: { $0.id == accountIDs.first }) else { return nil }
        let place = accountIDs.count > 1 ? "\(account.displayName)\u{2019}s Google Tasks" : "your Google Tasks"
        return Offer(message: """
            TaskMenu can share your settings through a list named \
            \u{201C}\(SettingsSync.listTitle)\u{201D} in \(place). TaskMenu hides that list; Google\u{2019}s own \
            apps show it. You can change this in Settings.
            """)
    }

    /// Which of two views with one name to keep.
    struct ClashQuestion: Equatable {
        let title: String
        let message: String
        let laterTitle = "Later"

        func buttonTitle(_ choice: SettingsSyncViewClash.Choice) -> String {
            switch choice {
            case .thisDevices: "Keep This Device\u{2019}s"
            case .synced: "Keep the Synced One"
            case .both: "Keep Both"
            }
        }

        var alert: InAppAlert {
            let choices = SettingsSyncViewClash.Choice.allCases.map { InAppAlert.Button(title: buttonTitle($0), role: .regular) }
            return InAppAlert(
                icon: .sync, title: title, message: message, buttons: choices + [.init(title: laterTitle, role: .cancel)]
            )
        }
    }

    static func question(about clash: SettingsSyncViewClash, in state: AppState) -> ClashQuestion {
        let views = [clash.mine, clash.synced].map(SettingsText.view(from:))
        let descriptions = views.map { $0.map { describe($0, in: state) } ?? "" }
        let isSame = views[0].map(content) == views[1].map(content)
        let comparison = isSame
            ? "Both show the same: \(descriptions[0])."
            : "This device\u{2019}s: \(descriptions[0]).\nThe synced one: \(descriptions[1])."
        return ClashQuestion(
            title: "Two views are named \u{201C}\(clash.name)\u{201D}",
            message: """
                \(comparison)

                The one you don\u{2019}t keep is deleted on all your devices. If you keep both, this device\u{2019}s \
                is renamed \u{201C}\(state.settingsSync.freeName(for: clash))\u{201D}. Nothing changes until you choose.
                """
        )
    }

    /// Views that wait for a choice, for Settings; nil without any.
    static func clashes(of sync: SettingsSync) -> String? {
        guard !sync.viewClashes.isEmpty else { return nil }
        let names = sync.viewClashes.map { "\u{201C}\($0.name)\u{201D}" }.formatted(.list(type: .and))
        return "Not synced until you choose, because a synced view has the same name: \(names)."
    }

    /// Such as "3 lists in 2 accounts, sorted by scheduled date".
    private static func describe(_ view: SavedView, in state: AppState) -> String {
        let accounts = view.includesEveryAccount ? state.accounts.count : view.members.count
        let known = Set(state.accounts.map(\.id))
        let missing = view.includesEveryAccount ? 0 : view.members.filter { $0.accountID.map { !known.contains($0) } ?? false }.count
        let lists = view.includesEveryAccount ? state.ordinaryLists.count : view.members.reduce(0) { total, member in
            total + (member.includesAllLists
                ? state.ordinaryLists.filter { $0.accountID == member.accountID }.count
                : member.listIDs.count)
        }
        var parts = [count(lists, "list") + (accounts > 1 ? " in \(count(accounts, "account"))" : "")]
        if missing > 0 { parts.append("\(count(missing, "account")) not signed in here") }
        let sort = switch view.sort {
        case .byList: "list"
        case .dueDate: "scheduled date"
        default: view.sort.displayName.lowercased()
        }
        parts.append("sorted by \(sort)"
            + (view.isSortReversed ? " in reverse" : ""))
        switch view.show {
        case .all: break
        case .dueToday: parts.append("only tasks due today")
        case .scheduled: parts.append("only scheduled tasks")
        case .open: parts.append("only open tasks")
        case .completed: parts.append("only completed tasks")
        }
        if view.showsCompleted, view.show == .all { parts.append("with completed tasks") }
        if !view.searchText.isEmpty { parts.append("filtered by \u{201C}\(view.searchText)\u{201D}") }
        return parts.joined(separator: ", ")
    }

    private static func count(_ number: Int, _ noun: String) -> String { "\(number) \(noun)\(number == 1 ? "" : "s")" }

    /// A view without what tells two apart: its ID, and the order of its lists.
    private static func content(_ view: SavedView) -> SavedView {
        var copy = SavedView(
            id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)), name: "", members: view.members, searchText: view.searchText,
            showsCompleted: view.showsCompleted, sort: view.sort, defaultListID: view.defaultListID
        )
        copy.isSortReversed = view.isSortReversed
        copy.show = view.show
        copy.includesEveryAccount = view.includesEveryAccount
        for index in copy.members.indices { copy.members[index].listIDs.sort() }
        copy.members.sort { ($0.accountID ?? "") < ($1.accountID ?? "") }
        return copy
    }

    static func status(of sync: SettingsSync) -> String {
        guard let record = sync.record else {
            return sync.note ?? """
                Keeps your settings the same on every device where this is on. They are kept in a \
                list named \u{201C}\(SettingsSync.listTitle)\u{201D} in your Google Tasks, which TaskMenu \
                hides and Google\u{2019}s own apps show. Sign-ins are not included.
                """
        }
        switch sync.problem {
        case .waitingForConnection: return "Waiting for a connection. Changes are kept until then."
        case .accountUnavailable: return "Waiting: the account that holds the settings needs to sign in here."
        case .failed(let reason): return "\(reason) TaskMenu will try again."
        case nil: break
        }
        guard let date = record.lastSync else { return "Syncing…" }
        return "Last synced \(date.formatted(date: .abbreviated, time: .shortened)). "
            + "To share them with another device, turn this on there with the same account."
    }

    /// What needs attention: a list that couldn't be deleted, else lines
    /// that couldn't be read.
    static func mistakes(of sync: SettingsSync) -> String? {
        if let error = sync.deleteError { return error }
        guard sync.isOn, !sync.mistakes.isEmpty else { return nil }
        let shown = sync.mistakes.prefix(5).joined(separator: "\n")
        let rest = sync.mistakes.count > 5 ? "\nand \(sync.mistakes.count - 5) more" : ""
        return "Not understood in \u{201C}\(SettingsSync.listTitle)\u{201D}, and left as it is:\n" + shown + rest
    }

    static func canDeleteList(of accountID: String, in sync: SettingsSync) -> Bool {
        sync.foundLists[accountID]?.isEmpty == false
    }

    // MARK: Showing the list

    static let showListTitle = "Show settings list"

    /// Under the switch.
    static func showListNote(of sync: SettingsSync) -> String {
        let title = "\u{201C}\(SettingsSync.listTitle)\u{201D}"
        guard sync.foundLists.values.contains(where: { !$0.isEmpty }) else {
            return "No account has a \(title) list yet. It appears once Settings Sync is on."
        }
        return "Adds \(title) to the list picker, on this device only. Editing its tasks changes the settings on all your devices."
    }
}
