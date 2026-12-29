import Foundation

/// The list picker's rows: a flat list with one account, and each account's
/// lists under its email with several.
struct TaskListPickerSection {
    /// The account's email; nil with a single account.
    var title: String?
    var lists: [TaskList]

    /// The lists, the first with the header to show above it.
    var rows: [(list: TaskList, header: String?)] {
        lists.enumerated().map { ($0.element, $0.offset == 0 ? title : nil) }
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
                    title: account?.displayName ?? "Google Account",
                    lists: [list]
                ))
            }
            lastAccountID = list.accountID
        }
        return sections
    }

    /// "New List…", or one for each account that can take a list.
    static func newListItems(accounts: [SignedInAccount]) -> [(title: String, accountID: String?)] {
        guard accounts.count > 1 else { return [("New List…", nil)] }
        return accounts.filter { !$0.needsSignIn }.map { ("New List in \($0.displayName)…", $0.id) }
    }
}
