import SwiftUI
import WidgetKit

/// Pure rendering of one `TaskListWidgetEntry`: it reads only `entry` and
/// builds `Link`s (from `TaskWidgetDeepLink.url(forListID:)`) and
/// `Toggle(isOn:intent:)`s (backed by `CompleteTaskIntent`) — no file, Keychain,
/// or network access anywhere in this file. In a view each circle completes
/// the task in its own list, and a tap anywhere else opens the view. The Extra
/// Large size shows one of them in two columns, or two side by side, where a tap
/// on empty space opens the one on that side. Every font is a `scaledFont`, so
/// that it follows Text Size.
struct TaskListWidgetView: View {
    let entry: TaskListWidgetEntry

    var body: some View {
        HStack(alignment: .top, spacing: TaskWidgetPane.columnSpacing) {
            TaskWidgetPane(content: entry.content, family: entry.family, isPaired: entry.secondContent != nil)
            if let second = entry.secondContent {
                TaskWidgetPane(content: second, family: entry.family, isPaired: true)
            }
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.widgetTextScale, entry.textSize.scale)
        .widgetURL(entry.content.view.flatMap(TaskWidgetDeepLink.url(for:)))
        .containerBackground(for: .widget) {
            #if os(macOS)
            Color(nsColor: .windowBackgroundColor)
            #else
            Color(uiColor: .systemBackground)
            #endif
        }
    }
}

/// One list or view: its header, its tasks and what is left out. It fills the
/// widget, or half of the Extra Large one when `isPaired`.
private struct TaskWidgetPane: View {
    static let columnSpacing: CGFloat = 24

    let content: TaskWidgetEntryContent
    let family: WidgetFamily
    let isPaired: Bool
    @Environment(\.widgetTextScale) private var textScale

    /// Nil in a view that has the widget to itself, where the whole widget is
    /// one link instead.
    private var deepLinkURL: URL? {
        if let view = content.view {
            return isPaired ? TaskWidgetDeepLink.url(for: view) : nil
        }
        return content.listID.flatMap(TaskWidgetDeepLink.url(forListID:))
    }

