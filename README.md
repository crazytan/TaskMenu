<p align="center">
  <img src="docs/assets/app-icon.png" alt="TaskMenu app icon" width="128" />
</p>

<h1 align="center">TaskMenu</h1>

<p align="center">
  A free, open-source Google Tasks app for the Mac menu bar.
  <br />
  TaskMenu lets you quickly add tasks, manage subtasks, get reminders for scheduled tasks, and view two lists side by side.
</p>

<p align="center">
  <a href="https://apps.apple.com/app/taskmenu/id6763780237">
    <img alt="Get TaskMenu on the Mac App Store" src="https://img.shields.io/badge/Mac-App%20Store-0D96F6?style=for-the-badge&amp;logo=appstore&amp;logoColor=white" />
  </a>
  <a href="https://github.com/crazytan/TaskMenu/releases/latest">
    <img alt="Download TaskMenu directly for Mac" src="https://img.shields.io/badge/Mac-Direct%20Download-24292F?style=for-the-badge&amp;logo=apple&amp;logoColor=white" />
  </a>
  <a href="#installation">
    <img alt="Install TaskMenu with Homebrew" src="https://img.shields.io/badge/Homebrew-Install-FBB040?style=for-the-badge&amp;logo=homebrew&amp;logoColor=white" />
  </a>
  <img alt="Requires macOS 14.4 or later" src="https://img.shields.io/badge/macOS-14.4%2B-000000?style=for-the-badge&amp;logo=apple&amp;logoColor=white" />
  <img alt="Swift LoC" src="https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Ftokei.kojix2.net%2Fapi%2Fgithub%2Fcrazytan%2FTaskMenu%2Flanguages&amp;query=%24.data.languages.Swift.code&amp;label=swift%20loc&amp;color=orange&amp;style=for-the-badge" />
  <a href="LICENSE">
    <img alt="License: GPLv3" src="https://img.shields.io/badge/license-GPLv3-blue?style=for-the-badge" />
  </a>
</p>

## Why TaskMenu?

TaskMenu keeps your Google Tasks a click away while you work. Open a compact popover from the menu bar, add a task, check off a subtask, or compare two lists side by side. It stays out of the Dock and syncs changes directly with your Google account.

<p align="center">
  <img src="screenshots/task-list.png" alt="TaskMenu task list popover with quick add, scheduled dates, a deadline and notes" width="400" />
  <img src="screenshots/task-detail.png" alt="TaskMenu task editor with formatted notes, a scheduled date, a deadline and subtasks" width="400" />
</p>

## Features

- Menu bar-first design with no Dock icon or main window in normal launches
- Google sign-in with OAuth 2.0 and PKCE
- Quick add, inline filtering, list switching, and refresh from the popover
- Create, edit, complete, and delete Google Tasks, one by one or several at once
- Scheduled dates, deadlines, subtasks, and local reminders for scheduled tasks
- Notes written in Markdown shown formatted, with format buttons, checkboxes you can tick, and checklist progress in the task list
- Clickable web, email and app links in titles and notes
- Secure token storage in the macOS Keychain
- Optional launch at login
- In-app updates in the direct download and Homebrew versions, once a day or when you ask; the Mac App Store updates its own version
- Native Settings window with General, Tasks, Account, Sync and About tabs
- Two lists side by side, each with its own picker, filter, quick add, sort order, and editor
- The number of open tasks beside each list in the list picker
- Create, rename and delete task lists, and move tasks with their subtasks between lists
- Drag-and-drop task reordering and nesting, or Move commands from the right-click menu and keyboard (⌥⌘↑/↓, ⌘]/⌘[), plus sorting by scheduled date or last modified, in either direction
- Optional menu bar count of open tasks or tasks scheduled today, including overdue tasks
- Optional global keyboard shortcut to open and close TaskMenu from any app, and to keep it open if you like
- Keyboard shortcuts: ⌘N to add a task, ⌘F to filter, Space to complete the selected tasks and Delete to delete them, ⌘+ / ⌘− / ⌘0 to change the text size, and ⌘, to open Settings
- Demo mode with sample lists, available before signing in
- Works offline: your saved lists and tasks open without a connection, and your edits wait in a queue until it returns
- Changes that conflict with another device are held for you to review, so nothing is overwritten silently
- Configurable desktop widget for viewing and completing tasks, with live refresh and offline cached content

## Installation

Requires **macOS 14.4 (Sonoma) or later**.

Install with Homebrew by trusting the cask first:

```bash
brew trust --cask crazytan/tap/taskmenu
brew install --cask crazytan/tap/taskmenu
```

