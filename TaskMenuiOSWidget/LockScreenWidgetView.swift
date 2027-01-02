import SwiftUI
import WidgetKit

extension WidgetFamily {
    static var lockScreen: [WidgetFamily] { [.accessoryInline, .accessoryCircular, .accessoryRectangular] }
}

/// The Lock Screen sizes, to read only: the next task above the clock, the
/// number of tasks over the name in the circle, and both with the next tasks
/// in the rectangle.
struct LockScreenWidgetView: View {
    let content: TaskWidgetEntryContent
    let family: WidgetFamily

    private var rows: [TaskWidgetProjectedRow] { content.projection?.rows ?? [] }

    var body: some View {
        switch family {
        case .accessoryInline: inline
        case .accessoryCircular: circular
        default: rectangular
        }
    }

    /// iOS shows one line of text here, whatever the view says.
    private var inline: some View {
        Label(rows.first.map(Self.line) ?? message, systemImage: "checklist")
    }

    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 0) {
                if let count = content.openTaskCount {
                    Text("\(count)").font(.title2.weight(.semibold))
                } else {
                    Image(systemName: "exclamationmark").font(.headline)
                }
                Text(content.listTitle ?? "Tasks").font(.caption2)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .padding(.horizontal, 6)
        }
        .accessibilityElement()
        .accessibilityLabel(circularLabel)
    }

    private var circularLabel: String {
        guard let count = content.openTaskCount else { return message }
        let tasks = count == 1 ? "1 open task" : "\(count) open tasks"
        return content.listTitle.map { "\($0), \(tasks)" } ?? tasks
    }

    private var rectangular: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(heading).font(.headline).widgetAccentable()
            if rows.isEmpty {
                Text(message).lineLimit(2)
            } else {
                ForEach(rows) { row in
                    HStack(spacing: 4) {
                        Image(systemName: "circle").font(.caption2).accessibilityHidden(true)
                        Text(row.task.title)
                    }
                }
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var heading: String {
        let title = content.listTitle ?? "TaskMenu"
        return content.openTaskCount.map { "\(title) · \($0)" } ?? title
    }

    private static func line(_ row: TaskWidgetProjectedRow) -> String {
        row.shortDateText().map { "\(row.task.title) · \($0)" } ?? row.task.title
    }

    /// Instead of tasks.
    private var message: String {
        switch content.status {
        case .live, .stale: content.projection == nil ? "Open TaskMenu" : content.emptyMessage
        case .signedOut: "Sign in to TaskMenu"
        case .listUnavailable, .noCache: "Open TaskMenu"
        }
    }
}
