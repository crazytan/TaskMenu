# TaskMenu for iPhone and iPad

The iOS app target, in SwiftUI. It has only screens and launch code: `AppState`, the Google sign-in, the Tasks API and the ordering rules are the Mac app's files, shared through the `SharedCode` template in `project.yml`.

It signs in with Google, shows the lists of every account, the tasks of one list or of Today, Scheduled, All and Completed, ticks, adds, edits, sorts, moves and deletes tasks, searches a list or all of them, shows a task's details, and has the basic settings. A line says when Google can't be reached, Review settles conflicts, and reminders come for every list.

## Files

- `TaskMenuiOSApp.swift` - `@main`; picks the live or the testing `AppState` and starts MetricKit.
- `AppStateFactory.swift` - builds that `AppState`. Live uses the Keychain and Google, and saves the lists (`FileTaskCacheStore`) and the changes that have not reached Google (`FilePendingEditStore`). Testing is in memory, apart from a throwaway task cache.
- `BackgroundTime.swift` - the few extra seconds iOS gives after leaving the app, to send what was just ticked.
- `BackgroundRefresh.swift` - the refresh iOS allows now and then while the app is not on screen: sends what waits, fetches every list, updates the reminders.
- `Reminders.swift` - what a reminder does while the app is open, and when it is tapped.
- `StatusNote.swift` - what the line under the title says, and the two versions the Review sheet shows.
- `LaunchOptions.swift` - the testing switches below.
- `Selection.swift` - what the task side shows, a list or a view, and the search in every list (`findTasks`).
- `FixedViewLook.swift` - the colors of Today, Scheduled, All and Completed.
- `TaskSections.swift` - the rows under their headings: days in Today and Scheduled, lists in All, and the place of the new one.
- `OpenRequests.swift` - a list, or a task of it, to open that was asked for outside the screens, such as by a tapped reminder or widget; `MainView` opens it once the lists are there and no sheet is open, and closes the open task first.
- `ListSections.swift` - lists grouped by account.
- `TaskRows.swift` - the rows of a task list, folding, and what an empty one says.
- `TaskListRow.swift` - a row among the open tasks: a task, or the new one being typed.
- `InlineEdit.swift` - the row being typed in: an existing task, or a new one with its list, parent, dates and notes.
- `TaskEditor.swift` - the fields of one task while they are edited and how they are saved, and the lookups of a task that may have moved or got its real ID meanwhile.
- `OpenTask.swift` - the open task's draft and when it is saved, and the subtask pages open over it.
- `TaskLinks.swift` - web and email addresses in titles and plain notes, found by the Mac's `taskTextLinks`. In the list a tap on one opens it (`TaskRowText.linksTitle`); the open task lists its title's links in rows of their own.
- `MarkdownText.swift` - Markdown notes as SwiftUI text: the blocks of the formatted view and the preview line, on the shared parser and preview rules.
- `TaskDragging.swift` - `taskDropDestination`: a drop in the flat list of rows as a parent and a sibling.
- `TickPause.swift` - keeps the rows of the task list still for half a second after a tap on a circle; a second tap in that time undoes the first.
- `MainLayout.swift` - which of the three layouts fits the window, whether the details get a panel, the sizes of two panes (`PaneSplit`), and `LayoutHold`, which keeps the layout while a sheet is open.
- `TaskPicks.swift` - the tasks picked in Select Tasks, or the one the arrow keys are on.
- `KeyCommands.swift` - the keys of a hardware keyboard: `KeyCommands` carries a key to the screen that acts on it, `TaskCommands` are those in the app's menus, `KeyCatcher` gets the others.
- `TouchWatcher.swift` - tells which of two lists was touched last, without taking the touch.
- `Screens/` - `RootView` (sign-in or main, refresh on launch and on return from the background, which leaves out the lists off screen or in a view fetched in the last 5 minutes unless a widget completed a task since, the question about another account's unsent edits), `SignInView`, `MainView` (the layouts of lists and tasks), `TaskPanes` (two lists on iPad, with the divider), `SelectionBar` (what to do with the selected tasks), `HomeScreen` (search in every list, the tiles of the four views, each account's lists, New Task), `TaskListScreen` (rows, typing in place, swipes, row menu, dragging, search, Completed), `TaskRowView` (circle, title, details below, fold arrow), `RowTitleField` (the title being typed), `EditBar` (the buttons above the keyboard), `ShrinkingBar` (the bar with search and New Task, and what is left of it while scrolling), `DueDateMenu` (date and deadline), `ListMenu` (sort, Show completed, rename, delete), `DeleteConfirmation` (the question before a task is deleted), `TaskDetailScreen` (Details: title, notes, dates, list, subtasks), `MarkdownNotesView` (the formatted notes with their checkboxes), `NotesField` (the notes as typed, with the format buttons above the keyboard), `StatusBanner` (being offline, an error, or a conflict and its Review sheet), `SettingsScreen` (accounts, notifications, notes in lists, Markdown, background refresh, sign out).
- `Info.plist`, `TaskMenuiOS.entitlements` - generated by XcodeGen from `project.yml`; edit them there.

