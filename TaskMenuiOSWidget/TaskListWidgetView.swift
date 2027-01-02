import SwiftUI
import WidgetKit

/// The widget on iPhone and iPad: the name of the view or list and how many tasks are
/// open, then as many of them as fit. Renders one `TaskListWidgetEntry` and
/// reads nothing else. The Mac's is `TaskMenuWidget/TaskListWidgetView.swift`.
struct TaskListWidgetView: View {
    let entry: TaskListWidgetEntry

    /// Where a tap outside every link goes. The small and the Lock Screen
    /// sizes have no links inside.
    private var openURL: URL? {
        entry.content.view.flatMap(TaskWidgetDeepLink.url(for:))
            ?? entry.content.listID.flatMap(TaskWidgetDeepLink.url(forListID:))
    }

    var body: some View {
        Group {
            if WidgetFamily.lockScreen.contains(entry.family) {
                LockScreenWidgetView(content: entry.content, family: entry.family)
                    .containerBackground(for: .widget) {}
            } else {
                HomeScreenWidgetView(content: entry.content, family: entry.family, openURL: openURL)
                    .textSize(entry.textSize)
                    .containerBackground(for: .widget) { Color(.systemBackground) }
            }
        }
        .widgetURL(openURL)
        // Hidden on a locked device when the user turned off showing data there.
        .privacySensitive()
    }
}

/// Small, medium and large.
private struct HomeScreenWidgetView: View {
    let content: TaskWidgetEntryContent
    let family: WidgetFamily
    let openURL: URL?

