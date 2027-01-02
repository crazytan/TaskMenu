# Utilities

Utilities are shared low-level helpers. Keep this folder dependency-light and avoid adding app-state or UI ownership here.

## Files

- `Constants.swift` - Google OAuth/API/userinfo URLs and scopes, GitHub release URL, Keychain keys, UserDefaults keys, notification identifier prefix, and plist-backed OAuth config. App-only (not in the `TaskMenuWidget` target); the members it shares with the widget forward to `SharedConstants`.
- `SharedConstants.swift` - the extension-safe subset of the above: `googleClientId`, `googleTokenURL`, `googleTasksBaseURL`, `googleTasksScope`, the `Keychain` key names, and the resolved `appGroupIdentifier`/`keychainAccessGroup` (read from the `APP_GROUP_IDENTIFIER`/`KEYCHAIN_ACCESS_GROUP` Info.plist build settings, `nil` when unset/unsigned). Compiles into both `TaskMenu` and `TaskMenuWidget`; see `TaskMenu/WidgetSupport/README.md`. `Constants` forwards its matching members here rather than duplicating them, so existing call sites are unaffected.
- `DateFormatting.swift` - RFC 3339 parsing, Google Tasks due-date formatting, display strings, and relative date labels, also short ones ("Dec 19").

## Constants

- `GOOGLE_CLIENT_ID` and `GOOGLE_REDIRECT_SCHEME` come from `Info.plist`, which gets values from `Config.xcconfig`. Read them with `SharedConstants.buildSetting(_:)`, because the Linux app has no `Info.plist`.
- `googleRedirectScheme` can derive the custom scheme from an iOS OAuth client ID ending in `.apps.googleusercontent.com`.
- `googleAuthScopes` includes OpenID Connect email scope plus Google Tasks access so settings can show the signed-in Google account email.
- Keep Keychain service/key names stable unless you are intentionally migrating stored credentials or signed-in account display metadata.
- Add new UserDefaults keys under `Constants.UserDefaults` and cover default behavior in `AppStateTests` or the nearest behavior suite.
- Preference defaults also use `dueDateNotificationsEnabledKey` and the per-pane sort keys `taskSortOrderKey` (primary, named without a prefix because it predates panes) and `secondaryTaskSortOrderKey` (raw `TaskSortOrder` string, defaults to `myOrder`; unknown values fall back to it).
- `menuBarCounterModeKey` stores `MenuBarCounterMode.rawValue` (`off` / `openTasks` / `dueToday`); unknown values fall back to Off.
- `taskTextScaleKey` stores the text size of the task lists and editor as a scale (1 is normal).
- `reduceTransparencyKey` stores the solid popover background preference (off by default).
- `sideBySideListsEnabledKey` backs the two-pane popover preference (`AppState.sideBySideListsEnabled`, off by default); covered in `SideBySidePanesTests`.
- `popoverSizeKey` and `sideBySidePopoverSizeKey` hold the size the user dragged the popover to, as `[width, height]`, for one and for two panes, with the same height in both; covered in `PopoverResizingTests`.
- `primarySelectedListIdKey` and `secondarySelectedListIdKey` remember the list each pane showed. They are restored in `AppState.init` and validated by `reconcilePaneSelections()` once the account's lists load, so an id for a deleted list is dropped rather than shown.

## Date Formatting

- Google Tasks due dates represent calendar days, not user-visible times.
- Encode due dates as `yyyy-MM-ddT00:00:00.000Z`.
- Parse Google due dates in UTC, then return the matching local calendar start-of-day.
- Keep tests for timezone-sensitive and relative-date behavior whenever changing this file.
