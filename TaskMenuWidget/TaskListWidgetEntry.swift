import Foundation
import WidgetKit

/// One timeline entry: WidgetKit's per-render `date`, the family it was
/// rendered for (row budget already applied to `content.projection`), and
/// the pure `TaskWidgetEntryContent` `TaskListWidgetProvider`/
/// `TaskWidgetTimelineLoader` decided on.
struct TaskListWidgetEntry: TimelineEntry {
    let date: Date
    let family: WidgetFamily
    let content: TaskWidgetEntryContent
    /// The list or view beside it, in an Extra Large widget set to show two.
    var secondContent: TaskWidgetEntryContent? = nil
    /// For both of them.
    var textSize = WidgetTextSize.standard

    /// `TaskListWidgetProvider.placeholder(in:)`: fictional sample content,
    /// faithful to `family`, with no I/O.
    static func placeholder(family: WidgetFamily) -> TaskListWidgetEntry {
        let rowBudget = TaskListWidgetProvider.rowBudget(for: family)
        #if os(iOS)
        // What a new widget shows there.
        let content = TaskWidgetEntryContent.todaySample(rowBudget: rowBudget)
        #else
        let content = TaskWidgetEntryContent.placeholderSample(rowBudget: rowBudget)
        #endif
        return TaskListWidgetEntry(date: Date(), family: family, content: content)
    }
}