Or download the signed and notarized DMG from the [latest GitHub release](https://github.com/crazytan/TaskMenu/releases/latest).

TaskMenu is also on the [Mac App Store](https://apps.apple.com/app/taskmenu/id6763780237). New versions reach GitHub and Homebrew first, so the App Store version can be older and miss some of the features above.

The direct download and Homebrew versions update themselves. If you have 1.8.0 or earlier, install the latest version once first, from the DMG or with `brew upgrade --cask crazytan/tap/taskmenu`.

After opening TaskMenu, sign in with Google or choose **Explore the Demo** to try it without an account.

## Settings Sync

Turn it on in Settings > Sync to keep the same settings on every device signed in to the same Google account. They are plain text in a list named "TaskMenu settings", which TaskMenu hides and Google Tasks shows:

- The list holds only what you changed. Everything else follows the defaults of your version of TaskMenu, so an update can improve a default without touching your choices.
- The "Defaults" task shows all the settings and views TaskMenu comes with, as lines starting with `#`. TaskMenu never reads it.
- To change a view, copy its lines to a new task in the list, without the `#`. To add one, do the same with another name. It shows in the list picker. Delete the task to remove it, or to get the default back.
- Removing a setting's line leaves the setting as it is on your devices.

## Privacy

TaskMenu connects directly to Google for OAuth 2.0 sign-in with PKCE and task sync. Sign-in tokens are stored in the macOS Keychain. There is no TaskMenu account or TaskMenu-operated server storing your tasks, and no third-party analytics SDK.

Reminders for scheduled tasks are local macOS notifications. Apple's MetricKit diagnostics are saved locally and are not uploaded. The optional settings sync keeps the settings and views you changed or added in a list named "TaskMenu settings" in your own Google Tasks. The direct download and Homebrew versions also check taskmenu.crazytan.dev for updates once a day, and download new versions from GitHub; you can turn the automatic check off in Settings. The App Store version has no updater of its own. TaskMenu keeps a copy of your task lists and tasks in its Caches folder so it can open offline; signing out deletes it. Edits made offline are kept in TaskMenu's Application Support folder until they reach Google; signing out deletes them, while an expired session keeps them for the same account's next sign-in. For the desktop widget, TaskMenu also keeps a smaller copy of your tasks in a folder it shares with the widget on your Mac. A task completed in the widget with no connection also waits there, with its title, until Google has it; signing out deletes it.

Read the [privacy policy](https://taskmenu.crazytan.dev/privacy).

## Build From Source

Requires **Xcode 26.4 or later**, **XcodeGen**, and a Google Cloud project with the Google Tasks API enabled.

1. Clone the repository:

   ```bash
   git clone https://github.com/crazytan/TaskMenu.git
   cd TaskMenu
   ```

2. Create or configure a Google Cloud project:

   - Enable the Google Tasks API
   - Create an iOS OAuth client in Google Cloud Console for bundle ID `dev.crazytan.TaskMenu`

3. Copy the example config and add your Google OAuth credentials:

   ```bash
   cp Config.xcconfig.example Config.xcconfig
   ```

   Fill in `GOOGLE_CLIENT_ID`, `GOOGLE_REDIRECT_SCHEME`, and your signing `DEVELOPMENT_TEAM` in `Config.xcconfig`. Keep this file private; it is excluded from Git. See [the release guide](docs/RELEASING.md#one-time-apple-developer-portal-setup-required-before-any-signed-build) for the App Group and Keychain Sharing capabilities needed by the app and widget.

4. Generate the Xcode project:

   ```bash
   xcodegen generate
   ```

5. Open `TaskMenu.xcodeproj` in Xcode and build the app.

## Development

- Swift 6
- AppKit
- XcodeGen-generated Xcode project
- Apple frameworks only, except [Sparkle](https://sparkle-project.org) for updates in the direct download (`project-direct.yml`)
- Strict concurrency enabled
- Builds are stamped with the current git commit by `scripts/stamp_build_metadata.sh` (a scheme build pre-action), and Settings shows it next to the version

Build from the command line with:

```bash
xcodebuild build -project TaskMenu.xcodeproj -scheme TaskMenu \
  -configuration Debug \
  -destination "platform=macOS"
```

Run a focused test slice with:

```bash
xcodebuild test -project TaskMenu.xcodeproj -scheme TaskMenu \
  -configuration Debug \
  -destination "platform=macOS" \
  -only-testing:TaskMenuTests/AppStateTests
```

## FAQ: Google Tasks API Limitations

### Why does TaskMenu not match every feature in the Google Tasks web app?

TaskMenu uses the public Google Tasks API, which is smaller than the Google Tasks and Google Calendar web interfaces. The API can manage task lists and core task fields such as title, notes, completion status, ordering, subtasks, scheduled dates, and deadlines, but not every first-party UI feature is exposed as a public read/write field.

For reference, Google documents the public task resource in the [Tasks API reference](https://developers.google.com/workspace/tasks/reference/rest/v1/tasks), while the web app can also create tasks with features like date/time, repeating schedules, and notifications in [Google Tasks Help](https://support.google.com/tasks/answer/7675838?co=GENIE.Platform%3DDesktop&hl=en).

### Why can I set a date, but not an exact task time?

The date TaskMenu shows as Scheduled is the API's `due` field, which is date-only. Google accepts it as an RFC 3339 timestamp, but discards the time portion when that field is set, and the API cannot read or write the time a task is due. TaskMenu therefore syncs calendar days, not task times. Deadlines are calendar days too, and Google doesn't allow them on repeating tasks.

### Are TaskMenu reminders the same as Google Tasks notifications?

No. Google Tasks and Google Calendar can send their own notifications for tasks, including tasks with a date and time. TaskMenu can only see the date-only value exposed by the API, so its reminders are local macOS notifications scheduled by TaskMenu. They do not create or edit Google Tasks notification settings.

### Can TaskMenu create or edit repeating tasks?

Not currently. Google Tasks and Google Calendar can create repeating tasks, but the public Tasks API task resource does not expose a recurrence rule field that TaskMenu can read and write. Google's API documentation also calls out special restrictions for recurrent tasks in task moves. TaskMenu treats repeating tasks conservatively and does not create or edit repeat schedules.

See Google's [repeating tasks help](https://support.google.com/tasks/answer/12132599?co=GENIE.Platform%3DDesktop&hl=en) and the Tasks API [`move` method](https://developers.google.com/workspace/tasks/reference/rest/v1/tasks/move).

### Why does TaskMenu not show starred tasks or a Starred list?

Stars are available in Google's Tasks UI, but starred status and the Starred smart list are not fields on the public `Task` or `TaskList` resources. Without an official API field, TaskMenu cannot reliably sync, set, or filter starred tasks.

See Google's [starred tasks help](https://support.google.com/tasks/answer/12718779?co=GENIE.Platform%3DDesktop&hl=en).

### What about tasks from Gmail, Docs, Chat, or Keep?

Google's web apps can create tasks from other Workspace products. The Tasks API exposes some of that context as read-only links or assignment metadata, and assigned tasks from Docs or Chat are not returned by default unless an API client explicitly requests them. TaskMenu currently focuses on regular Google Tasks lists and does not request assigned tasks, so some source links, assignment details, and shared-task behaviors may be unavailable or read-only.

See the [`tasks.list` reference](https://developers.google.com/workspace/tasks/reference/rest/v1/tasks/list) and [Tasks API usage limits](https://developers.google.com/workspace/tasks/limits).

## Docs

- [`CHANGELOG.md`](CHANGELOG.md) - version history and unreleased changes
- [`AGENTS.md`](AGENTS.md) - context for coding agents and repository conventions
- [`TaskMenu/README.md`](TaskMenu/README.md) - app architecture, lifecycle, and state flow
- [`TaskMenuWidget/README.md`](TaskMenuWidget/README.md) - widget architecture and shared-source boundaries
- [`TaskMenuTests/README.md`](TaskMenuTests/README.md) - test map and focused test selection
- [`docs/RELEASING.md`](docs/RELEASING.md) - signing, packaging, Homebrew, and App Store distribution

## Support

- Website: [taskmenu.crazytan.dev](https://taskmenu.crazytan.dev/)
- Direct Mac download: [latest GitHub release](https://github.com/crazytan/TaskMenu/releases/latest)
- Mac App Store: [TaskMenu](https://apps.apple.com/app/taskmenu/id6763780237)
- Help: [TaskMenu Support](https://taskmenu.crazytan.dev/support)
- Bugs and feature requests: [GitHub Issues](https://github.com/crazytan/TaskMenu/issues)

## Contributing

Contributions are welcome. Open an issue for a bug or feature request, or submit a pull request with a focused improvement. Follow the [build instructions](#build-from-source) above, start with [`AGENTS.md`](AGENTS.md), and read the folder-local `README.md` closest to the code you are changing.

## License

TaskMenu is GPLv3 licensed. See [`LICENSE`](LICENSE) for details.

## Star History

[![Star History Chart](https://api.star-history.com/svg?repos=crazytan/TaskMenu&type=Date)](https://www.star-history.com/#crazytan/TaskMenu&Date)