    var body: some View {
        Group {
            if family == .systemExtraLarge {
                extraLargeLayout
            } else {
                ViewThatFits(in: .vertical) {
                    // Measure complete layouts, including due dates and the remainder
                    // footer. A family row budget alone cannot predict their height.
                    ForEach((0...rowCount).reversed(), id: \.self) { visibleCount in
                        if visibleCount == 0, rowCount > 0 {
                            // Big text in a low widget: a task is worth more than the footer.
                            singleColumn(visibleCount: 1, showsFooter: false)
                        }
                        singleColumn(visibleCount: visibleCount)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            // The widget has one link for a tap outside every other, so beside
            // another list the empty space needs its own.
            if isPaired, let deepLinkURL {
                Link(destination: deepLinkURL) { Color.clear.contentShape(.rect) }
                    .accessibilityHidden(true)
            }
        }
    }

    private func singleColumn(visibleCount: Int, showsFooter: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            statusContent(visibleCount: visibleCount)
            if showsFooter { footer(hiddenRows: rowCount - visibleCount) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Extra Large — two columns, once the rows of one list do not fit in one.

    private var extraLargeLayout: some View {
        GeometryReader { geometry in
            ViewThatFits(in: .vertical) {
                ForEach(arrangements(height: geometry.size.height), id: \.self) { arrangement in
                    if let firstCount = arrangement.firstColumnCount, let projection = content.projection {
                        twoColumns(projection.rows.prefix(arrangement.visibleCount), firstCount: firstCount)
                    } else {
                        singleColumn(visibleCount: arrangement.visibleCount)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func arrangements(height: CGFloat) -> [TaskWidgetArrangement] {
        var showsLastUpdated = false
        if case .stale = content.status { showsLastUpdated = true }
        return TaskWidgetArrangement.candidates(
            rows: rowCount == 0 ? [] : content.projection?.rows ?? [],
            remainderCount: content.projection?.remainderCount ?? 0,
            showsLastUpdated: showsLastUpdated,
            height: height,
            allowsTwoColumns: !isPaired,
            textScale: textScale
        )
    }

    private func twoColumns(_ visibleRows: ArraySlice<TaskWidgetProjectedRow>, firstCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            HStack(alignment: .top, spacing: Self.columnSpacing) {
                rows(visibleRows.prefix(firstCount))
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                VStack(alignment: .leading, spacing: 6) {
                    rows(visibleRows.dropFirst(firstCount))
                    footer(hiddenRows: rowCount - visibleRows.count)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var rowCount: Int {
        switch content.status {
        case .live, .stale: content.projection?.rows.count ?? 0
        default: 0
        }
    }

    // MARK: Header — a Link to the list when known, and to a view beside another list.

    @ViewBuilder
    private var header: some View {
        let title = content.listTitle ?? "TaskMenu"
        if let deepLinkURL {
            Link(destination: deepLinkURL) { headerLabel(title) }
                .accessibilityLabel("Open \(title) in TaskMenu")
        } else {
            headerLabel(title)
        }
    }

    /// A view also has its number of open tasks.
    private func headerLabel(_ title: String) -> some View {
        Label {
            HStack(spacing: 6) {
                Text(title)
                if content.view != nil, let count = content.openTaskCount {
                    Text("\(count)")
                        .scaledFont(13, weight: .semibold)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(count == 1 ? "1 task" : "\(count) tasks")
                }
            }
        } icon: {
            Image(systemName: content.view?.symbolName ?? "checklist")
        }
        .scaledFont(16, weight: .bold)
        .lineLimit(1)
    }

    // MARK: Body by status

    @ViewBuilder
    private func statusContent(visibleCount: Int) -> some View {
        switch content.status {
        case .signedOut:
            messageBody(systemImage: "person.crop.circle.badge.exclamationmark", text: "Open TaskMenu to sign in")
        case .listUnavailable:
            messageBody(systemImage: "exclamationmark.triangle", text: "List unavailable — open TaskMenu")
        case .noCache:
            messageBody(systemImage: "tray", text: "Open TaskMenu to load this list")
        case .live, .stale:
            if let projection = content.projection {
                if projection.rows.isEmpty {
                    messageBody(systemImage: "checkmark.circle", text: content.view == nil ? "No open tasks — nice work" : content.emptyMessage)
                } else {
                    rows(projection.rows.prefix(visibleCount))
                }
            } else {
                messageBody(systemImage: "tray", text: "Open TaskMenu to load this list")
            }
        }
    }

    /// The small size has no room for a whole sentence in Extra Large: Large there.
    private var messageScale: Double {
        family == .systemSmall ? min(textScale, WidgetTextSize.large.scale) : textScale
    }

    /// Bigger text wraps more, and the end of the sentence says what to do.
    private var messageLineLimit: Int { textScale > 1 ? 4 : 2 }

    private func messageBody(systemImage: String, text: String) -> some View {
        Group {
            if let deepLinkURL {
                Link(destination: deepLinkURL) {
                    Label(text, systemImage: systemImage)
                        .scaledFont(14)
                        .foregroundStyle(.secondary)
                        .lineLimit(messageLineLimit)
                }
                .accessibilityLabel(text)
            } else {
                Label(text, systemImage: systemImage)
                    .scaledFont(14)
                    .foregroundStyle(.secondary)
                    .lineLimit(messageLineLimit)
            }
        }
        .environment(\.widgetTextScale, messageScale)
    }

    private func rows(_ rows: ArraySlice<TaskWidgetProjectedRow>) -> some View {
        VStack(alignment: .leading, spacing: TaskWidgetColumns.rowSpacing) {
            ForEach(rows) { row in
                TaskListWidgetRowView(row: row, listID: content.listID(of: row), deepLinkURL: deepLinkURL)
            }
        }
    }

    // MARK: Footer — "Last updated" (every family but small) and "+N more".

    @ViewBuilder
    private func footer(hiddenRows: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if family != .systemSmall, case .stale(let lastUpdated) = content.status {
                lastUpdatedText(lastUpdated)
            }
            let remainder = (content.projection?.remainderCount ?? 0) + hiddenRows
            if remainder > 0 {
                if let deepLinkURL {
                    Link(destination: deepLinkURL) {
                        Text("+\(remainder) more")
                            .scaledFont(12)
                    }
                    .accessibilityLabel("View \(remainder) more tasks in \(content.listTitle ?? "this list") in TaskMenu")
                } else {
                    Text("+\(remainder) more")
                        .scaledFont(12)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func lastUpdatedText(_ date: Date?) -> some View {
        Group {
            if let date {
                Text("Last updated ") + Text(date, style: .relative)
            } else {
                Text("Offline")
            }
        }
        .scaledFont(12)
        .foregroundStyle(.secondary)
    }
}

/// One task row: a leading `Toggle(isOn:intent:)` completion control that owns
/// only its own hit region (never the whole row), and a `Link` over the task
/// text/due badge.
private struct TaskListWidgetRowView: View {
    let row: TaskWidgetProjectedRow
    let listID: String
    let deepLinkURL: URL?

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            // A toggle, not a button: the system draws it on as soon as it is
            // clicked, while the intent still runs. Always off here, because
            // the next entry no longer has the task.
            Toggle(
                isOn: false,
                intent: CompleteTaskIntent(listID: listID, taskID: row.task.id, taskTitle: row.task.title)
            ) {
                Text("Complete \(row.task.title)")
            }
            .toggleStyle(CompletionCircleStyle())
            .accessibilityLabel("Complete \(row.task.title)")

            textContent
        }
        .padding(.leading, row.isSubtask ? 14 : 0)
    }

    @ViewBuilder
    private var textContent: some View {
        let rowText = VStack(alignment: .leading, spacing: 1) {
            Text(row.task.title)
                .scaledFont(14)
                .lineLimit(1)
                .truncationMode(.tail)
            if let dueText {
                Text(dueText)
                    .scaledFont(12)
                    .foregroundStyle(dueColor)
                    .lineLimit(1)
            }
        }

        if let deepLinkURL {
            Link(destination: deepLinkURL) { rowText }
                .accessibilityLabel(dueText.map { "\(row.task.title), \($0)" } ?? row.task.title)
        } else {
            rowText
        }
    }

    private var dueText: String? {
        switch row.dueTreatment {
        case .undated: nil
        case .overdue: "Overdue"
        case .dueToday: "Today"
        case .dueTomorrow: "Tomorrow"
        case .dated(let date): DateFormatting.displayString(date)
        }
    }

    private var dueColor: Color {
        switch row.dueTreatment {
        case .overdue: .red
        case .dueToday: .orange
        case .dueTomorrow: .yellow
        case .dated, .undated: .secondary
        }
    }
}

/// The completion circle, filled with a tick when on, as in TaskMenu's lists.
private struct CompletionCircleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
            .scaledFont(18)
            .foregroundStyle(configuration.isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .contentShape(Circle())
    }
}

// MARK: - Previews

#if DEBUG
/// Fixture builders for previews only — never used by production code.
/// Required states per `implementation-spec.md`: signed-out, empty,
/// offline-cache, overdue, subtasks, and truncated, across the first three
/// families, plus list-unavailable and no-cache for completeness, and two
/// columns and two lists for Extra Large.
private enum WidgetPreviewFixture {
    static let listID = "preview-list"
    static let listTitle = "Personal"

    private static func rowBudget(for family: WidgetFamily) -> Int {
        TaskListWidgetProvider.rowBudget(for: family)
    }

    static func signedOut(_ family: WidgetFamily) -> TaskListWidgetEntry {
        TaskListWidgetEntry(date: .now, family: family, content: TaskWidgetEntryContent(
            status: .signedOut, listID: listID, listTitle: listTitle, sortOrder: .myOrder, projection: nil
        ))
    }

    static func listUnavailable(_ family: WidgetFamily) -> TaskListWidgetEntry {
        TaskListWidgetEntry(date: .now, family: family, content: TaskWidgetEntryContent(
            status: .listUnavailable, listID: listID, listTitle: listTitle, sortOrder: .myOrder, projection: nil
        ))
    }

    static func noCache(_ family: WidgetFamily) -> TaskListWidgetEntry {
        TaskListWidgetEntry(date: .now, family: family, content: TaskWidgetEntryContent(
            status: .noCache, listID: listID, listTitle: listTitle, sortOrder: .myOrder, projection: nil
        ))
    }

    static func empty(_ family: WidgetFamily) -> TaskListWidgetEntry {
        TaskListWidgetEntry(date: .now, family: family, content: TaskWidgetEntryContent(
            status: .live, listID: listID, listTitle: listTitle, sortOrder: .myOrder,
            projection: TaskWidgetProjectedList(rows: [], remainderCount: 0)
        ))
    }

    static func offlineCache(_ family: WidgetFamily) -> TaskListWidgetEntry {
        let tasks = [
            TaskWidgetTaskSnapshot(id: "1", title: "Renew passport", position: "1"),
            TaskWidgetTaskSnapshot(id: "2", title: "Email the landlord", position: "2"),
        ]
        let projection = TaskWidgetProjection.project(tasks: tasks, sortOrder: .myOrder, rowBudget: rowBudget(for: family))
        return TaskListWidgetEntry(date: .now, family: family, content: TaskWidgetEntryContent(
            status: .stale(lastUpdated: Date().addingTimeInterval(-3 * 3600)),
            listID: listID, listTitle: listTitle, sortOrder: .myOrder, projection: projection
        ))
    }

    static func overdue(_ family: WidgetFamily) -> TaskListWidgetEntry {
        let now = Date()
        let calendar = Calendar.current
        func due(_ dayOffset: Int) -> String {
            DateFormatting.formatGoogleTaskDueDate(calendar.date(byAdding: .day, value: dayOffset, to: now)!, calendar: calendar)
        }
        let tasks = [
            TaskWidgetTaskSnapshot(id: "1", title: "Submit expense report", due: due(-3), position: "1"),
            TaskWidgetTaskSnapshot(id: "2", title: "Call the plumber", due: due(0), position: "2"),
            TaskWidgetTaskSnapshot(id: "3", title: "Plan weekend trip", due: due(1), position: "3"),
        ]
        let projection = TaskWidgetProjection.project(tasks: tasks, sortOrder: .dueDate, rowBudget: rowBudget(for: family), now: now, calendar: calendar)
        return TaskListWidgetEntry(date: .now, family: family, content: TaskWidgetEntryContent(
            status: .live, listID: listID, listTitle: listTitle, sortOrder: .dueDate, projection: projection
        ))
    }

    static func subtasks(_ family: WidgetFamily) -> TaskListWidgetEntry {
        let tasks = [
            TaskWidgetTaskSnapshot(id: "1", title: "Plan the offsite", position: "1"),
            TaskWidgetTaskSnapshot(id: "1a", title: "Book the venue", parent: "1", position: "1"),
            TaskWidgetTaskSnapshot(id: "1b", title: "Send calendar invites", parent: "1", position: "2"),
            TaskWidgetTaskSnapshot(id: "2", title: "Review Q3 budget", position: "2"),
        ]
        let projection = TaskWidgetProjection.project(tasks: tasks, sortOrder: .myOrder, rowBudget: rowBudget(for: family))
        return TaskListWidgetEntry(date: .now, family: family, content: TaskWidgetEntryContent(
            status: .live, listID: listID, listTitle: listTitle, sortOrder: .myOrder, projection: projection
        ))
    }

    static func sized(_ family: WidgetFamily, _ textSize: WidgetTextSize) -> TaskListWidgetEntry {
        var entry = overdue(family)
        entry.textSize = textSize
        return entry
    }

    static func twoLists() -> TaskListWidgetEntry {
        var entry = truncated(.systemExtraLarge)
        entry.secondContent = overdue(.systemExtraLarge).content
        return entry
    }

    static func truncated(_ family: WidgetFamily) -> TaskListWidgetEntry {
        let tasks = (1...30).map { index in
            TaskWidgetTaskSnapshot(
                id: "\(index)",
                title: "Follow up on item number \(index) from the planning meeting",
                position: String(format: "%05d", index)
            )
        }
        let projection = TaskWidgetProjection.project(tasks: tasks, sortOrder: .myOrder, rowBudget: rowBudget(for: family))
        return TaskListWidgetEntry(date: .now, family: family, content: TaskWidgetEntryContent(
            status: .live, listID: listID, listTitle: "Long-Running Project With A Very Long Name", sortOrder: .myOrder, projection: projection
        ))
    }
}

#Preview("Signed Out — Small", as: .systemSmall) {
    TaskListWidget()
} timeline: {
    WidgetPreviewFixture.signedOut(.systemSmall)
}

#Preview("Signed Out — Medium", as: .systemMedium) {
    TaskListWidget()
} timeline: {
    WidgetPreviewFixture.signedOut(.systemMedium)
}

#Preview("Signed Out — Large", as: .systemLarge) {
    TaskListWidget()
} timeline: {
    WidgetPreviewFixture.signedOut(.systemLarge)
}

#Preview("Empty — Small", as: .systemSmall) {
    TaskListWidget()
} timeline: {
    WidgetPreviewFixture.empty(.systemSmall)
}

#Preview("Empty — Medium", as: .systemMedium) {
    TaskListWidget()
} timeline: {
    WidgetPreviewFixture.empty(.systemMedium)
}

#Preview("Empty — Large", as: .systemLarge) {
    TaskListWidget()
} timeline: {
    WidgetPreviewFixture.empty(.systemLarge)
}

#Preview("Offline Cache — Small", as: .systemSmall) {
    TaskListWidget()
} timeline: {
    WidgetPreviewFixture.offlineCache(.systemSmall)
}

#Preview("Offline Cache — Medium", as: .systemMedium) {
    TaskListWidget()
} timeline: {
    WidgetPreviewFixture.offlineCache(.systemMedium)
}

#Preview("Offline Cache — Large", as: .systemLarge) {
    TaskListWidget()
} timeline: {
    WidgetPreviewFixture.offlineCache(.systemLarge)
}

#Preview("Overdue — Small", as: .systemSmall) {
    TaskListWidget()
} timeline: {
    WidgetPreviewFixture.overdue(.systemSmall)
}

#Preview("Overdue — Medium", as: .systemMedium) {
    TaskListWidget()
} timeline: {
    WidgetPreviewFixture.overdue(.systemMedium)
}

#Preview("Overdue — Large", as: .systemLarge) {
    TaskListWidget()
} timeline: {
    WidgetPreviewFixture.overdue(.systemLarge)
}

#Preview("Subtasks — Small", as: .systemSmall) {
    TaskListWidget()
} timeline: {
    WidgetPreviewFixture.subtasks(.systemSmall)
}

