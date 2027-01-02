import Foundation

/// The widget's views as TaskMenu comes with them. The widget has neither the
/// settings list nor the code that reads it, so it can't take them from
/// `Resources/DefaultViews.txt` as the app does. `FixedViewTests` checks that
/// both say the same.
enum TaskWidgetBuiltInViews {
    static func view(withID id: UUID) -> SavedView? {
        switch FixedView(id: id) {
        case .today: view(id, "Today", .dueToday, .dueDate)
        case .scheduled: view(id, "Scheduled", .scheduled, .dueDate)
        case .all: view(id, "All", .open, .byList)
        // Not in the widget.
        case .completed, nil: nil
        }
    }

    private static func view(_ id: UUID, _ name: String, _ show: SavedViewFilter, _ sort: SavedViewSort) -> SavedView {
        SavedView(
            id: id, name: name, members: [], searchText: "", showsCompleted: false, sort: sort,
            defaultListID: nil, show: show, includesEveryAccount: true
        )
    }
}
