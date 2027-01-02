# Changelog

## Unreleased

### Added
- **TaskMenu for iPhone and iPad** — a first version, not released yet: sign in with Google, see the lists of all your accounts, tick tasks and search a list. Add and rename tasks right in the list, with a date, deadline and notes; swipe to indent or delete; sort, drag and move them to another list. Details shows everything about a task, with its subtasks and its notes formatted as Markdown: tap a checkbox to tick it, or the notes to type, with format buttons above the keyboard. Long notes show about eight lines, then Show More. The circle beside the title marks the open task done and saves what you typed, and a second tap undoes it. Links open with a tap. New Task is a + beside search, in one frosted row at the bottom on iPhone (iOS 26 and later) and at the top on iPad. The row shrinks to a small pill while you scroll down and is back when you scroll up; the pill still adds and searches. On iPad the top row moves out of the way in the same way and leaves only the list's name, as in Safari. A widget for the Home Screen and the Lock Screen shows Today, Scheduled, All or one list, and you can tick tasks in it. Its text follows the device's text size, or the one you choose in Edit Widget. The app opens on the tasks it saved last when there's no connection. A line under the title says when Google can't be reached and how old the tasks are, and Review settles a change that clashes with one made elsewhere. Tasks with a scheduled date get a reminder at 9:00 that day, from every list, and tapping it opens the task. The list on screen is checked every minute. When iOS allows it, the app refreshes in the background, so tasks added elsewhere get their reminder too.
- **Today, Scheduled, All and Completed on iPhone and iPad** — four tiles on the first screen, above your lists, with the number of open tasks. Search there looks in every list of every account. Settings has the list that tasks added in a view go to.
- **On iPad** — the lists stay in a sidebar. Every task has an ⓘ at the end of its row, which opens its details in place of the list. Select several tasks to mark them done, move or delete them. With a keyboard, the arrow keys, Space, Return and Delete work on tasks, and ⌘ shows the other keys.
- **Several Google accounts** — add accounts in Settings > Account and see all their lists in one picker, grouped by account, or side by side. New lists go to the account you choose, and the menu bar count and reminders cover every account. Change the order, choose the default account, which gets the tasks you add in Today and Scheduled, or remove one account and keep the others. If one account has to sign in again, only its lists are hidden. Changes made offline are kept for each account. Tasks can't be moved between accounts, because Google doesn't allow it.
- **Settings sync** (optional) — turn it on in Settings > Sync to keep the same settings on every device signed in to the same Google account: notes in the task list, Markdown, menu bar count, text size, transparency and automatic update checks. They are kept as text in a list named "TaskMenu settings" in your own Google Tasks, which TaskMenu hides and Google's own apps show. Changes made offline are sent later. A device new to TaskMenu asks once, or joins if your account already has synced settings. The list holds only what you changed, so updates can still improve the defaults you left alone, and its "Defaults" task shows what those are. Views written in that list show in the list picker below the four built-in ones, and the built-in ones can be changed there.
- **Reminders for every list** — with scheduled task notifications on, reminders now come from every list, not only the lists on screen. With the menu bar count off, TaskMenu checks the lists every 15 minutes for them. Clicking a reminder opens its task. With several accounts it also names the account.
- **A date while adding a task** — start typing in the add-task field and a calendar button appears. It sets the day the task is scheduled for: Today, Tomorrow, Next Week or any date. Return adds the task as before.
- **Today, Scheduled, All and Completed** — four views at the top of the list picker that show the tasks of all your lists together, from every account, with the number of open tasks. Today also has what is overdue. Scheduled goes by day, All by list, and Completed shows the 200 latest, with Show Older for the rest. Tasks added in Today or Scheduled go to your default list with today's date. Completing, editing and deleting work as in the task's own list, offline too.
- **Views and every account in the widget** — Edit Widget has a Show menu with Today, Scheduled and All, then the lists of each account. Today, Scheduled and All have the tasks of every account, and Complete ticks each task in its own list. Widgets you already have keep their list.
- **Resizable popover** — drag the sides, the bottom or a bottom corner to make it bigger. It stays under its icon and remembers its size, with a width of its own for two lists side by side. The lists and the task editor use the new width. Reset in Settings > Tasks brings the usual size back.
- **Pin the popover open** — with the pin in its header on, the popover stays under its icon when you click in another app or open Settings or Support, until you turn the pin off. Clicking the icon or pressing the keyboard shortcut still closes and opens it, and TaskMenu remembers the pin.
- **Support TaskMenu** — a window for leaving a tip, in the "…" menu and in Settings › About. The Mac App Store version now has tips too, as three one-time In-App Purchases. The direct download and Homebrew versions open Buy Me a Coffee. Tips unlock nothing. After 50 completed tasks and two weeks, a card under the list mentions it once and never returns after you answer. The count stays on your Mac.
- **Text size** — make the text of your task lists and the task editor bigger or smaller, from 80% to 150%, with ⌘+, ⌘− and ⌘0 or in Settings > Tasks. It is remembered, and the widget keeps its own size.
- **Select several tasks** — ⌘-click, ⇧-click or ⌘A in the list, then mark them all done, move them to another list or delete them, from the bar that shows at the bottom or with a right-click.
- **Space and Delete in the list** — with tasks selected, Space marks them done, or not done, and Delete deletes them after asking. The next task is then selected.
- **Global keyboard shortcut** — open and close TaskMenu from any app, with the cursor ready for a new task. Record the keys you want in Settings > General. There is no shortcut until you do. With "Keep open when opened with the shortcut" on, what it opens stays open when you click elsewhere, without changing the pin.
- **Longer notes previews** — a wider list shows more of a task's notes under its title: up to two lines from 400 points, up to three from 560. At the usual size it stays one line.
- **Mark a task done while you edit it** — the open task has its circle beside its title: a click saves what you typed and marks the task done, and a second click undoes it, with the subtasks it ticked.
- **Open tasks per list** — the list picker shows how many open tasks each list has, subtasks included.
- **Extra Large widget** — a wide desktop widget that shows a long list in two columns, keeping a task and its subtasks together when they fit.

