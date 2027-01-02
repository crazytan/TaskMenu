# AGENTS.md

Entry point for coding agents working on TaskMenu. Keep this file short and repo-wide; put folder-specific implementation notes in the nearest `README.md`.

## Project Snapshot

- Native macOS menu bar app for Google Tasks, and an iPhone and iPad app over the same code.
- Swift 6, AppKit UI, macOS 14.4+, `@Observable`, strict concurrency.
- XcodeGen build graph targeting Xcode 26.4 project settings: edit `project.yml`, then regenerate `TaskMenu.xcodeproj`.
- Targets: `TaskMenu`, `TaskMenuWidget` and `TaskMenuTests` for the Mac, `TaskMenuiOS` (SwiftUI, iOS 17.4+), `TaskMenuiOSWidget` and `TaskMenuiOSTests` for iPhone and iPad. The iOS app takes every file in `Models/`, `Services/`, `Utilities/` and `WidgetSupport/` except those excluded in `project.yml`.
- Two XcodeGen specs: `project.yml` makes the checked-in `TaskMenu.xcodeproj` (development and the Mac App Store, no updater), and `project-direct.yml` adds Sparkle and `DIRECT_DOWNLOAD_BUILD` and makes the gitignored `TaskMenuDirect.xcodeproj` (the DMG). App Review guideline 2.4.5(vii) forbids an updater in the App Store build, so update code stays behind `#if DIRECT_DOWNLOAD_BUILD`.
- The Linux app lives in its own repository, with this one as a submodule, and compiles the shared files too. In those, put Apple-only code behind `#if os(macOS)` or `#if os(iOS)`, not a bare `#else`. That repository brings small stand-ins for the Apple frameworks they import, and what they expect under `#if os(Linux)`: `InstalledConfig`, `TaskMenuMetrics.minimumPopoverSize(sideBySide:)` and `DefaultViews.txt` built into the program.
- Configurations: `Debug`, `Release` (direct-download DMG), and `AppStore`. Only `AppStore` defines `APP_STORE_BUILD`.
- Tips: both versions have the same Support window. `DIRECT_DOWNLOAD_BUILD` makes it link to Buy Me a Coffee; without it, tips are In-App Purchases (guideline 3.1.1) and StoreKit is linked. Changes near updates or tips must keep both variants building; see `docs/RELEASING.md`.
- App shape: no Dock icon and no main app window; UI is presented from an AppKit status item popover.
- External surface area: Google OAuth 2.0 with PKCE, Google Tasks REST API, Keychain token storage, UserNotifications for due-date reminders, Sparkle updates in the direct download, In-App Purchase tips in the App Store version, MetricKit payload persistence.

## Open The Local Doc First

- `TaskMenu/README.md` - app-target map, lifecycle, and state flow.
- `TaskMenu/Models/README.md` - app state, Google models, ordering, search, and mutation rules.
- `TaskMenu/Services/README.md` - OAuth, Google Tasks API, keychain, notification, MetricKit, update checks, and service-injection guidance.
- `TaskMenu/Views/README.md` - popover UI ownership, task-list interactions, settings, and view-testable helpers.
- `TaskMenu/Utilities/README.md` - constants, OAuth config values, and date formatting expectations.
- `TaskMenu/Resources/README.md` - Info.plist, entitlements, URL schemes, app icons, and generated asset notes.
- `TaskMenuiOS/README.md` - the iPhone and iPad app: screens, launch code, testing switches.
- `TaskMenuiOSWidget/README.md` - its widget.
- `TaskMenuiOSTests/README.md` - its tests.
- `TaskMenuTests/README.md` - unit-test map, test doubles, and focused test selection.
- `AppStorePreviews/README.md` - generated marketing/App Store preview assets.

## Repo-Wide Rules

### Coding Style

- Use Swift concurrency APIs that compile with `SWIFT_STRICT_CONCURRENCY: complete`.
- Keep `AppState` on the main actor and make view-facing mutations flow through it unless a folder README names a narrower owner.
- Keep network and token operations in services; views should call `AppState` methods, not Google APIs directly.
- Keep models `Codable` and `Sendable`.
- Prefer Apple frameworks and SF Symbols. Do not add package dependencies without a strong reason. Sparkle, in the direct download only, is the one exception.
- Avoid force unwraps on network, OAuth, keychain, notification, or plist-derived data.

### Workflows

