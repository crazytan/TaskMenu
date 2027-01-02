import Foundation
import WidgetKit

/// `AppIntentTimelineProvider` for the single tasks widget. All decision
/// logic (cache reads, live-fetch attempt, error handling) lives in
/// `TaskWidgetTimelineLoader` (`TaskMenu/WidgetSupport/`, Foundation-only)
/// so it stays unit-testable from the app target (see
/// `TaskMenuTests/TaskWidgetProviderTests.swift`); this type only wires that
/// loader to WidgetKit's `Context`/`Timeline` types and maps `WidgetFamily`
/// to a row budget via `TaskWidgetProjectionConstants`, so `WidgetSupport`
/// itself never has to import WidgetKit.
struct TaskListWidgetProvider: AppIntentTimelineProvider {
    private var store: TaskWidgetSnapshotStore { WidgetServices.store }
    private var keychain: any KeychainServiceProtocol { WidgetServices.keychain }
    private func makeAPI(_ slot: GoogleCredentialSlot) -> any TasksAPIProtocol { WidgetServices.api(slot: slot) }

    /// `isPaired`: the list shares an Extra Large widget with another.
    static func rowBudget(
        for family: WidgetFamily, isPaired: Bool = false, textSize: WidgetTextSize = .standard
    ) -> Int {
        #if os(iOS)
        if WidgetFamily.lockScreen.contains(family) { return TaskWidgetProjectionConstants.lockScreenRowBudget }
        #endif
        let budget = switch family {
        case .systemSmall: TaskWidgetProjectionConstants.smallRowBudget
        case .systemLarge: TaskWidgetProjectionConstants.largeRowBudget
        case .systemExtraLarge:
            isPaired ? TaskWidgetProjectionConstants.extraLargePairedRowBudget : TaskWidgetProjectionConstants.extraLargeRowBudget
        default: TaskWidgetProjectionConstants.mediumRowBudget
        }
        #if os(macOS)
        // Extra Large has room to spare in its budget.
        if textSize == .small, family != .systemExtraLarge {
            return TaskWidgetProjectionConstants.smallTextRowBudget(budget)
        }
        #endif
        return budget
    }

    /// Never touches Keychain, the App Group, or the network — pure
    /// fictional sample content, faithful to `context.family`.
    func placeholder(in context: Context) -> TaskListWidgetEntry {
        .placeholder(family: context.family)
    }

    /// What the widget shows, and the name it was chosen by.
    private typealias Choice = (source: TaskWidgetSource, title: String?)

    private func choice(for configuration: TaskListWidgetConfigurationIntent) -> Choice? {
        let show = configuration.show, list = configuration.list
        guard let source = TaskWidgetSource.resolve(show: show?.id, olderList: list?.id) else {
            #if os(iOS)
            return (.view(.today), nil)
            #else
            return nil
            #endif
        }
        // The older setting's own title, when "Show" only has the default.
        if let list, source == .list(list.id) { return (source, list.title) }
        return (source, show?.title)
    }

    /// What is beside it: only the Extra Large size has room for that. The
    /// choice stays saved while the widget has another size.
    private func secondChoice(for configuration: TaskListWidgetConfigurationIntent, family: WidgetFamily) -> Choice? {
        #if os(macOS)
        guard family == .systemExtraLarge, let second = configuration.second else { return nil }
        return TaskWidgetSource(identifier: second.id).map { ($0, second.title) }
        #else
        return nil
        #endif
    }

    /// Gallery/preview snapshot: fictional sample content in preview
    /// context, otherwise a cache-only read. Never waits on Google.
    func snapshot(for configuration: TaskListWidgetConfigurationIntent, in context: Context) async -> TaskListWidgetEntry {
        if context.isPreview {
            return .placeholder(family: context.family)
        }
        let second = secondChoice(for: configuration, family: context.family)
        let rowBudget = Self.rowBudget(for: context.family, isPaired: second != nil, textSize: configuration.textSize)
        return Self.entry(
            savedContent(for: choice(for: configuration), configuration: configuration, rowBudget: rowBudget),
            second: second.map { savedContent(for: $0, configuration: configuration, rowBudget: rowBudget) },
            for: configuration, in: context
        )
    }

