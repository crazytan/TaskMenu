import AppIntents
import Foundation

/// AppIntents wrapper around `TaskWidgetListCatalogEntry`
/// (`TaskMenu/WidgetSupport/TaskWidgetListCatalog.swift`) — identity is the
/// Google list id; the display representation carries only the title (never
/// notes/account data), so renaming a list elsewhere never invalidates a
/// widget's configuration.
struct TaskListEntity: AppEntity {
    let id: String
    let title: String

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Task List"
    static let defaultQuery = TaskListEntityQuery()

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)")
    }

    init(id: String, title: String) {
        self.id = id
        self.title = title
    }

    init(_ entry: TaskWidgetListCatalogEntry) {
        self.id = entry.id
        self.title = entry.title
    }
}

/// Reads the list catalog from the shared snapshot only — never a live
/// Google fetch, and never a fabricated list when the snapshot is missing or
/// empty. All decision logic lives in `TaskWidgetListCatalog` so it stays
/// unit-testable from the app target (see `TaskMenuTests/TaskWidgetProviderTests.swift`).
struct TaskListEntityQuery: EntityQuery {
    var store: TaskWidgetSnapshotStore

    /// Satisfies `EntityQuery`'s required no-argument initializer (used when
    /// AppIntents constructs a query on its own, e.g. `AppEntity.defaultQuery`'s
    /// stored instance already covers that; this keeps the type constructible
    /// exactly that way too). Production always resolves the real App Group
    /// container via `TaskWidgetSnapshotStore()`'s own default init.
    init() {
        self.store = WidgetServices.store
    }

    /// Test/injection initializer.
    init(store: TaskWidgetSnapshotStore) {
        self.store = store
    }

    func entities(for identifiers: [TaskListEntity.ID]) async throws -> [TaskListEntity] {
        TaskWidgetListCatalog.entries(
            for: identifiers, in: store.read(), accounts: TaskWidgetAccounts(keychain: WidgetServices.keychain)
        ).map(TaskListEntity.init)
    }

    func suggestedEntities() async throws -> [TaskListEntity] {
        TaskWidgetListCatalog.suggestedEntries(in: store.read()).map(TaskListEntity.init)
    }

    func defaultResult() async -> TaskListEntity? {
        #if os(iOS)
        // Set only in widgets added before "Show" existed: a new one has none,
        // and shows Today.
        nil
        #else
        TaskWidgetListCatalog.defaultEntry(in: store.read()).map(TaskListEntity.init)
        #endif
    }
}

/// One choice of the "Show" menu, from `TaskWidgetSourceCatalog`: a view or a
/// list of any account.
struct TaskWidgetSourceEntity: AppEntity {
    /// A `TaskWidgetSource.identifier`.
    let id: String
    let title: String

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "View or List"
    static let defaultQuery = TaskWidgetSourceEntityQuery()

    var displayRepresentation: DisplayRepresentation {
        #if os(iOS)
        DisplayRepresentation(title: "\(title)", image: .init(systemName: symbolName))
        #else
        DisplayRepresentation(title: "\(title)")
        #endif
    }

    private var symbolName: String {
        if case .view(let view) = TaskWidgetSource(identifier: id) { view.symbolName } else { "list.bullet" }
    }

    init(_ entry: TaskWidgetSourceCatalogEntry) {
        id = entry.id
        title = entry.title
    }
}

/// The "Show" menu: Today, Scheduled and All, then a section for each
/// account's lists. The emails above them come from the shared Keychain; the
/// shared snapshot never holds them.
struct TaskWidgetSourceEntityQuery: EntityQuery {
    /// The list of a widget added before "Show" existed, so that its first
    /// edit keeps it.
    @IntentParameterDependency<TaskListWidgetConfigurationIntent>(\.$list)
    var configuration

    init() {}

    private var store: TaskWidgetSnapshotStore { WidgetServices.store }
    private var accounts: TaskWidgetAccounts { TaskWidgetAccounts(keychain: WidgetServices.keychain) }

    func entities(for identifiers: [TaskWidgetSourceEntity.ID]) async throws -> [TaskWidgetSourceEntity] {
        TaskWidgetSourceCatalog.entries(for: identifiers, in: store.read(), accounts: accounts)
            .map(TaskWidgetSourceEntity.init)
    }

    func suggestedEntities() async throws -> IntentItemCollection<TaskWidgetSourceEntity> {
        IntentItemCollection(sections: sections(of: TaskWidgetSourceEntity.init))
    }

    /// The menu's sections, with each entry as `item` makes it.
    func sections<Item: AppEntity>(of item: (TaskWidgetSourceCatalogEntry) -> Item) -> [IntentItemSection<Item>] {
        let accounts = accounts
        var sections: [(section: TaskWidgetSourceCatalogEntry.Section, items: [Item])] = []
        for entry in TaskWidgetSourceCatalog.entries(in: store.read(), accounts: accounts) {
            if sections.last?.section != entry.section { sections.append((entry.section, [])) }
            sections[sections.count - 1].items.append(item(entry))
        }
        return sections.map { section, items in
            IntentItemSection(Self.title(of: section, accounts: accounts), items: items)
        }
    }