### Changed
- While the popover is open, the lists on screen are checked every minute for changes made on your other devices. Before, they were only checked when you opened it, or every 5 minutes with the menu bar count on. A pinned popover you are not using is checked every 5 minutes, and not while the screen is off.
- Right-click > Delete on a task asks before deleting it, like the trash button in the editor.
- **Shorter "…" menu** — it now has only Settings, Support TaskMenu and Quit. To leave your account, use Disconnect in Settings > Account. To leave the demo, use Exit Demo at the top of the list.
- **The widget ticks at once** — clicking a circle in the desktop widget fills it right away, while the task is sent to Google. If that fails, it opens again.
- **Completing a task shows the tick** — a clicked circle fills at once and the task keeps its place for half a second before it moves, instead of leaving the list right away. A second click in that time undoes it, subtasks included.
- Sign-ins are now stored per account. You stay signed in.
- When the popover is open on another desktop, one click on the icon brings it to this one.
- In the task editor, × takes the place of Done: it saves and closes, and Back in a subtask saves too. “Done” looked like marking the task done.
- TaskMenu asks before it drops something you typed. Escape closes an unchanged task at once and otherwise asks first, and so it does in the add-task, subtask and list name fields.

### Fixed
- A task added offline gets only one reminder. It could remind twice once Google had the task.
- What you type in a task while it is still being saved is saved too, and so is a subtask you were still typing when you close the task. If Google refuses a change, the task stays open with your text.
- A list name or subtask you were still typing when the popover closed, or when you sorted or searched, is still there when you come back.
- With no connection, completing a task in the desktop widget no longer takes about 7 seconds. The widget checks for a network first instead of waiting for an old connection to fail.
- A task that Google refuses to add goes back in the add-task field instead of being lost.
- In the calendar, clicking a grey day of the month before or after chooses that day instead of the date chosen before. After you turn to another month, it turns to that day's month and stays open.
- Switching lists right after adding or changing a task no longer leaves the new list empty or out of date until the next refresh.
- Signing out while TaskMenu is still asking Google for your account's email no longer leaves that email in the Keychain.
- Google's answers, with your tasks in them, are no longer kept in a system cache that signing out didn't empty. Copies left by earlier versions are deleted when TaskMenu starts.
- The widget has the display name the Mac App Store requires. The App Store build of 1.9.0 already includes this.
- Signing out while TaskMenu is renewing its access to Google no longer leaves a token in the Keychain. The same goes for the widget.
- Switching between one and two lists side by side keeps what you typed in the add-task fields, and any task you have open.
- Dates and links are readable on a selected task: they turn white on the blue instead of staying red, orange or blue.
- Making the popover wide and narrow again no longer shortens dates to a letter or two. A long title is cut off instead.
- Clicking the menu bar icon again right after closing the popover opens it. That click used to be lost while the popover was still fading out.
- Opening the popover again with a task open puts the keyboard back where it was in that task. Typing used to go into the hidden add-task field.

