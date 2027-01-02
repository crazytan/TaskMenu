import Foundation

/// How a saved view orders its root tasks.
enum SavedViewSort: String, Codable, Sendable, CaseIterable {
    case dueDate
    case title
    case list
    case byList
    case lastModified

    var displayName: String {
        switch self {
        case .lastModified: "Last modified"
        case .dueDate: "Scheduled"
        case .title: "Title"
        case .list: "List"
        case .byList: "By list"
        }
    }
}

/// The lists one account brings into a saved view.
struct SavedViewAccountMember: Codable, Sendable, Equatable {
    /// The Google account ID; nil for lists without an account (demo mode,
    /// or a sign-in from before accounts).
    var accountID: String?
    /// Every list of the account, including lists created later.
    var includesAllLists: Bool
    /// The chosen lists when `includesAllLists` is false.
    var listIDs: [String]
}

/// A view over several lists: which lists, which tasks and which order, never
/// task data. The app fills in four of them (`FixedView`). Others come from the
/// settings list (`SettingsSync`), where people write, change and delete them.
struct SavedView: Codable, Sendable, Equatable, Identifiable {
    let id: UUID
    var name: String
    var members: [SavedViewAccountMember]
    var searchText: String
    var showsCompleted: Bool
    var sort: SavedViewSort
    /// Where tasks added in the view go.
    var defaultListID: String?
    /// Reverse order, as in a list's sort menu.
    var isSortReversed = false
    /// Which tasks of its lists it shows.
    var show = SavedViewFilter.all
    /// Every list of every account, also of ones added later; `members` then
    /// says nothing.
    var includesEveryAccount = false
}

extension SavedView {
    private enum CodingKeys: String, CodingKey {
        case id, name, members, searchText, showsCompleted, sort, defaultListID, isSortReversed, show, includesEveryAccount
    }

    /// Views saved before Reverse order load unreversed.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        members = try container.decode([SavedViewAccountMember].self, forKey: .members)
        searchText = try container.decode(String.self, forKey: .searchText)
        showsCompleted = try container.decode(Bool.self, forKey: .showsCompleted)
        sort = try container.decode(SavedViewSort.self, forKey: .sort)
        defaultListID = try container.decodeIfPresent(String.self, forKey: .defaultListID)
        isSortReversed = try container.decodeIfPresent(Bool.self, forKey: .isSortReversed) ?? false
        show = try container.decodeIfPresent(SavedViewFilter.self, forKey: .show) ?? .all
        includesEveryAccount = try container.decodeIfPresent(Bool.self, forKey: .includesEveryAccount) ?? false
    }

    /// The last two only where they say something, so that a view without
    /// them is stored, compared and synced exactly as before they existed.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(members, forKey: .members)
        try container.encode(searchText, forKey: .searchText)
        try container.encode(showsCompleted, forKey: .showsCompleted)
        try container.encode(sort, forKey: .sort)
        try container.encodeIfPresent(defaultListID, forKey: .defaultListID)
        try container.encode(isSortReversed, forKey: .isSortReversed)
        if show != .all { try container.encode(show, forKey: .show) }
        if includesEveryAccount { try container.encode(true, forKey: .includesEveryAccount) }
    }
}

extension SavedView {
    /// The lists the view shows, in `taskLists` (picker) order. Lists without
    /// an account belong to a member whose `accountID` is nil.
    func lists(in taskLists: [TaskList]) -> [TaskList] {
        if includesEveryAccount { return taskLists }
        return taskLists.filter { list in
            members.contains { member in
                member.accountID == list.accountID && (member.includesAllLists || member.listIDs.contains(list.id))
            }
        }
    }
}

/// Root-task ordering in a saved view.
enum SavedViewSorting {
    static func sorted(
        _ tasks: [TaskItem],
        by sort: SavedViewSort,
        reversed: Bool = false,
        listIDByTaskID: [String: String],
        lists: [TaskList],
        calendar: Calendar = .current
    ) -> [TaskItem] {
        let listIndex = Dictionary(lists.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let listTitle = Dictionary(lists.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        // Read from text for every task, so only where the sort asks for it.
        let usesDue = sort == .dueDate || sort == .list
        let usesUpdated = sort == .lastModified
        // Google's order first, so every comparison can fall back on it.
        let keyed = tasksSortedByGooglePosition(tasks).enumerated().map { offset, task in
            let listID = listIDByTaskID[task.id] ?? ""
            return (
                offset: offset,
                task: task,
                list: listIndex[listID] ?? Int.max,
                listTitle: listTitle[listID] ?? "",
                due: usesDue ? task.dueDate(in: calendar) : nil,
                updated: usesUpdated ? task.updated.flatMap(DateFormatting.parseRFC3339) : nil
            )
        }
        typealias Entry = (offset: Int, task: TaskItem, list: Int, listTitle: String, due: Date?, updated: Date?)
        /// Dated first in the given direction; undated last either way.
        func byDate(_ left: Date?, _ right: Date?, newestFirst: Bool) -> Bool? {
            switch (left, right) {
            case let (leftDate?, rightDate?) where leftDate != rightDate:
                return newestFirst ? leftDate > rightDate : leftDate < rightDate
            case (_?, nil): return true
            case (nil, _?): return false
            default: return nil
            }
        }
        func byDue(_ left: Entry, _ right: Entry) -> Bool? {
            byDate(left.due, right.due, newestFirst: false)
        }
        func byText(_ left: String, _ right: String) -> Bool? {
            let order = left.localizedStandardCompare(right)
            guard order != .orderedSame else { return nil }
            return (order == .orderedAscending) != reversed
        }
        func byList(_ left: Entry, _ right: Entry) -> Bool? {
            left.list == right.list ? nil : left.list < right.list
        }
        return keyed.sorted { left, right in
            let decided: Bool?
            switch sort {
            case .dueDate:
                decided = byDate(left.due, right.due, newestFirst: reversed) ?? byList(left, right)
            case .lastModified:
                decided = byDate(left.updated, right.updated, newestFirst: !reversed) ?? byList(left, right)
            case .title:
                decided = byText(left.task.title, right.task.title) ?? byList(left, right)
            case .list:
                decided = byText(left.listTitle, right.listTitle) ?? byList(left, right) ?? byDue(left, right)
            case .byList:
                // Reversed: the whole view bottom to top, as My order does.
                let order = byList(left, right) ?? (left.offset < right.offset)
                return order != reversed
            }
            return decided ?? (left.offset < right.offset)
        }
        .map(\.task)
    }
}

enum SavedViewPresentation {
    /// The list a row in a view belongs to, with its account only when
    /// another account has a list of the same name.
    static func rowTag(for list: TaskList, among lists: [TaskList], accountName: String?) -> String {
        let isShared = lists.contains { $0.title == list.title && $0.accountID != list.accountID }
        guard isShared, let accountName else { return list.title }
        return "\(list.title) · \(accountName)"
    }
}
