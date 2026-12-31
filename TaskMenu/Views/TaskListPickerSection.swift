import Foundation

/// The list picker's rows: a flat list with one account, and each account's
/// lists under its email with several.
struct TaskListPickerSection {
    /// The account's email, shortened; nil with a single account.
    var title: String?
    /// The whole email.
    var toolTip: String?
    var lists: [TaskList]

    /// The lists, the first with the header to show above it.
    var rows: [(list: TaskList, header: String?, headerToolTip: String?)] {
        lists.enumerated().map { ($0.element, $0.offset == 0 ? title : nil, toolTip) }
    }

    /// `taskLists` are grouped by account already, in the accounts' order.
    static func sections(taskLists: [TaskList], accounts: [SignedInAccount]) -> [TaskListPickerSection] {
        guard accounts.count > 1 else { return [TaskListPickerSection(title: nil, lists: taskLists)] }
        var sections: [TaskListPickerSection] = []
        var lastAccountID: String?
        for list in taskLists {
            if !sections.isEmpty, list.accountID == lastAccountID {
                sections[sections.count - 1].lists.append(list)
            } else {
                let account = accounts.first { $0.id == list.accountID }
                sections.append(TaskListPickerSection(
                    title: account?.shortName ?? "Google Account",
                    toolTip: account?.email,
                    lists: [list]
                ))
            }
            lastAccountID = list.accountID
        }
        return sections
    }

    /// "New List…", or one for each account that can take a list.
    static func newListItems(accounts: [SignedInAccount]) -> [(title: String, accountID: String?, toolTip: String?)] {
        guard accounts.count > 1 else { return [("New List…", nil, nil)] }
        return accounts.filter { !$0.needsSignIn }.map { ("New List in \($0.shortName)…", $0.id, $0.email) }
    }

    /// What the empty New List field says: with several accounts, whose list
    /// it will be.
    static func newListPlaceholder(accountID: String?, accounts: [SignedInAccount]) -> String {
        guard accounts.count > 1, let account = accounts.first(where: { $0.id == accountID }) else { return "List name" }
        // The field is narrow beside the header's buttons.
        return "List in \(account.displayName.shortenedInTheMiddle(to: 16))"
    }
}