## v1.9.0 (2026-12-28)

### Added
- **Work offline** — add, edit, complete, reorder, move and delete tasks with no connection, and create lists. Changes show at once, are kept if you quit, and are sent to Google when you're back online. Each waiting task is marked, and a strip under the list says how many are waiting. Completing a task in the widget works offline too. Renaming and deleting a list still need a connection.
- **Review conflicting changes** — if a task was also changed or deleted on another device, TaskMenu asks before sending yours. Choose Keep Mine or Keep Google's for each one. Keep Mine sends only what you changed.
- **Deadlines** — set the day a task has to be done by, next to the day it is scheduled for. Task rows show it with a flag, in orange when it is today or tomorrow and in red once it has passed. Sorting, reminders and the menu bar count still follow the scheduled date. Google doesn't allow deadlines on repeating tasks.
- **Markdown in notes** — bold, italic, headings, lists, checklists, links, quotes and code show formatted, with a View / Edit switch in the task editor. The list shows checklist progress. Notes are saved to Google exactly as you type them, and you can turn formatting off in Settings.

### Changed
- **Updates install themselves** in the direct download and Homebrew versions, from this release on. TaskMenu shows what's new, then downloads, installs and relaunches for you, or does it on its own if you choose. If you turned off automatic update checks, they stay off. The App Store still updates its own version.
- **"Due date" is now "Scheduled"**, to tell the day you plan to do a task from its deadline.
- **New Settings window** with General, Tasks, Account and About tabs. Your settings are kept. Two lists side by side is now turned on and off only with the button beside Refresh.
- **Rename List… and Delete List…** moved from the "…" menu to the list picker.
- **Delete Task** is now a trash button beside Done in the task editor, and asks first.
- Signing out with unsynced changes asks first, and offers to sync them before signing out.
- Questions, such as deleting a list or opening an app link, now appear inside the popover instead of in a separate window.

### Fixed
- With two lists side by side, opening or closing a task slides within its own list instead of across the other one.
- Text fields, the date panel and Settings boxes have a light outline again instead of a near-black one.
- A list with no open tasks no longer shows two lines above its completed tasks.

Thanks to @nijaba, who contributed offline editing, deadlines, Markdown notes, and the new list menu and in-popover questions.

## v1.8.0 (2026-12-20)

