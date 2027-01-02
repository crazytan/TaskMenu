import Foundation

/// What a widget shows: one list, or one of the views every account's tasks
/// are in.
enum TaskWidgetSource: Sendable, Equatable {
    case list(String)
    case view(FixedView)

    private static let listPrefix = "list:"
    /// The widget's settings hide the sort options for identifiers that start
    /// with this: a view has its own order.
    static let viewPrefix = "view:"

    /// Not Completed: the widget has open tasks only.
    static let views: [FixedView] = [.today, .scheduled, .all]

    init?(identifier: String) {
        if identifier.hasPrefix(Self.listPrefix), identifier.count > Self.listPrefix.count {
            self = .list(String(identifier.dropFirst(Self.listPrefix.count)))
        } else if identifier.hasPrefix(Self.viewPrefix),
                  let view = UUID(uuidString: String(identifier.dropFirst(Self.viewPrefix.count))).flatMap(FixedView.init(id:)),
                  Self.views.contains(view) {
            self = .view(view)
        } else {
            return nil
        }
    }

    /// In front of the identifier of a list nobody picked. macOS fills in an
    /// empty "Show" before the widget can look at the older setting, so the
    /// default has to be told from a choice.
    static let defaultPrefix = "default:"

    /// What a widget shows: what was picked in "Show", else the list it had
    /// before "Show" existed, else the default.
    static func resolve(show: String?, olderList: String?) -> TaskWidgetSource? {
        if let picked = show.flatMap(TaskWidgetSource.init(identifier:)) { return picked }
        if let olderList { return .list(olderList) }
        guard let show, show.hasPrefix(defaultPrefix) else { return nil }
        return TaskWidgetSource(identifier: String(show.dropFirst(defaultPrefix.count)))
    }

    /// "list:<Google list id>" or "view:<`FixedView.id`>".
    var identifier: String {
        switch self {
        case .list(let id): Self.listPrefix + id
        case .view(let view): Self.viewPrefix + view.id.uuidString
        }
    }
}

/// One item of the "Show" menu in the widget's settings.
struct TaskWidgetSourceCatalogEntry: Sendable, Equatable, Identifiable {
    enum Section: Sendable, Equatable {
        case views
        /// An account's lists; nil until the only account is identified.
        case account(String?)
    }

    /// A `TaskWidgetSource.identifier`.
    let id: String
    let title: String
    let section: Section

    init(_ view: FixedView) {
        id = TaskWidgetSource.view(view).identifier
        title = view.name
        section = .views
    }

    init(_ list: TaskWidgetListSnapshot, accounts: TaskWidgetAccounts, isDefault: Bool = false) {
        id = (isDefault ? TaskWidgetSource.defaultPrefix : "") + TaskWidgetSource.list(list.id).identifier
        title = list.title
        section = .account(accounts.id(of: list))
    }

    /// A picked list whose account may have to sign in again.
    init(signedOutListID listID: String) {
        id = TaskWidgetSource.list(listID).identifier
        title = TaskWidgetAccounts.signedOutListTitle
        section = .account(nil)
    }
}

/// The "Show" menu: the views, then each account's lists in TaskMenu's order.
/// Read from the shared snapshot, never from Google.
enum TaskWidgetSourceCatalog {
    static func entries(in snapshot: TaskWidgetSnapshot, accounts: TaskWidgetAccounts) -> [TaskWidgetSourceCatalogEntry] {
        TaskWidgetSource.views.map(TaskWidgetSourceCatalogEntry.init)
            + snapshot.orderedLists(accounts: accounts).map { TaskWidgetSourceCatalogEntry($0, accounts: accounts) }
    }

    /// The entries still there, in the order asked for. Without an entry the
    /// system leaves the choice empty and the widget shows something else, so
    /// a picked list whose account may have to sign in again stays too.
    static func entries(
        for identifiers: [String], in snapshot: TaskWidgetSnapshot, accounts: TaskWidgetAccounts
    ) -> [TaskWidgetSourceCatalogEntry] {
        identifiers.compactMap { identifier in
            let isDefault = identifier.hasPrefix(TaskWidgetSource.defaultPrefix)
            return switch TaskWidgetSource.resolve(show: identifier, olderList: nil) {
            case .view(let view): TaskWidgetSourceCatalogEntry(view)
            case .list(let id):
                if let list = snapshot.lists.first(where: { $0.id == id }) {
                    TaskWidgetSourceCatalogEntry(list, accounts: accounts, isDefault: isDefault)
                } else if !isDefault, accounts.mayNeedSignIn(forList: id, in: snapshot) {
                    TaskWidgetSourceCatalogEntry(signedOutListID: id)
                } else {
                    nil
                }
            case nil: nil
            }
        }
    }

    /// The list a widget starts on: the one it had before "Show" existed,
    /// else the one selected in TaskMenu, else the first.
    static func defaultListEntry(
        in snapshot: TaskWidgetSnapshot, olderChoice: String?, accounts: TaskWidgetAccounts
    ) -> TaskWidgetSourceCatalogEntry? {
        let lists = snapshot.orderedLists(accounts: accounts)
        let list = lists.first { $0.id == olderChoice } ?? lists.first { $0.id == snapshot.defaultListID } ?? lists.first
        return list.map { TaskWidgetSourceCatalogEntry($0, accounts: accounts, isDefault: true) }
    }
}

extension TaskWidgetSnapshot {
    /// Every account's lists in the order of TaskMenu's list picker, without
    /// those of an account that was removed.
    func orderedLists(accounts: TaskWidgetAccounts) -> [TaskWidgetListSnapshot] {
        let accountIDs = accounts.ids
        guard !accountIDs.isEmpty else { return lists }
        return accountIDs.flatMap { accountID in lists.filter { accounts.id(of: $0) == accountID } }
    }
}