## Notes

- The rows take the date from the Mac's `TaskRowDateLabel`: when one changes, look at the other.
- The four views (`FixedView`) come from the shared code and can't be changed. In them a row names its list under the title, except under a list's own heading in All. A list's title is in the text color, a view's in the view's color.
- A task added in Today or Scheduled gets today's date, or it would vanish; Completed takes none. It goes to the list picked in Settings > New Tasks (`AppState.newTaskList`), at first the default account's default list.
- In All a task can be dragged among its own list's tasks (`AppState.canReorderWithinLists`). The other views go by date, so there is no dragging, indenting or moving up and down in them.
- `RootView` rebuilds the views when the app comes back and when the day changes, since Today depends on the date. It passes `\.today` down: a view that counts or names days has to read it, or it keeps yesterday's.
- The settings sync (`SettingsSync`) is Mac only for now: this app hides the "TaskMenu settings" list and never turns the sync on.
- From iOS 26, New Task is a + beside search: at the bottom on iPhone, at the top on iPad. While the list scrolls down the row shrinks to a pill on iPhone and the whole bar at the top goes on iPad, as in Safari (`BarShrink`), but not with VoiceOver or Switch Control, and not during a search. Before iOS 26 search is at the top on iPhone, and New Task keeps its strip.
- One window only, since `AppState` has one selected list.
- `MainView.selection` is separate from `AppState`'s selected list: on iPhone it is nil while the lists show. It is kept in `UserDefaults` (`lastShownList`), so that the next launch opens the same place.
- A task is added and renamed in its row. Return in a new row adds the task and starts the next one; in an existing row it saves and closes. An empty Return or a tap elsewhere closes the row, and what is still typed is saved. The row belongs to the list it was opened in, also after another list opens. While it is open rows can't be dragged.
- `RowTitleField` is UIKit, because SwiftUI's fields let go of the keyboard at Return and lose what is typed right after. `RowNotesField`, in the same file, is too: Return on a hardware keyboard ends a `TextField`, and the list doesn't follow its last line.
- At the largest text sizes the list takes the keyboard from the title as it draws the row again after the first letter, so the field takes it back.
- `TaskEditor` changes only the fields the user changed, on top of the task as it is by then, in whichever list it is by then. It saves through `AppState.saveEdit`, so the change is on disk at once and a refusal waits for review.
- New tasks go last, and in a list that ends with a task the new row can be indented under it. Google puts new tasks first, so `AppState.saveNewTask` queues the creation and a move. Under another sort, and in the demo, the task shows where the sort or Google puts it.
- A swipe alone changes nothing: its button has to be tapped, and Delete asks. To the right are Indent and Outdent, to the left Details and Delete.
- Details is a sheet on iPhone. On iPad with one list it is a panel on the right while the list keeps its minimum width (`MainLayout.hasRoomForDetailsPanel`), also upright; otherwise, and with two lists, a popover at the row (`presentationCompactAdaptation(.sheet)`). It opens from a swipe, the row menu, the info button of the row being typed in, or a search result on the first screen. On iPad every row has an ⓘ for it.
- The list stays in use beside the panel. The open task's row is marked, its ⓘ, a search result, a reminder or Return on another task shows that one instead, and what was typed is saved. A touch of the lists saves it too, and a touch of the panel ends the typing in the list (`TouchWatcher`). The checkmark, Esc, Select Tasks and another list close the panel. In a window without room for the sidebar, the list and the panel, the sidebar slides over the list while the panel is open. Unlike the popover it does not hold the layout: a window that gets too narrow turns it into the popover, with the same draft and subtask page, but without the keyboard.
- `TaskDetailScreen` has no Cancel. `OpenTask` saves on Done, when the task is closed and when the app leaves the foreground, through `AppState.saveEdit`, so the change is on disk at once. A subtask title still in the field is added too, but not when the app is only inactive (Control Center, the app switcher). Anything that moves or deletes tasks, or opens Settings, first calls `OpenTask.save`.
- Notes open formatted, a tap on them starts the typing, and a task without notes opens ready to type. Ticking a checklist box saves at once. With "Format notes as Markdown" off there is only the plain field, without format buttons.
- `NotesField` is a `UITextView`, because SwiftUI's fields tell the selection only from iOS 18 on. It grows with its text and does not scroll, so it scrolls the form to the cursor itself.
- Web and mail links open from the formatted notes. App links (`slack://…`) stay text: iOS tells only which apps the Info.plist names in advance are installed.
- Being offline is a state here, not an error: `AppState` also puts a lost connection in `errorMessage`, and `isConnectionError` tells it apart.
- The list on screen is fetched again every minute, as in the Mac's popover (`keepShownTasksFresh`).
- Reminders cover every list, on screen or not (`remindsAboutEveryList`). iOS asks to allow them only while the app is on screen.
- The background refresh signs nobody out by itself. When Google refused the sign-in there and iOS ended the app since, `AppState.finishLostSignIn()` signs out on the next launch, so that no reminders stay. After a restart iOS can launch the app before the first unlock, when the Keychain is locked; `checkSignIn` in `TaskMenuiOSApp` then builds the state again once the app is on screen, and the saved tasks stay until then.
- Pull to refresh runs its load in a separate task (`AppState.refreshEverything()`), because SwiftUI cancels its own when the view redraws.
- `MainLayout` picks the layout. `stack` (iPhone upright, narrow iPad window) pushes one screen after the other. `pair` (iPhone on its side) shows lists and tasks. `panes` (iPad) shows the sidebar with one or two lists of tasks. The place of the divider is kept in `UserDefaults`. The sidebar starts hidden in an upright window and where it would leave a list less than its minimum width.
- Another layout means new screens. What is typed in the open task is therefore in `OpenTask`, not in the screen, and a screen that shows a sheet or a question adds `holdsLayout(while:)`, so that the layout changes only once it is closed.
- Two lists on iPad are `AppState.primaryPane` and `secondaryPane`, as in the Mac's popover, with the same switch (`sideBySideListsEnabled`). Whatever a list screen reads or changes goes through its `pane`. The sidebar opens lists in the first one. The keys go to the list touched last.
- Select Tasks puts a clear layer over each row that takes every tap, so links, arrows and circles do nothing meanwhile. The arrow keys, a task that opens, and another list end it, and so does each action of the bar. Space and a move leave the keys where they are.
- Keys: New Task ⌘N, Refresh ⌘R, Settings ⌘, and the moves (⌥⌘↑ ⌥⌘↓, with ⇧ to the top or bottom, ⌘] ⌘[) are menu commands. iPadOS drops a whole menu with a key that its own menus have, so ⌘A and ⌘F are the system's Select All and Find, answered by `KeyCatcherView`. Arrows, Space, Return, ⌫ and Esc go there too, because the list would take them for its own focus. It is first responder while nothing is being typed and no sheet or question is open.
- Keys queue in `KeyCommands`, since a held key repeats faster than SwiftUI calls `onChange`.
- XCUITest's `typeKey` does not deliver Return, ⌫ and Esc on the simulator; real key events do.
- The widget (`TaskMenuiOSWidget/README.md`) reads the tasks the app writes to the App Group. The app takes over the tasks ticked there without a connection (`AppState.importWidgetCompletions()`) when it comes on screen, when the widget signals a change and before a background refresh.
- `APP_STORE_BUILD` is defined, since iOS apps update only through the App Store or TestFlight.
- The bundle ID is `TASKMENU_IOS_BUNDLE_ID`; set your own in `Config.xcconfig` to run on a device. The Keychain group and the App Group (`group.<bundle ID>`) follow it. The Google sign-in needs the OAuth client in `Config.xcconfig`, as on the Mac.

## Testing Switches

Pass `--testing-window` for made-up data (the Mac's fakes in `TaskMenu/Testing/`): no Google, no Keychain, and no notifications unless asked. The others work only with it:

- `--signed-out`, `--demo`, `--offline` - the sign-in screen, the demo, the saved tasks without a connection.
- `--conflict` - a change to review; `--reminders` - real notifications for the made-up tasks.
- `--accounts 2` - two accounts; `--expired-account` - the second has to sign in again.
- `--widget-offline` - only the widget has no connection, so what you tick there waits for the app.
- `--list <id>` - opens that list; `--view <name>` - opens `today`, `scheduled`, `all` or `completed`; `--task <id>` - opens a task of the list, such as `markdown-task` in `seeded-list`; `--side-by-side` - two lists on iPad; `--secondary-list <id>` - the one on the right; `--settings` - opens Settings.

In Debug builds the widget shows the sample tasks too, until the next launch without `--testing-window`. Ticking one there doesn't change the app's samples, except with `--widget-offline`.

```bash
xcodebuild test -project TaskMenu.xcodeproj -scheme TaskMenuiOS \
  -destination "platform=iOS Simulator,name=<an installed iPhone>"
```