### Added
- **Open with your tasks when offline** — TaskMenu saves your lists and tasks on your Mac and shows them as soon as it launches, before Google answers. With no connection, the saved tasks stay on screen, read-only, with a note saying when they were saved. Each list can be edited again once its tasks have been refreshed from Google. Signing out deletes the saved copy.
- **Rename and delete task lists** from the "…" menu. Delete first shows how many tasks the list holds, completed ones included, and asks for confirmation. Google doesn't allow deleting the default list, so its Delete item is greyed out.
- **Move tasks without dragging** — in My order, right-click an open task for Move Up, Move Down, Move to Top, Move to Bottom, and Make Subtask (or Move Out of Parent on a subtask). With a row selected, press ⌥⌘↑/⌥⌘↓ to move it up or down, ⇧⌥⌘↑/⇧⌥⌘↓ to move it to the top or bottom, ⌘] to make it a subtask, and ⌘[ to move it out of its parent.
- **Edit subtasks from the parent task** — click a subtask in a task's edit screen to open its own editor; Back returns to the parent task.
- **Clickable links** — web and email addresses in a task's title or notes open in your browser or mail app.
- **App links** — links such as `claude://`, `slack://`, `zoommtg://`, `notion://`, `obsidian://`, `linear://`, `figma://`, and `vscode://` are clickable too when the app is installed. Because task text can come from other people, TaskMenu shows the full link and asks before opening it.
- **Notes preview** — task rows show one line of the task's notes under the title. You can turn it off in Settings.
- **More ways to sort** — sort by last modified, newest change first, and reverse any sort order. Each side-by-side pane sorts on its own, and the widget has both options too.

### Changed
- Long task titles wrap onto up to three lines in the task editor instead of scrolling sideways. Return in the title saves and closes the editor.
- The sort button is highlighted and names the current sort in its tooltip whenever a list isn't in plain My order.
- Requests to Google give up after 15 seconds without an answer instead of a minute.

### Fixed
- Editing or completing a task right after reordering tasks no longer makes it jump to another place in the list until the next refresh.
- Deleting or completing a task while its Add Subtask field is open no longer leaves dragging switched off in that list.
- Closing a task's edit screen returns keyboard focus to the task list, so the arrow keys, ⌘N, and ⌘F work without clicking first.
- Escape closes a task's edit screen even when no field has focus.
- A task saved right as its edit screen opened now closes as it should, and a slow save no longer closes a different task opened in the meantime.
- Pressing Done twice while a task saves no longer sends a second save.
- Settings keeps its scroll position when you change a setting instead of jumping back to the top.
- The widget shows a list's new name after it is renamed on the web, instead of keeping the old one until the list's tasks next refresh.

Thanks to @nijaba, who contributed most of the features in this release.

## v1.7.0 (2026-10-19)

### Added
- Configurable macOS desktop widget for viewing and completing Google Tasks, with live refresh and offline cached content.
- Reduce transparency setting for a solid, easier-to-read task popover.

### Changed
- Smaller task-list headings for a more balanced appearance.
- Two-column toggle beside Refresh, highlighted when enabled.

### Fixed
- Show a clear request to sign in again when Google Tasks permission is missing.

## v1.6.0 (2026-08-17)

### Added
- **Two lists side by side** — turn on "Show two lists side by side" in Settings (or in the popover's "…" menu) and the popover widens into two independent panes, each with its own list picker, filter, quick add, sort order, and task editor. Each pane reopens on the list it last showed. Edits made in one pane show up in the other when both show the same list, and moving a task to the other pane's list puts it there right away.
- **Move a task to another list** — right-click a task and pick a list under "Move to", or change the List row in the task editor. The task takes its subtasks with it and lands at the top of the destination list. Works in demo mode too.
- **Create a task list from the popover** — the list picker now ends with "New List…". Choose it, type a name in the header, and press Enter; the new list is created in Google Tasks and opened right away. Escape or an empty Enter puts the picker back. Works in demo mode too (the list lasts for the demo session).
- **Pending-task count in the menu bar** — Settings → General → "Show in menu bar" can put the number of open tasks, or of tasks due today (overdue included), next to the menu bar icon. It counts every list in your account (or every demo list), drops as soon as you complete a task, and refreshes in the background every five minutes. Off by default.
- **Sort by due date** — a sort button in the list header offers "My order" (Google's order, the default) and "Due date", which lists overdue tasks first, then today, tomorrow, and later, with undated tasks at the end. Subtasks stay under their parent in their usual order. Each pane sorts on its own, and drag-and-drop reordering pauses while sorted by due date, since the list no longer shows Google's positions.
- **Add a subtask straight from the list** — right-click a task and choose "Add Subtask" to get an inline field under it. Enter creates the subtask and keeps the field open for the next one; an empty Enter or Escape closes it. New subtasks appear at the top, matching the Google Tasks website.

### Changed
- **Settings no longer has a Quit button.** Quit is still in the menu bar icon's menu, the popover's "…" menu, and ⌘Q.

### Fixed
- **Deleting a list on the Google Tasks website left the app stuck on it** until you quit and reopened — the popover kept asking for a list that was gone. It now notices, re-reads your lists, and moves to another one.

## v1.5.0 (2026-08-16)

### Changed
- **Discord is now an About link** in Settings, next to GitHub, Support, and Privacy.
- **Mac App Store builds** come from a separate `AppStore` configuration that leaves out the update checker and the tips link, since the App Store delivers its own updates and requires In-App Purchase for donations. Settings there shows a plain version row. Direct-download builds are unchanged.

### Fixed
- **"Explore the Demo" did nothing if you had started a Google sign-in and backed out of it** — the demo now takes over from the abandoned attempt instead of waiting for it.

### Added
- **Demo mode** — an "Explore the Demo" button on the sign-in screen opens the app on sample task lists, so you can try everything without connecting a Google account. Nothing leaves your Mac: no sign-in, no network, no reminders, and the sample edits are discarded when you leave. A banner above the list marks the session and exits back to sign-in, as do "Exit demo" in the "…" menu and Settings.

## v1.4.0 (2026-08-03)

### Added
- **Calendar picker for due dates** — the task editor's due-date row now has a calendar button that opens a month view, so you can pick a date instead of only typing or stepping it. Escape or clicking elsewhere dismisses it without discarding your edit.
- **Keyboard shortcuts** — ⌘N and ⌘F jump to the "Add a task" and "Filter tasks" fields, ⌘, opens Settings, and ⌘Q quits from the popover or Settings.
- **Settings… in the menu bar icon's right-click menu**, above Quit TaskMenu.
- Settings now shows the git commit a build came from next to the version number, e.g. `Version 1.4.0 (a1b2c3d)`.

### Changed
- The task editor's "Add subtask" row now sits above the subtask list, so it stays in place as subtasks are added, and its icon and label line up with the subtasks below.
- The popover's "…" overflow menu no longer draws separators between its items.

### Fixed
- **Copy, Cut, Paste, Select All, and Undo now work in every text field** — filter, quick add, task title, notes, and add subtask. These shortcuts were previously dropped.
- **Opening a task now actually slides in** instead of jumping in a single frame, with the list parallaxing behind it.

## v1.3.0 (2026-07-25)

### Added
- **Drag-and-drop task reordering**, synced to Google Tasks: reorder top-level tasks, reorder subtasks within a parent, drop a task onto another to nest it as a subtask, and drag a subtask back out to the top level. A parent moves together with its subtasks, and a failed sync rolls the order back.
- **Task search** returns to the popover: real-time title and notes filtering, a result count, matching subtasks shown with their parents, and an auto-expanded Completed section while searching.
- **Right-click Delete** on task rows in the popover list.
- **Animated task-list updates** — completing, adding, deleting, and reordering slide and fade into place, including the Completed section and completed-subtask disclosures. The task list and edit screen now transition with a slide (and parallax on return), and the list and empty state crossfade. All animations respect Reduce Motion; list switches and search keystrokes stay instant.
- **Accessibility improvements** — task checkboxes and subtask chevrons include the task title in their VoiceOver labels, refresh and loading spinners are labeled, and the notes field has a placeholder and label.
- **"Skip This Version"** in the update alert, for permanently dismissing a release.
- The cursor now shows a pointing hand over task completion circles.

### Changed
- **Redesigned Settings window** with native macOS grouped sections: rounded setting boxes, a combined Updates row, a compact Account row, side-by-side tips and Discord buttons, link-style About buttons, and a standard Quit button. Destructive actions now use red text instead of filled red buttons, and group backgrounds follow light/dark appearance changes.
- **Completing a parent task now also completes its open subtasks**, matching Google Tasks. Incomplete subtasks under completed parents stay visible in the Completed section.
- **Automatic update checks re-run every 24 hours** while the app is running instead of only at launch; "Later" now re-alerts on the next cycle.
- Diagnostic reports are deduplicated and pruned on launch (30-day retention, 200-file cap) instead of accumulating indefinitely.

### Fixed
- **Due dates were corrupted for non-Gregorian system calendars** (for example Buddhist or Japanese) — dates now always use Gregorian years on the wire, instead of showing other clients' tasks centuries off and sending era years to Google.
- **A temporary Google outage no longer signs you out** — only a definitive credential rejection clears the stored login.
- Signing out while a load, edit, or notification sync was in flight no longer leaks the previous account's tasks into the next session or re-schedules cleared notifications.
- A task quick-added during a refresh no longer vanishes when the stale fetch lands, and tasks added while switching lists now land in the list they were created in.
- Failed completion and reorder requests now roll back only the affected task, preserving edits made while the request was in flight.
- Deleting a parent task removes all nested subtask descendants, not just direct children.
- Concurrent requests with an expired session now share a single token refresh instead of each firing their own.
- Clicking a parent's chevron now actually expands and collapses its subtasks.
- **Notifications** — dismissing the 9 AM "Due today" reminder no longer produces a duplicate later that day or re-fires on every refresh; the overnight sync no longer clears reminders for still-overdue tasks; scheduling stays under the system's 64-request limit by prioritizing the soonest due dates; and rapidly toggling the notifications preference now settles on the last chosen state.
- **Task editor** — an empty title no longer overwrites the existing title, notes save trimmed, a due date typed into the picker saves on Done, the subtask list keeps its scroll position, and a background refresh mid-edit no longer discards uncommitted typing or steals keyboard focus.
- **Keyboard** — arrow keys browse the task list without opening the edit screen (Return opens it), and Escape reaches the quick-add and add-subtask fields to clear text, dismiss the field, or close the popover.
- Control-clicking the menu bar icon now opens the same context menu as right-clicking.
- A failed "Launch at login" toggle now shows an alert with the error and a shortcut to Login Items settings, including when macOS holds registration pending approval.
- Disconnecting now reports when Google-side revocation failed, with a pointer to myaccount.google.com/permissions, instead of silently claiming access was revoked.
- The signed-out popover updates in place — a cancelled or failed sign-in restores the button and shows the error.
- The search result count no longer counts non-matching parent rows shown for context.
- Task lists beyond the API's first page are now fetched.
- An unrecognizable GitHub release tag now surfaces as a failed update check instead of a false "Up to date".
- The Completed section stays reachable when every task is done; "No open tasks" appears only when the list is truly empty.
- **Visual polish** — quick-add and search backgrounds, the edit screen's metadata group, and the footer now refresh correctly on light/dark appearance changes; the "Delete Task" button renders in red; long list names no longer collide with the centered "Edit Task" title; completed-section and subtask rows are aligned with the main list; long subtask lists scroll again and no longer clip; the new-task flash highlight tracks the created task instead of matching by title; and labels consistently use a typographic ellipsis.

### Security
- OAuth tokens now live in the data-protection keychain with a device-only accessibility class, with transparent one-time migration of existing tokens.
- Sign-in aborts if the system random generator fails, instead of proceeding with a predictable PKCE verifier and state value.
- OAuth error redirects surface the real error (for example `access_denied`) instead of a misleading state-mismatch message, and empty access tokens are no longer written to the Keychain.

## v1.2.0 (2026-05-16)

### Added
- Added a Support section in Settings with a Discord invite for bugs and feature requests.
- Added GitHub release update checks, including a Settings toggle, manual check button, and launch alert for new versions.

### Changed
- Reworked Settings into clearer General, Account, Support, and About sections.
- Added signed-in account details and clearer support options in Settings.
- Improved task list, task row, subtask, and task detail controls for better spacing, placement, scrolling, and animation.
- Made destructive Settings actions clearer and added confirmation before disconnecting.

### Fixed
- Added a visible Quit TaskMenu control to the signed-out view.
- Kept the menu bar icon highlighted while the popover is open.

## v1.1.0 (2026-05-08)

### Added
- Task notes previews in the main task list, including subtask notes.
- A per-parent reveal row for completed subtasks under active parents.

### Changed
- Moved settings into a dedicated native macOS Settings window.
- Placed the inline add-subtask field before existing subtasks.
- Kept long subtask lists scrollable inside the task detail view.
- Improved task loading by showing cached lists immediately, refreshing the current list when the popover opens, and showing an initial loading state at launch.
- Matched Google Tasks sibling ordering by task position, while keeping completed subtasks at the end when revealed.
- Updated public website, privacy, terms, and settings wording for DMG distribution.

### Fixed
- Improved Google sign-in reliability and error handling.
- Closed the menu bar popover more reliably when clicking outside it.
- Synced Google Tasks due-date updates and clears more reliably.
- Preserved Google Tasks due dates as local calendar days so web and app dates match across time zones.

### Removed
- The experimental full-window Liquid Glass setting.

## v1.0.1 (2026-05-04)

### Added
- Added a right-click menu on the menu bar icon with a Quit action

### Fixed
- Made the task completion checkbox hover target more reliable and preview the checkmark before clicking
- Removed the unstable global keyboard shortcut implementation that interfered with the menu bar window opening
- Removed the shortcut toggle and private AppKit menu bar click simulation, restoring default `MenuBarExtra` behavior

## v1.0.0 (2026-03-08)

Initial release — menu bar app for Google Tasks.

### Features
- **Menu bar app** — lives in the system tray, no dock icon
- **Google OAuth 2.0** — sign in with PKCE + client secret, loopback redirect
- **Task lists** — switch between Google Tasks lists via dropdown
- **Task management** — view, create, edit, delete, and complete tasks
- **Quick add** — inline text field for fast task creation
- **Due dates** — date picker in task detail view
- **Keychain storage** — OAuth tokens stored securely in macOS Keychain
- **Launch at login** — optional setting
- **23 unit tests** — models, keychain, date formatting

### Technical
- Swift 6, strict concurrency
- SwiftUI MenuBarExtra (.window style)
- macOS 14+ (Sonoma)
- No SPM dependencies — Apple frameworks only
