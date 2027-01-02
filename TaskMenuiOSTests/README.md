# TaskMenuiOSTests

Tests of the iOS app target, run in a Simulator. Shared behavior is tested in `TaskMenuTests`; put here only what the iOS screens add.

- `IOSAppTests.swift` - launch switches, the testing states (accounts, demo, offline), lists by account, the rows of a list (folding, search, empty states) and their date label.
- `IOSTickPauseTests.swift` - ticking: at once, the pause, undoing with subtasks, a refused change, leaving the list.
- `IOSLayoutTests.swift` - when the bar shrinks, which layout a window gets, the divider and the sidebar's room, and the layout waiting for open sheets.
- `IOSTwoListsTests.swift` - two lists on iPad: each with its own list, search, sort and open task, and which one the keys go to.
- `IOSPicksTests.swift` - selecting several tasks, the arrow keys, and which keys work when.
- `IOSTaskEditingTests.swift` - `TaskEditor` against a fake Google (refused, offline, changed or moved meanwhile), where drops land, the date choices, hiding completed tasks.
- `IOSInlineEditTests.swift` - typing in a row: new tasks one after the other, subtasks, other lists, offline, the demo, the place of the new row, and the keyboard of the title and notes fields.
- `IOSTaskDetailsTests.swift` - the open task: its draft, saving once, ticking a box and then typing, conflicts.
- `IOSMarkdownNotesTests.swift` - formatted notes, the preview, the notes field with its format buttons, ticking a box.
- `IOSLinksTests.swift` - addresses in titles and plain notes that a tap opens.
- `IOSFixedViewTests.swift` - the four views on the task side (headings, list names, ticking, dragging in All, a row's date at midnight, a task's details), the list for new tasks, and the search in every list.
- `IOSOfflineReminderTests.swift` - opening on the saved tasks, reminders for every list, a tapped reminder, the refresh in the background, a lost sign-in.
- `IOSStatusTests.swift` - what the line under the title says, and the two versions of a conflict.
- `IOSWidgetTests.swift` - what the app does for its widget: opening a tapped list or view, the shared counts, taking over tasks ticked offline, and the sample tasks of testing mode.
- `IOSKeychainTests.swift` - a sign-in survives relaunches in the Simulator's real Keychain. Needs a signed test host, which the Simulator's default signing gives.

The target also compiles `AppStateTaskCacheTests.swift`, `TaskWidgetIntentMetadataTests.swift` and the test doubles of `TaskMenuTests` listed in `project.yml`.