    /// A new widget shows Today, on the Mac the list selected in TaskMenu.
    /// One added before "Show" existed keeps its list.
    func defaultResult() async -> TaskWidgetSourceEntity? {
        #if os(iOS)
        let entry = configuration.flatMap { older in
            TaskWidgetSourceCatalog.entries(
                for: [TaskWidgetSource.list(older.list.id).identifier], in: store.read(), accounts: accounts
            ).first
        }
        return TaskWidgetSourceEntity(entry ?? TaskWidgetSourceCatalogEntry(.today))
        #else
        TaskWidgetSourceCatalog.defaultListEntry(
            in: store.read(), olderChoice: configuration?.list.id, accounts: accounts
        )
        .map(TaskWidgetSourceEntity.init)
        #endif
    }

    private static func title(
        of section: TaskWidgetSourceCatalogEntry.Section, accounts: TaskWidgetAccounts
    ) -> LocalizedStringResource {
        switch section {
        case .views: "Views, all accounts"
        case .account(let accountID): "\(accounts.email(of: accountID) ?? "Lists")"
        }
    }
}

/// `sortOrder`'s `AppEnum`, mapping 1:1 onto `TaskSortOrder`. Kept as its own
/// type because `AppEnum`/`DisplayRepresentation` require `AppIntents`, which
/// `TaskSortOrder` (shared with the app and `TaskWidgetProjection`) must not
/// import.
enum TaskWidgetSortOrderOption: String, AppEnum {
    case myOrder
    case dueDate
    case lastModified

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Sort Order"
    static let caseDisplayRepresentations: [TaskWidgetSortOrderOption: DisplayRepresentation] = [
        .myOrder: "My order",
        .dueDate: "Scheduled",
        .lastModified: "Last modified",
    ]

    var sortOrder: TaskSortOrder {
        switch self {
        case .myOrder: .myOrder
        case .dueDate: .dueDate
        case .lastModified: .lastModified
        }
    }
}

/// Per-widget configuration: a view or a list, and for a list a sort order
/// and whether it runs backwards, defaulting to
/// `TaskWidgetSourceEntityQuery.defaultResult()`, `.myOrder` and not reversed
/// respectively.
///
/// `show` is `Optional` at the Swift type level — required by AppIntents for
/// every dynamic-entity `WidgetConfigurationIntent` parameter (the framework
/// warns "all parameter types must be optional" otherwise; see
/// `TaskMenuWidget/README.md`) — even though the product requirement is that
/// a widget always has one selected: `defaultResult()`
/// resolves it before the user ever sees an unconfigured widget, and
/// `TaskListWidgetProvider` treats a `nil` choice on the Mac (only reachable pre-first-
/// resolution, or if the snapshot has no lists at all) as `.noCache`.
struct TaskListWidgetConfigurationIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Task List"
    #if os(macOS)
    static let description = IntentDescription("Choose a view, or a Google Tasks list and its sort order, to show on your desktop.")
    #else
    static let description = IntentDescription("Choose a view, or a Google Tasks list and its sort order.")
    #endif

    @Parameter(title: "Show")
    var show: TaskWidgetSourceEntity?

    #if os(macOS)
    /// The list or view beside it in the Extra Large size, which iOS doesn't
    /// have here. None, or `nil` before it was ever set, lets one list fill
    /// both columns.
    @Parameter(title: "Second List (Extra Large)")
    var second: TaskWidgetSecondSourceEntity?
    #endif

    /// The choice of widgets added before "Show" existed, which they keep.
    /// Not in the settings.
    @Parameter(title: "List")
    var list: TaskListEntity?

    @Parameter(title: "Sort Order", default: .myOrder)
    var sortOrder: TaskWidgetSortOrderOption

    @Parameter(title: "Reverse Order", default: false)
    var sortReversed: Bool

    /// A widget added before this setting existed gets the default, on the Mac
    /// the size it always had. The iPhone's Lock Screen has room for one size
    /// only, so its settings leave this out (`parameterSummary`).
    #if os(iOS)
    @Parameter(title: "Text Size", default: .device)
    var textSize: WidgetTextSize
    #else
    @Parameter(title: "Text Size", default: .medium)
    var textSize: WidgetTextSize
    #endif

    init() {}

    init(show: TaskWidgetSourceEntity?, sortOrder: TaskWidgetSortOrderOption = .myOrder, sortReversed: Bool = false) {
        self.show = show
        self.sortOrder = sortOrder
        self.sortReversed = sortReversed
    }
}
