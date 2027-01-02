import Foundation

/// The list picker's rows: a flat list with one account, and each account's
/// lists under its icon and name with several.
struct TaskListPickerSection {
    /// The account's short name, else its email, shortened; nil with a
    /// single account.
    var title: String?
    /// Whose icon the header has, and whose whole email as its tooltip.
    var account: SignedInAccount?
    var lists: [TaskList]

    /// The lists, the first with the header to show above it.
    var rows: [(list: TaskList, header: String?, account: SignedInAccount?)] {
        lists.enumerated().map { ($0.element, $0.offset == 0 ? title : nil, account) }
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
                    title: account?.menuTitle ?? "Google Account",
                    account: account,
                    lists: [list]
                ))
            }
            lastAccountID = list.accountID
        }
        return sections
    }

    /// "New List…", or one for each account that can take a list.
    static func newListItems(accounts: [SignedInAccount]) -> [(title: String, account: SignedInAccount?)] {
        guard accounts.count > 1 else { return [("New List…", nil)] }
        return accounts.filter { !$0.needsSignIn }.map { ("New List in \($0.menuTitle)…", $0) }
    }

    /// What the empty New List field says: with several accounts, whose list
    /// it will be.
    static func newListPlaceholder(accountID: String?, accounts: [SignedInAccount]) -> String {
        guard accounts.count > 1, let account = accounts.first(where: { $0.id == accountID }) else { return "List name" }
        // The field is narrow beside the header's buttons.
        return "List in \(account.displayName.shortenedInTheMiddle(to: 16))"
    }
}
