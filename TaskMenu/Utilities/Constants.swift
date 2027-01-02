import Foundation

enum Constants {
    /// Forwards to `SharedConstants`, which is extension-safe and shared
    /// with `TaskMenuWidget`. Kept here so existing call sites and tests
    /// referencing `Constants.googleClientId` are unaffected.
    static let googleClientId = SharedConstants.googleClientId
    static let googleRedirectScheme: String = {
        if let scheme = Bundle.main.object(forInfoDictionaryKey: "GOOGLE_REDIRECT_SCHEME") as? String,
           !scheme.isEmpty,
           !scheme.hasPrefix("$(") {
            return scheme
        }

        let suffix = ".apps.googleusercontent.com"
        guard googleClientId.hasSuffix(suffix) else {
            fatalError("GOOGLE_REDIRECT_SCHEME not set. Add it to Config.xcconfig or use a Google OAuth client ID ending in .apps.googleusercontent.com.")
        }
        return "com.googleusercontent.apps.\(googleClientId.dropLast(suffix.count))"
    }()
    static let googleAuthURL = "https://accounts.google.com/o/oauth2/v2/auth"
    static let googleTokenURL = SharedConstants.googleTokenURL
    static let googleRevocationURL = "https://oauth2.googleapis.com/revoke"
    static let googleUserInfoURL = "https://openidconnect.googleapis.com/v1/userinfo"
    static let googleTasksBaseURL = SharedConstants.googleTasksBaseURL
    static let googleTasksScope = SharedConstants.googleTasksScope
    static let googleAuthScopes = [
        "openid",
        "email",
        googleTasksScope,
    ].joined(separator: " ")
    static let googleRedirectPath = "/oauth2redirect"
    static let googleRedirectURI = "\(googleRedirectScheme):\(googleRedirectPath)"
    static let supportURL = URL(string: "https://taskmenu.crazytan.dev/support")!
    static let privacyURL = URL(string: "https://taskmenu.crazytan.dev/privacy")!

    enum Keychain {
        static let service = SharedConstants.Keychain.service
        static let accessTokenKey = SharedConstants.Keychain.accessTokenKey
        static let refreshTokenKey = SharedConstants.Keychain.refreshTokenKey
        static let expirationKey = SharedConstants.Keychain.expirationKey
        static let accountProfileKey = SharedConstants.Keychain.accountProfileKey
    }

    enum UserDefaults {
        static let dueDateNotificationsEnabledKey = "dueDateNotificationsEnabled"
        /// Primary pane's sort order. Named without a pane prefix because it
        /// predates panes, so an existing preference keeps working.
        static let taskSortOrderKey = "taskSortOrder"
        static let secondaryTaskSortOrderKey = "secondaryTaskSortOrder"
        /// Whether each pane's sort runs backwards.
        static let taskSortReversedKey = "taskSortReversed"
        static let secondaryTaskSortReversedKey = "secondaryTaskSortReversed"
        static let menuBarCounterModeKey = "menuBarCounterMode"
        /// `GlobalShortcut` as JSON; absent while there is none.
        static let globalShortcutKey = "globalShortcut"
        /// What the shortcut opens stays open until it is closed on purpose.
        static let shortcutKeepsPopoverOpenKey = "shortcutKeepsPopoverOpen"
        static let reduceTransparencyKey = "reduceTransparency"
        static let sideBySideListsEnabledKey = "sideBySideListsEnabled"
        /// The popover's size as dragged, width and height: with one list, and
        /// with two side by side.
        static let popoverSizeKey = "popoverSize"
        static let sideBySidePopoverSizeKey = "sideBySidePopoverSize"
        /// The popover stays open until it is unpinned.
        static let popoverPinnedKey = "popoverPinned"
        static let notesPreviewEnabledKey = "notesPreviewEnabled"
        static let markdownNotesEnabledKey = "markdownNotesEnabled"
        /// Text size of the task lists and editor, a scale of the normal size.
        static let taskTextScaleKey = "taskTextScale"
        /// Last list each pane showed, restored on launch when it still exists.
        static let primarySelectedListIdKey = "primarySelectedListId"
        static let secondarySelectedListIdKey = "secondarySelectedListId"
        /// The widget's default list while the first pane shows a view.
        static let widgetListIdKey = "widgetListId"
        /// Views from the settings list (`SavedViewStore`).
        static let savedViewsKey = "savedViews"
        /// What this device last synced, while the settings sync is on.
        static let settingsSyncKey = "settingsSync"
        /// Why the settings sync turned itself off.
        static let settingsSyncNoteKey = "settingsSyncNote"
        /// False until a device new to TaskMenu has the settings sync on or
        /// declined it.
        static let settingsSyncDecidedKey = "settingsSyncDecided"
        /// The list for tasks added in a view.
        static let newTaskListIDKey = "newTaskListID"
        /// Each account's short name, color and icon (`AccountAppearanceStore`).
        static let accountAppearancesKey = "accountAppearances"
        /// The one-time thank-you card (`SupportCard`).
        static let supportCardFirstUseKey = "supportCardFirstUse"
        static let supportCardCompletionsKey = "supportCardCompletions"
        static let supportCardAnsweredKey = "supportCardAnswered"
    }

    enum Notifications {
        static let dueDateIdentifierPrefix = "dev.crazytan.TaskMenu.dueDate"
    }
}