    /// One list's or view's content from the shared snapshot alone.
    private func savedContent(
        for choice: Choice?, configuration: TaskListWidgetConfigurationIntent, rowBudget: Int
    ) -> TaskWidgetEntryContent {
        switch choice {
        case nil:
            Self.unconfiguredContent(sortOrder: configuration.sortOrder.sortOrder)
        case (.view(let view), _)?:
            TaskWidgetTimelineLoader.viewContent(
                view, snapshot: store.read(), accounts: TaskWidgetAccounts(keychain: keychain), rowBudget: rowBudget
            )
        case (.list(let listID), let title)?:
            TaskWidgetTimelineLoader.cachedContent(
                listID: listID,
                listTitle: title,
                sortOrder: configuration.sortOrder.sortOrder,
                sortReversed: configuration.sortReversed,
                rowBudget: rowBudget,
                snapshot: store.read(),
                accounts: TaskWidgetAccounts(keychain: keychain)
            )
        }
    }

    /// Live-first, cache-fallback load; always returns exactly one entry and
    /// asks WidgetKit for the next refresh ~30 minutes out, or at midnight if
    /// that is sooner: Today and the names of the days change then. WidgetKit
    /// owns actual scheduling — this is a request, not a guarantee.
    func timeline(for configuration: TaskListWidgetConfigurationIntent, in context: Context) async -> Timeline<TaskListWidgetEntry> {
        let second = secondChoice(for: configuration, family: context.family)
        let rowBudget = Self.rowBudget(for: context.family, isPaired: second != nil, textSize: configuration.textSize)
        // One after the other: both may need the same account's new token.
        let content = await liveContent(for: choice(for: configuration), configuration: configuration, rowBudget: rowBudget)
        var secondContent: TaskWidgetEntryContent?
        if let second {
            secondContent = await liveContent(for: second, configuration: configuration, rowBudget: rowBudget)
        }
        let now = Date()
        let calendar = Calendar.current
        let halfHour = now.addingTimeInterval(30 * 60)
        let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? halfHour
        return Timeline(
            entries: [Self.entry(content, second: secondContent, for: configuration, in: context, date: now)],
            policy: .after(min(halfHour, midnight))
        )
    }

    /// One list's or view's content, fresh from Google when it answers.
    private func liveContent(
        for choice: Choice?, configuration: TaskListWidgetConfigurationIntent, rowBudget: Int
    ) async -> TaskWidgetEntryContent {
        let sortOrder = configuration.sortOrder.sortOrder
        switch choice {
        case nil:
            return Self.unconfiguredContent(sortOrder: sortOrder)
        case (.view(let view), _)?:
            return await TaskWidgetTimelineLoader.loadLiveView(
                view, store: store, keychain: keychain, makeAPI: makeAPI, rowBudget: rowBudget,
                isOffline: await TaskWidgetNetworkCheck.isOffline()
            )
        case (.list(let listID), let title)?:
            return await TaskWidgetTimelineLoader.loadLiveList(
                listID: listID,
                listTitle: title,
                sortOrder: sortOrder,
                sortReversed: configuration.sortReversed,
                rowBudget: rowBudget,
                store: store,
                keychain: keychain,
                makeAPI: makeAPI,
                isOffline: await TaskWidgetNetworkCheck.isOffline()
            )
        }
    }

    private static func entry(
        _ content: TaskWidgetEntryContent, second: TaskWidgetEntryContent?, for configuration: TaskListWidgetConfigurationIntent,
        in context: Context, date: Date = Date()
    ) -> TaskListWidgetEntry {
        TaskListWidgetEntry(
            date: date, family: context.family, content: content, secondContent: second, textSize: configuration.textSize
        )
    }

    /// Nothing is chosen only before `defaultResult()` has ever resolved
    /// anything (i.e. the shared snapshot has no lists at all yet) —
    /// AppIntents requires the Swift type to be `Optional` for every
    /// dynamic-entity widget configuration parameter regardless of the
    /// product-level "required" selection. Rendered the same as `.noCache`.
    private static func unconfiguredContent(sortOrder: TaskSortOrder) -> TaskWidgetEntryContent {
        TaskWidgetEntryContent(status: .noCache, listID: nil, listTitle: nil, sortOrder: sortOrder, projection: nil)
    }
}