- Put temporary agent artifacts such as handoff specs, investigation notes, scratch scripts, and build logs under `scratch/`; it is gitignored and must not contain files intended to ship.
- If you add, remove, rename, or retarget source files, update `project.yml` and run `xcodegen generate`.
- When files are added or deleted, update the corresponding folder-local `README.md` in the same change so its file map and ownership notes stay current.
- Keep `TaskMenu.xcodeproj` generated; do not hand-edit it.
- Do not commit `Config.xcconfig`; it contains local OAuth and signing values. `BuildConfig.xcconfig` is the committed entry point that includes it, plus the generated `BuildMetadata.xcconfig` git-commit stamp.
- Preserve the menu-bar-only behavior for app launches.
- Update `CHANGELOG.md` before committing feature or bug-fix work, under `## Unreleased` when present.

### Version Control Notes

- Default to the current branch. When explicitly asked to commit/push, commit a focused logical change and push directly to `main`.
- Do not create a feature branch or pull request unless the user asks.

## Build And Test

```bash
xcodegen generate

xcodebuild build -project TaskMenu.xcodeproj -scheme TaskMenu \
  -configuration Debug \
  -destination "platform=macOS"

xcodebuild test -project TaskMenu.xcodeproj -scheme TaskMenu \
  -configuration Debug \
  -destination "platform=macOS" \
  -only-testing:TaskMenuTests/AppStateTests

xcodebuild build -project TaskMenu.xcodeproj -scheme "TaskMenu (App Store)" \
  -configuration AppStore \
  -destination "platform=macOS"

# The iPhone and iPad app. Needed when a change touches TaskMenuiOS, TaskMenuWidget or the folders they share.
xcodebuild test -project TaskMenu.xcodeproj -scheme TaskMenuiOS \
  -destination "platform=iOS Simulator,name=<an installed iPhone>"

# The direct download, with Sparkle. Needed when a change touches updates.
xcodegen generate --spec project-direct.yml
xcodebuild build -project TaskMenuDirect.xcodeproj -scheme TaskMenu \
  -configuration Debug \
  -destination "platform=macOS"
```

- Don't point both projects at one `-derivedDataPath`: a Sparkle.framework left over from the direct build ends up in the other app.
- When verifying a fix or new feature, run only the minimal relevant `-only-testing:` slice.
- OAuth-enabled app launches require a local `Config.xcconfig` copied from `Config.xcconfig.example` with `GOOGLE_CLIENT_ID` and `GOOGLE_REDIRECT_SCHEME`.

## UI Tasks (Agent Self-Verification)

To see and verify UI changes without credentials, launch the app with `--testing-window` argument.
Remember to always run the full UI verification loop first before working on any changes to discover
any issues early (e.g., macOS permission issues).

