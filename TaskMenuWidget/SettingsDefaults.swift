import Foundation

/// Stands in for the app's `SettingsDefaults`, which `FixedView` asks for its
/// views: the widget has neither the settings list nor the code that reads it.
/// Must say the same as `TaskMenu/Resources/DefaultViews.txt`.
enum SettingsDefaults {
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