#Preview("Subtasks — Medium", as: .systemMedium) {
    TaskListWidget()
} timeline: {
    WidgetPreviewFixture.subtasks(.systemMedium)
}

#Preview("Subtasks — Large", as: .systemLarge) {
    TaskListWidget()
} timeline: {
    WidgetPreviewFixture.subtasks(.systemLarge)
}

#Preview("Truncated — Small", as: .systemSmall) {
    TaskListWidget()
} timeline: {
    WidgetPreviewFixture.truncated(.systemSmall)
}

#Preview("Truncated — Medium", as: .systemMedium) {
    TaskListWidget()
} timeline: {
    WidgetPreviewFixture.truncated(.systemMedium)
}

#Preview("Truncated — Large", as: .systemLarge) {
    TaskListWidget()
} timeline: {
    WidgetPreviewFixture.truncated(.systemLarge)
}

#Preview("Subtasks — Extra Large", as: .systemExtraLarge) {
    TaskListWidget()
} timeline: {
    WidgetPreviewFixture.subtasks(.systemExtraLarge)
}

#Preview("Truncated — Extra Large", as: .systemExtraLarge) {
    TaskListWidget()
} timeline: {
    WidgetPreviewFixture.truncated(.systemExtraLarge)
}

#Preview("Two Lists — Extra Large", as: .systemExtraLarge) {
    TaskListWidget()
} timeline: {
    WidgetPreviewFixture.twoLists()
}

#Preview("Sample — Extra Large", as: .systemExtraLarge) {
    TaskListWidget()
} timeline: {
    TaskListWidgetEntry.placeholder(family: .systemExtraLarge)
}

#Preview("List Unavailable — Medium", as: .systemMedium) {
    TaskListWidget()
} timeline: {
    WidgetPreviewFixture.listUnavailable(.systemMedium)
}

#Preview("No Cache — Medium", as: .systemMedium) {
    TaskListWidget()
} timeline: {
    WidgetPreviewFixture.noCache(.systemMedium)
}

#Preview("Extra Large Text — Medium", as: .systemMedium) {
    TaskListWidget()
} timeline: {
    WidgetPreviewFixture.sized(.systemMedium, .extraLarge)
}
#endif