- The task UI opens in a regular window (signed-in state, seeded fake tasks) instead of the menu bar popover.
- Seeded data covers five lists: "Seeded Tasks" (subtasks, completed section, delete target, a title and notes with clickable links, notes previews on a parent, a subtask and a completed task, and "Prepare launch review" with Markdown notes: heading, bold, checklist, code, link, quote), "Due Dates" (overdue/today/tomorrow/future due dates on parents and subtasks, plus standalone due-today (with a note long enough to truncate, or to wrap in a wider popover) and undated roots so "Sort by" → "Scheduled" visibly reorders it; also rows with a later, tomorrow, today, passed or only a deadline, and one that refuses a deadline the way Google does on repeating tasks), "Long Subtasks" (a parent with 12 subtasks for scroll behavior), "Empty List" (empty state), and "All Completed" (`seeded-completed`, no open tasks above the Completed section). Switch lists with the picker at the top.
- Adding `--signed-out` starts on the sign-in screen instead of a seeded signed-in state, which is how to reach the "Explore the Demo" button and exercise demo mode.
- Adding `--demo` opens directly in demo mode on the realistic sample lists (Today/Work/Personal). This is the state the App Store preview sources are captured from.
- Adding `--view <today|scheduled|all|completed>` opens on that view. With `--accounts 2` it mixes both accounts' tasks.
- Adding `--side-by-side` starts with the two-pane layout on; `--secondary-list <id>` picks the right pane's seeded list.
- Adding `--popover-size <width>x<height>` (e.g. `--popover-size 480x640`) opens at that size, as if the popover's edges had been dragged; 320x480 (641x480 with two lists) is the smallest. The window's edges can be dragged like the popover's.
- Adding `--list <id>` (e.g. `--list seeded-due-dates`) switches to that seeded list after the first load, and `--sort-due-date` (or `--sort-last-modified`) starts with the list sorted by due date (or last modified), and `--sort-reversed` reverses it, so sort screenshots need no clicking. The "Due Dates" list's roots carry varied `updated` times so "Last modified" visibly reorders it, and fake edits stamp `updated` like Google does.
- Adding `--solid` turns on Reduce transparency, so a screenshot isn't tinted by the wallpaper, and `--dark` shows the dark look without changing the Mac's setting. Both work with `--capture`.
- Adding `--announce-window` prints the window's number for `screencapture -l`. `python3 AppStorePreviews/screenshot_tour.py` uses it to photograph every main screen in one go.
- Adding `--text-size <percent>` (e.g. `--text-size 130`) starts at that text size, or the closest step.
- The built-in views are text in `TaskMenu/Resources/DefaultViews.txt`; after changing a default setting or view, raise `SettingsDefaults.version`.
- Everything is in memory: no Keychain access, no Google credentials, no network, no notifications, no update checks, no login-item registration (the Settings "Launch at login" switch flips an in-memory fake), no persisted defaults. Task mutations (add, add subtask, edit, complete, delete) creating a list from the picker's "New List…" item, and renaming or deleting the list shown from the same picker work against the fake API and reset on relaunch. The fake refuses to delete the first list ("Seeded Tasks") the way Google refuses the default list, so its Delete item is greyed out.
- Adding `--settings <pane>` also opens Settings on that pane (`general`, `tasks`, `account`, `sync` or `about`).
- Adding `--accounts 2` signs in to two fake accounts (`work@example.com` has "Projects" and "Team"), so the grouped list picker and Settings > Account with several accounts show; Add Account… there adds a third without opening Google. `--expired-account` has the second one's sign-in refused. `--accounts 1` starts with one account and the Add Account… row.
- Adding `--settings-sync` (implies `--accounts 2`) joins settings shared by "another device": a "TaskMenu settings" list with a view and one mistyped line. Add `--settings sync` to see the tab. `--view-clash` adds a view here with the synced one's name, so the popover asks which to keep. `--sync-question` (implies `--accounts 2`) asks a new device's one question about the settings sync.
- Adding `--support` opens the Support window with made-up prices, and `--tips <offline|pending|fails|cancelled>` picks what goes wrong; without it a tip goes through. `--support-card` shows the one-time thank-you card in the list.
- Adding `--offline` opens on the seeded lists restored from a saved task cache (saved 25 minutes earlier) with every Google call failing like a lost connection, so the "Offline. Showing tasks saved at …" strip shows.
- Adding `--other-account-edits` signs in as a second account while a first one left three unsent edits, so the "Delete 3 unsynced changes?" question shows.
- Adding `--offline-queue` loads the seeded lists, cuts the fake network and makes three edits, so the "Offline. 3 changes will sync…" strip shows. A Go Online / Go Offline button in the window's title bar flips the fake network (writes take 0.7 s, so the sync progress bar is visible). Adding `--conflict` also changes one edited task "on another device", so going online ends on the conflict Review strip.

To try offline mode on a real Google account without turning off Wi-Fi, use a Debug build: Settings > General has a Force Offline switch (`AppState.forcesOffline`, compiled only under `#if DEBUG`, not saved across launches). While it is on TaskMenu treats the network path as down, so edits queue and nothing is sent; turning it off acts like the connection returning and starts the sync. Release and AppStore builds do not contain it.
- Take screenshots with `screencapture` to inspect rendering, then kill the process when done.
- Fakes live in `TaskMenu/Testing/TestingWindowFakes.swift` (`TestingWindowTasksAPI` and friends), shared with the iOS app; extend the seeded data there if a UI state you need is missing.

## Security And Privacy Reminders

- OAuth refresh/access tokens belong in Keychain only.
- Keep sandbox and hardened-runtime settings intact.
- Network access should stay limited to explicit product features: Google OAuth, Google Tasks, token revocation, in the direct download only, Sparkle's daily update check and downloads, which send no account or task data, and in the App Store version only, StoreKit for tips.
- MetricKit payloads are currently persisted locally; do not add upload behavior without explicit opt-in and a reviewed privacy path.
