import Foundation

/// Stands in for the app's `SettingsDefaults`, which `FixedView` asks for its
/// views.
enum SettingsDefaults {
    static func view(withID id: UUID) -> SavedView? { TaskWidgetBuiltInViews.view(withID: id) }
}