    /// Room for a finger, where the size has it.
    private var rowSpacing: CGFloat {
        switch family {
        case .systemSmall: 4
        case .systemMedium: 2
        default: 8
        }
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            // Complete layouts, from every row to none: a row budget alone
            // cannot tell how many fit.
            ForEach((0...rows.count).reversed(), id: \.self) { visibleCount in
                VStack(alignment: .leading, spacing: 6) {
                    header
                    if rows.isEmpty {
                        message
                    } else {
                        rowList(rows.prefix(visibleCount))
                    }
                    // One view, and none without a footer: the space around
                    // the spacer would cost a task.
                    if hasFooter(visibleCount: visibleCount) {
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            footer(visibleCount: visibleCount)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
        }
        // None in the medium size, where it would cost a task.
        .padding(.vertical, family == .systemMedium ? 0 : 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var rows: [TaskWidgetProjectedRow] {
        switch content.status {
        case .live, .stale: content.projection?.rows ?? []
        case .signedOut, .listUnavailable, .noCache: []
        }
    }

    @ViewBuilder
    private func linked(_ label: some View) -> some View {
        if let openURL {
            Link(destination: openURL) { label }
        } else {
            label
        }
    }

    // MARK: - Header

    private var header: some View {
        linked(
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(content.listTitle ?? "TaskMenu")
                    // A view's name has the color of its tile in the app.
                    .foregroundStyle(content.view?.color ?? .primary)
                    .widgetAccentable()
                Spacer(minLength: 0)
                if let count = content.openTaskCount {
                    Text("\(count)").accessibilityLabel(count == 1 ? "1 task" : "\(count) tasks")
                }
            }
            .scaledFont(16, weight: .bold)
            .foregroundStyle(.primary)
            .lineLimit(1)
        )
    }

    // MARK: - Tasks

    private func rowList(_ rows: ArraySlice<TaskWidgetProjectedRow>) -> some View {
        VStack(alignment: .leading, spacing: rowSpacing) {
            ForEach(rows) { row in
                HStack(alignment: .top, spacing: 8) {
                    CompletionToggle(task: row.task, listID: content.listID(of: row))
                    linked(TaskText(row: row, showsDetails: family != .systemSmall, isInToday: content.view == .today))
                }
                .padding(.leading, row.isSubtask ? 24 : 0)
            }
        }
    }

    /// Instead of tasks.
    private var message: some View {
        let (text, symbolName) = switch content.status {
        case .signedOut:
            // The small size has no room for the longer one.
            (family == .systemSmall ? "Sign in to TaskMenu" : "Open TaskMenu to sign in",
             "person.crop.circle.badge.exclamationmark")
        case .listUnavailable: ("List unavailable — open TaskMenu", "exclamationmark.triangle")
        case .live, .stale:
            content.projection == nil
                ? ("Open TaskMenu to load this list", "tray")
                : (content.view == nil ? "No open tasks — nice work" : content.emptyMessage, "checkmark.circle")
        case .noCache: ("Open TaskMenu to load this list", "tray")
        }
        return linked(
            Label(text, systemImage: symbolName)
                .scaledFont(14)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        )
    }

    // MARK: - Footer

    private var showsLastUpdated: Bool {
        if case .stale = content.status { return family != .systemSmall }
        return false
    }

    /// The medium size has no line for it: the header has the count, and the
    /// line would take the place of a task.
    private func hiddenCount(visibleCount: Int) -> Int {
        family == .systemMedium ? 0 : (content.projection?.remainderCount ?? 0) + rows.count - visibleCount
    }

    private func hasFooter(visibleCount: Int) -> Bool {
        showsLastUpdated || hiddenCount(visibleCount: visibleCount) > 0
    }

    private func footer(visibleCount: Int) -> some View {
        let hiddenCount = hiddenCount(visibleCount: visibleCount)
        return VStack(alignment: .leading, spacing: 2) {
            if showsLastUpdated, case .stale(let lastUpdated) = content.status {
                if let lastUpdated {
                    Text("Updated \(Text(lastUpdated, style: .relative)) ago")
                } else {
                    Text("Offline")
                }
            }
            if hiddenCount > 0 {
                linked(Text("+\(hiddenCount) more"))
                    .accessibilityLabel("\(hiddenCount) more tasks in TaskMenu")
            }
        }
        .scaledFont(12)
        .foregroundStyle(.secondary)
    }
}

/// The title, with the date at the end and, in a view, the list below. The
/// small size has the title alone.
private struct TaskText: View {
    let row: TaskWidgetProjectedRow
    let showsDetails: Bool
    /// Today says so itself: only a day that has passed is worth a word.
    let isInToday: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.task.title).scaledFont(14).foregroundStyle(.primary)
                Spacer(minLength: 0)
                if showsDetails, let date {
                    Text(date)
                        .scaledFont(12)
                        .foregroundStyle(dateColor)
                        .layoutPriority(1)
                }
            }
            if showsDetails, let listName = row.listName {
                Text(listName).scaledFont(12).foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .contentShape(.rect)
        .accessibilityElement()
        .accessibilityLabel([row.task.title, date, row.listName].compactMap { $0 }.joined(separator: ", "))
    }

    private var date: String? {
        isInToday && row.dueTreatment == .dueToday ? nil : row.shortDateText()
    }

    private var dateColor: Color {
        switch row.dueTreatment {
        case .overdue: .red
        case .dueToday: .blue
        case .dueTomorrow, .dated, .undated: .secondary
        }
    }
}

/// The circle that completes a task. A toggle, not a button: the system draws
/// it on as soon as it is tapped, while the intent still runs. Always off
/// here, since the next entry no longer has the task.
private struct CompletionToggle: View {
    let task: TaskWidgetTaskSnapshot
    let listID: String

    var body: some View {
        Toggle(isOn: false, intent: CompleteTaskIntent(listID: listID, taskID: task.id, taskTitle: task.title)) {
            Text("Complete \(task.title)")
        }
        .toggleStyle(CircleStyle())
        .accessibilityLabel("Complete \(task.title)")
    }

    private struct CircleStyle: ToggleStyle {
        func makeBody(configuration: Configuration) -> some View {
            Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
                .scaledFont(18)
                .foregroundStyle(configuration.isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                // A bigger target for a finger, in the same place.
                .padding(7)
                .contentShape(.rect)
                .padding(-7)
        }
    }
}

#if DEBUG
#Preview("Small", as: .systemSmall) { TaskListWidget() } timeline: { TaskListWidgetEntry.placeholder(family: .systemSmall) }
#Preview("Medium", as: .systemMedium) { TaskListWidget() } timeline: { TaskListWidgetEntry.placeholder(family: .systemMedium) }
#Preview("Large", as: .systemLarge) { TaskListWidget() } timeline: { TaskListWidgetEntry.placeholder(family: .systemLarge) }
#Preview("Lock Screen", as: .accessoryRectangular) { TaskListWidget() } timeline: {
    TaskListWidgetEntry.placeholder(family: .accessoryRectangular)
}
#endif
