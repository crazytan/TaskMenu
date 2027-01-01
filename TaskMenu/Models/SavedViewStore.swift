import Foundation

/// Saved views in the app's preferences.
enum SavedViewStore {
    static func load(from userDefaults: UserDefaults) -> [SavedView] {
        guard let data = userDefaults.data(forKey: Constants.UserDefaults.savedViewsKey) else { return [] }
        return (try? JSONDecoder().decode([SavedView].self, from: data)) ?? []
    }

    static func save(_ views: [SavedView], to userDefaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(views) else { return }
        userDefaults.set(data, forKey: Constants.UserDefaults.savedViewsKey)
    }
}
