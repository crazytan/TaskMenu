import Foundation

/// What the task side shows.
enum Selection: Hashable {
    case list(String)
    case view(UUID)

    /// How the last one on screen is kept until the next launch.
    var stored: String {
        switch self {
        case .list(let id): "list:" + id
        case .view(let id): "view:" + id.uuidString
        }
    }
}

/// A task found by the search on the first screen.
struct FoundTask: Identifiable {
    var task: TaskItem
    var list: TaskList
    /// Its list's title, with the account if another list has the same one.
    var listTag: String
    var id: String { list.id + "/" + task.id }
}

extension AppState {
    /// The tasks of every list whose title or notes have `text`, open ones
    /// first.
    func findTasks(_ text: String) -> [FoundTask] {
        let query = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return [] }
        let found = taskLists.flatMap { list in
            let tag = rowTag(for: list)
            return tasks(in: list.id).filter { taskMatchesQuery($0, query: query) }
                .map { FoundTask(task: $0, list: list, listTag: tag) }
        }
        return found.filter { !$0.task.isCompleted } + found.filter(\.task.isCompleted)
    }

    /// The title of `list`, with its account if another list has the same one.
    func rowTag(for list: TaskList) -> String {
        SavedViewPresentation.rowTag(
            for: list, among: taskLists, accountName: accounts.first { $0.id == list.accountID }?.displayName
        )
    }

    /// Nil until the lists are loaded, or when there are none.
    func selection(in pane: TaskListPane) -> Selection? {
        if let list = selectedList(in: pane) { return .list(list.id) }
        guard !taskLists.isEmpty else { return nil }
        return savedView(in: pane).map { .view($0.id) }
    }

    /// "My Tasks · Work" where there are several accounts.
    func titleWithAccount(of list: TaskList) -> String {
        guard hasSeveralAccounts, let account = accounts.first(where: { $0.id == list.accountID }) else {
            return list.title
        }
        return "\(list.title) · \(account.displayName)"
    }

    func show(_ selection: Selection, in pane: TaskListPane) async {
        pane.searchText = ""
        switch selection {
        case .list(let id): await selectList(id, in: pane)
        case .view(let id): await selectView(id, in: pane)
        }
    }

    /// With the tasks as last loaded.
    func showSaved(_ selection: Selection, in pane: TaskListPane) {
        pane.searchText = ""
        switch selection {
        case .list(let id): selectListWithoutRefresh(id, in: pane)
        case .view(let id): selectViewWithoutRefresh(id, in: pane)
        }
    }
}
