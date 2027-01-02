import Foundation
import Security
import Observation

/// Recomputes local ordering after a drag-and-drop move, mirroring the Google
/// Tasks move API: the moved task lands under `newParentID` (top level when
/// nil) directly after sibling `previousTaskID` (first among siblings when
/// nil). Positions of the destination sibling group are rewritten so
/// `tasksSortedByGooglePosition(_:)` reflects the new order; the source
/// group's relative order is untouched. Returns nil when the move is invalid:
/// unknown task, moving under itself or its own subtree, or a `previousTaskID`
/// that is not a destination sibling.
func tasksReorderedAfterMove(
    _ tasks: [TaskItem],
    movedTaskID: String,
    newParentID: String?,
    previousTaskID: String?
) -> [TaskItem]? {
    guard let movedIndex = tasks.firstIndex(where: { $0.id == movedTaskID }),
          movedTaskID != newParentID,
          movedTaskID != previousTaskID
    else {
        return nil
    }

    if let newParentID {
        guard tasks.contains(where: { $0.id == newParentID }) else { return nil }
        // Walk the destination's ancestor chain to reject moves into the
        // moved task's own subtree (and bail out on malformed parent cycles).
        var visitedIDs: Set<String> = []
        var ancestorID: String? = newParentID
        while let currentID = ancestorID {
            guard currentID != movedTaskID, visitedIDs.insert(currentID).inserted else { return nil }
            ancestorID = tasks.first(where: { $0.id == currentID })?.parent
        }
    }

    var movedTask = tasks[movedIndex]
    movedTask.parent = newParentID

    var siblings = tasksSortedByGooglePosition(
        tasks.filter { $0.parent == newParentID && $0.id != movedTaskID }
    )
    let insertionIndex: Int
    if let previousTaskID {
        guard let previousIndex = siblings.firstIndex(where: { $0.id == previousTaskID }) else { return nil }
        insertionIndex = previousIndex + 1
    } else {
        insertionIndex = 0
    }
    siblings.insert(movedTask, at: insertionIndex)

    var updatedTasksByID: [String: TaskItem] = [:]
    for (index, sibling) in siblings.enumerated() {
        var updated = sibling
        updated.position = String(format: "%020d", index)
        updatedTasksByID[updated.id] = updated
    }
    return tasks.map { updatedTasksByID[$0.id] ?? $0 }
}

/// Adds a task the Tasks API just created to the local list where the API
/// stores a task inserted without `previous`: first among its siblings, at
/// the top level or under `task.parent`. The sibling group's positions are
/// rewritten the way `tasksReorderedAfterMove(_:movedTaskID:newParentID:previousTaskID:)`
/// does after a move, so the order does not hinge on comparing the created
/// task's server position against stale sibling positions the server may
/// have renumbered since. A task whose parent is missing from the list is
/// appended as is.
func tasksWithCreatedTask(_ task: TaskItem, in tasks: [TaskItem]) -> [TaskItem] {
    var updatedTasks = tasks.filter { $0.id != task.id }

    if let parentID = task.parent {
        guard let parentIndex = updatedTasks.firstIndex(where: { $0.id == parentID }) else {
            updatedTasks.append(task)
            return updatedTasks
        }
        // Keep the array grouped as the server lists it: parent, then its
        // subtasks. Sorting is by position, so this only decides tie-breaks.
        let insertIndex = updatedTasks.indices
            .suffix(from: parentIndex + 1)
            .first(where: { updatedTasks[$0].parent != parentID }) ?? updatedTasks.endIndex
        updatedTasks.insert(task, at: insertIndex)
    } else {
        updatedTasks.insert(task, at: 0)
    }

    return tasksReorderedAfterMove(
        updatedTasks,
        movedTaskID: task.id,
        newParentID: task.parent,
        previousTaskID: nil
    ) ?? updatedTasks
}

/// The task's id plus the ids of all of its descendants, walking the parent
/// relation transitively so nested subtasks are included. The task's own id
/// comes first; the rest follow in breadth-first order.
func taskIDsIncludingDescendants(of taskID: String, in tasks: [TaskItem]) -> [String] {
    var collectedIDs = [taskID]
    var collectedIDSet: Set<String> = [taskID]
    var frontierIDs: Set<String> = [taskID]
    while !frontierIDs.isEmpty {
        let childIDs = tasks
            .filter { task in
                guard let parent = task.parent else { return false }
                return frontierIDs.contains(parent) && !collectedIDSet.contains(task.id)
            }
            .map(\.id)
        collectedIDs.append(contentsOf: childIDs)
        collectedIDSet.formUnion(childIDs)
        frontierIDs = Set(childIDs)
    }
    return collectedIDs
}

/// Files a task tree that arrived from another list into `tasks`: the root
/// (`rootTaskID`) becomes the first top-level task and the destination's
/// root positions are rewritten the way `tasksReorderedAfterMove` does; the
/// tree's subtasks keep their own positions and parent. Any stale copies of
/// the moved tasks already in `tasks` are replaced. Mirrors what
/// `tasks.move` with `destinationTasklist` and no `parent`/`previous` does.
func tasksInsertingMovedTaskTree(_ movedTasks: [TaskItem], rootTaskID: String, into tasks: [TaskItem]) -> [TaskItem] {
    let movedIDs = Set(movedTasks.map(\.id))
    var updatedTasks = tasks.filter { !movedIDs.contains($0.id) }
    updatedTasks.insert(contentsOf: movedTasks, at: 0)
    return tasksReorderedAfterMove(
        updatedTasks,
        movedTaskID: rootTaskID,
        newParentID: nil,
        previousTaskID: nil
    ) ?? updatedTasks
}

/// The in-memory equivalent of `tasks.move` with `destinationTasklist`, shared
/// by the demo and testing-window fakes: the task tree rooted at `taskID`
/// leaves `sourceTasks` and lands first among `destinationTasks`' roots, then
/// an optional `parentId`/`previousTaskId` places it inside the destination.
/// Returns the updated source, destination, and moved task, or nil when the
/// task is missing or the placement is invalid.
func tasksMovingTaskTree(
    _ taskID: String,
    from sourceTasks: [TaskItem],
    to destinationTasks: [TaskItem],
    parentId: String?,
    previousTaskId: String?
) -> (source: [TaskItem], destination: [TaskItem], movedTask: TaskItem)? {
    let movedIDs = Set(taskIDsIncludingDescendants(of: taskID, in: sourceTasks))
    let movedTasks = sourceTasks.filter { movedIDs.contains($0.id) }
    guard movedTasks.contains(where: { $0.id == taskID }) else { return nil }
    var destination = tasksInsertingMovedTaskTree(movedTasks, rootTaskID: taskID, into: destinationTasks)
    if parentId != nil || previousTaskId != nil {
        guard let reordered = tasksReorderedAfterMove(
            destination,
            movedTaskID: taskID,
            newParentID: parentId,
            previousTaskID: previousTaskId
        ) else { return nil }
        destination = reordered
    }
    guard let movedTask = destination.first(where: { $0.id == taskID }) else { return nil }
    return (sourceTasks.filter { !movedIDs.contains($0.id) }, destination, movedTask)
}

/// How saving an edited task ended.
enum TaskSaveOutcome: Sendable, Equatable {
    case saved
    case failed
    /// Google rejected the save that set a deadline: as it does on repeating
    /// tasks, or over another field. `errorMessage` says which. The editor
    /// stays open so the edits aren't lost.
    case deadlineRefused
}

@MainActor
@Observable
final class AppState {
    var isSignedIn = false
    var isLoading = false
    var errorMessage: String?
    /// Questions the popover asks over its content, one at a time.
    let alerts = AlertService()
    var googleAccountProfile: GoogleAccountProfile?
    /// Whether the app is running on sample data instead of a Google account.
    /// `authService` is untouched in demo mode, so `isSignedIn` is true here
    /// without any token existing.
    private(set) var isDemoMode = false

    /// Every account's lists; the settings lists too, last of their
    /// account's, while this device shows them (`SettingsSync.showsList`).
    var taskLists: [TaskList] = [] {
        didSet { rebuildViews() }
    }
    /// `taskLists` without the settings lists, which views, counts,
    /// reminders, widgets and choices of a list leave out.
    var ordinaryLists: [TaskList] {
        settingsSync.showsList ? taskLists.filter { !settingsSync.isSettingsList($0.id) } : taskLists
    }
    var hasCompletedInitialTaskLoad = false
    /// When the lists and tasks on screen came from the saved task cache
    /// (`TaskCacheStoring`) at launch: the time that snapshot was saved.
    /// Cleared once `loadTaskLists()` gets the account's lists from Google,
    /// so it is non-nil exactly while the app shows saved rather than fetched
    /// data. While it is set, `bootstrapSignedInState()` and
    /// `refreshForMenuPresentation()` still load from Google.
    private(set) var savedTasksDate: Date?
    /// When a list on screen last came back from Google; nil until the first
    /// one does and after signing out.
    private(set) var tasksUpdatedDate: Date?

    /// Restored lists whose tasks have not been fetched from Google since the
    /// launch restored them. Their tasks may be days old, so a change to them
    /// is never sent straight to Google, even after `loadTaskLists()` has
    /// fetched the lists themselves: a change sent from the saved copy (a
    /// toggle PATCHes the whole task) would overwrite newer edits made
    /// elsewhere. It goes through the offline edit queue instead, whose
    /// replay checks Google's copy first (`shouldQueueEdit(to:)`). Renaming
    /// and deleting such a list wait for its fetch (`canManageTaskList(_:)`).
    private(set) var savedOnlyListIDs: Set<String> = []
    /// When each list's tasks were last fetched from Google, saved with them
    /// so a list that isn't fetched again keeps its own time.
    private var taskSavedAtByListID: [String: Date] = [:]
    /// The "Offline. Showing tasks saved at …" text last put in
    /// `errorMessage`, so a later successful fetch clears that message and
    /// no other.
    private var shownOfflineMessage: String?
    /// The text last put in `errorMessage` because a request couldn't reach
    /// Google.
    @ObservationIgnored private var shownConnectionError: String?
    /// Whether `errorMessage` only says that Google can't be reached, which
    /// iOS shows as being offline instead of as an error.
    var isConnectionError: Bool { errorMessage != nil && errorMessage == shownConnectionError }
    /// The message `updateTask(_:changesDeadline:in:)` last put in
    /// `errorMessage` for a refused deadline, and the pane whose editor it is
    /// about; see `clearDeadlineRefusal(in:)`.
    private var shownDeadlineRefusal: (message: String, pane: TaskListPane)?

    // MARK: Offline edit queue

    /// Edits made while Google could not be reached, oldest first. Applied on
    /// screen already; `syncPendingEdits()` sends them.
    private(set) var pendingEdits = PendingEditQueue()
    /// Queued edits the last replay did not apply, waiting for the user to
    /// keep theirs or Google's (`resolveConflict(_:keepingMine:)`).
    private(set) var pendingEditConflicts: [PendingEditConflict] = [] {
        didSet {
            if pendingEditConflicts.isEmpty, errorMessage == Self.signOutStoppedByConflictsMessage {
                errorMessage = nil
            }
        }
    }
    /// Saved edits, of an expired session or the last launch, that may belong
    /// to another account than the one signed in now (`claimKeptEdits()`). Neither sent nor
    /// counted, but saved with this account's own.
    @ObservationIgnored private var keptEdits: [PendingEditSnapshot] = []
    /// Unsent edits of another account than the one signing in or signed in
    /// now. The popover asks what to do with them; until then they stay.
    private(set) var otherAccountEdits: OtherAccountEdits?
    /// The account whose sign-in waits for that answer. Not signed in yet.
    @ObservationIgnored private var heldSignIn: GoogleAccountProfile?
    /// Progress of the replay in flight; nil while none runs.
    private(set) var pendingEditSyncProgress: PendingEditSyncProgress?
    /// Whether the app currently treats Google as unreachable: the network
    /// path is unusable, or the last request failed with a network error.
    var isOffline: Bool { !isNetworkPathSatisfied || lastRequestFailedOffline }
    /// What the network monitor last reported; true without a monitor.
    private var isNetworkPathSatisfied = true

    /// What the system network monitor last reported, before the Debug
    /// switch below is applied.
    private var isSystemPathSatisfied = true

    #if DEBUG
    /// Debug builds' "Force Offline" switch: the network path counts as down
    /// while the Mac stays online, so offline mode can be tried on a real
    /// account. Turning it off acts like the path returning. Not saved: off
    /// at each launch.
    var forcesOffline = false {
        didSet {
            guard forcesOffline != oldValue else { return }
            networkPathChanged(isSatisfied: isSystemPathSatisfied)
        }
    }
    #endif

    private var isPathForcedDown: Bool {
        #if DEBUG
        forcesOffline
        #else
        false
        #endif
    }
    /// Set by a request that failed with a network error, cleared by the
    /// next replay that gets through and by a path change.
    private var lastRequestFailedOffline = false
    /// The replay in flight. It clears itself when done, so a sign-out
    /// during it still lets `waitForPendingEditSync()` await its end.
    private var pendingEditSyncTask: Task<Void, Never>?
    private var pendingEditSyncTaskID = 0
    /// Bumped by every sign-out, so a replay outliving its session stops.
    private var sessionGeneration = 0

    var pendingEditCount: Int { pendingEdits.count }

    /// What "Sync and Sign Out" (or "Sync and Disconnect") is waiting to do
    /// once the queue has reached Google. Nil when no sign-out is pending.
    enum PendingSignOut: Equatable, Sendable {
        case signOut
        case disconnect
    }

    private(set) var pendingSignOut: PendingSignOut?

    /// Google is being asked to revoke TaskMenu's access. Nothing can be
    /// edited meanwhile: the change could no longer be sent.
    private(set) var isDisconnecting = false

    /// Queued edits, and moves and direct requests that Google has not
    /// confirmed: what "Sync and Sign Out" sends or waits for first.
    var unsentChangeCount: Int {
        pendingEdits.count + queuedMoves.count + (pendingMoveBurst == nil ? 0 : 1)
            + unansweredRequests.values.reduce(0) { $0 + max(1, $1.edits.count) }
    }

    /// Unsent changes plus unresolved conflicts: what a sign-out would lose.
    var unsyncedChangeCount: Int { unsentChangeCount + pendingEditConflicts.count }

    /// Whether signing out must ask first, because unsynced changes would be lost.
    var requiresSignOutConfirmation: Bool { !isDemoMode && unsyncedChangeCount > 0 }

    /// The strip text for the queue: a replay in progress, offline with
    /// edits waiting, or conflicts to review. Nil when there is nothing to say.
    var pendingEditStatusMessage: String? {
        if let progress = pendingEditSyncProgress {
            let current = min(progress.completed + 1, progress.total)
            return "Syncing \(current) of \(progress.total) \(progress.total == 1 ? "change" : "changes")…"
        }
        if !pendingEdits.isEmpty {
            let count = pendingEdits.count
            let changes = count == 1 ? "1 change will" : "\(count) changes will"
            return isOffline
                ? "Offline. \(changes) sync when you're back online."
                : "\(count == 1 ? "1 change is" : "\(count) changes are") waiting to sync."
        }
        // Only requests in flight are left.
        if pendingSignOut != nil { return "Waiting for Google to save your changes…" }
        if !pendingEditConflicts.isEmpty {
            let count = pendingEditConflicts.count
            return count == 1
                ? "1 change conflicts with an edit made elsewhere."
                : "\(count) changes conflict with edits made elsewhere."
        }
        return nil
    }

    /// Whether edits go to the queue rather than straight to Google: offline,
    /// or earlier edits still waiting, so they reach Google in order.
    private var shouldQueueEdits: Bool {
        isSignedIn && !isDemoMode && (isOffline || !pendingEdits.isEmpty || pendingEditSyncTask != nil)
    }

    /// Whether an edit to `listID` goes to the queue: as `shouldQueueEdits`,
    /// or the list still shows its saved copy (`savedOnlyListIDs`), so the
    /// replay checks Google's copy before anything is written over it.
    private func shouldQueueEdit(to listID: String) -> Bool {
        shouldQueueEdits
            || (isSignedIn && !isDemoMode && (savedOnlyListIDs.contains(listID) || staleListIDs.contains(listID)))
    }

    /// Lists not fetched since the connection came back, or since a widget
    /// completed a task: like a saved copy, they may have changed meanwhile.
    @ObservationIgnored private var staleListIDs: Set<String> = []

    /// As `shouldQueueEdit(to:)`, and also while an earlier request for one
    /// of `taskIDs` has no answer yet: overlapping requests could reach
    /// Google out of order, or the older one fail after the newer one.
    private func shouldQueueEdit(to listID: String, changing taskIDs: [String]) -> Bool {
        shouldQueueEdit(to: listID)
            || (isSignedIn && !isDemoMode && unansweredRequests.values.contains { !$0.taskIDs.isDisjoint(with: taskIDs) })
    }

    /// Whether `error` signs the user out (`handleError(_:)`).
    private static func endsSession(_ error: Error) -> Bool {
        if error is AccountSignInError { return true }
        return switch error as? APIError {
        case .unauthorized, .insufficientScope: true
        default: false
        }
    }

    /// Whether a failed request may be turned into a queued edit.
    private func canQueue(after error: Error) -> Bool {
        isSignedIn && !isDemoMode && Self.isNetworkError(error)
    }

    private static func isNetworkError(_ error: Error) -> Bool {
        if case APIError.networkError = error { return true }
        return error is URLError
    }

    /// The pane the popover always shows. Every single-pane accessor and
    /// mutation on `AppState` (`selectedListId`, `tasks`, `addTask(title:)`,
    /// …) forwards here.
    let primaryPane = TaskListPane(id: .primary)
    /// The right-hand pane, rendered only while `sideBySideListsEnabled`. It
    /// keeps its selection in memory while hidden and is re-seeded from the
    /// cache when shown again.
    let secondaryPane = TaskListPane(id: .secondary)

    /// Panes the popover renders: the primary alone, or both while the
    /// side-by-side layout is on.
    var visiblePanes: [TaskListPane] {
        sideBySideListsEnabled ? [primaryPane, secondaryPane] : [primaryPane]
    }

    /// The pin in the popover's header: a pinned popover stays open under its
    /// icon when something else is clicked. Persisted; off by default.
    var isPopoverPinned: Bool {
        didSet {
            userDefaults.set(isPopoverPinned, forKey: Constants.UserDefaults.popoverPinnedKey)
        }
    }

    /// The shortcut opened the popover and `shortcutKeepsPopoverOpen` is on:
    /// it is as if pinned until it closes. Never saved.
    var isPopoverHeldOpen = false

    /// What the header's pin shows.
    var popoverStaysOpen: Bool { isPopoverPinned || isPopoverHeldOpen }

    /// The header's pin was pressed. Turning it off in a popover that is only
    /// held open leaves the saved pin as it is.
    func togglePopoverPin() {
        if popoverStaysOpen {
            isPopoverHeldOpen = false
            if isPopoverPinned { isPopoverPinned = false }
        } else {
            isPopoverPinned = true
        }
    }

    /// Uses a solid popover surface for easier reading over other windows.
    var reduceTransparency: Bool {
        didSet {
            userDefaults.set(reduceTransparency, forKey: Constants.UserDefaults.reduceTransparencyKey)
        }
    }

    /// Grey notes preview under task titles in the list. Persisted; on by
    /// default.
    var notesPreviewEnabled: Bool {
        didSet {
            userDefaults.set(notesPreviewEnabled, forKey: Constants.UserDefaults.notesPreviewEnabledKey)
        }
    }

    /// Notes formatted as Markdown (#42): a View mode in the editor and
    /// marker-free list previews. Display only; notes are saved as typed.
    /// Persisted; on by default.
    var markdownNotesEnabled: Bool {
        didSet {
            userDefaults.set(markdownNotesEnabled, forKey: Constants.UserDefaults.markdownNotesEnabledKey)
        }
    }

    /// Text size of the task lists and the task editor, as a scale of the
    /// normal size (one of `TaskTextSize.steps`). Persisted.
    private(set) var taskTextScale: Double {
        didSet {
            userDefaults.set(taskTextScale, forKey: Constants.UserDefaults.taskTextScaleKey)
        }
    }

    var canIncreaseTextSize: Bool { TaskTextSize.bigger(than: taskTextScale) != nil }
    var canDecreaseTextSize: Bool { TaskTextSize.smaller(than: taskTextScale) != nil }
    var isTextSizeNormal: Bool { taskTextScale == TaskTextSize.normal }

    /// ⌘+: one step bigger; nothing at the largest size.
    func increaseTextSize() {
        guard let next = TaskTextSize.bigger(than: taskTextScale) else { return }
        taskTextScale = next
    }

    /// ⌘−: one step smaller; nothing at the smallest size.
    func decreaseTextSize() {
        guard let next = TaskTextSize.smaller(than: taskTextScale) else { return }
        taskTextScale = next
    }

    /// Picks the step closest to `scale`.
    func setTextSize(_ scale: Double) {
        taskTextScale = TaskTextSize.snapped(scale)
    }

    /// ⌘0: back to the normal size.
    func resetTextSize() {
        guard !isTextSizeNormal else { return }
        taskTextScale = TaskTextSize.normal
    }

    /// Two-pane popover preference. Persisted; off by default. Turning it on
    /// while signed in gives the secondary pane a list and loads it; turning
    /// it off tears nothing down, so the secondary remembers its selection.
    var sideBySideListsEnabled: Bool {
        didSet {
            userDefaults.set(sideBySideListsEnabled, forKey: Constants.UserDefaults.sideBySideListsEnabledKey)
            guard sideBySideListsEnabled, !oldValue, isSignedIn else { return }
            ensureSecondaryPaneSelection()
            if let listId = secondaryPane.selectedListId {
                // The pane may have gone stale while hidden (it is not a
                // commit target then); the cache is current.
                showCachedTasks(of: listId, in: secondaryPane)
            }
            rebuildView(in: secondaryPane)
            let secondaryPane = secondaryPane
            Task { [weak self] in
                await self?.refreshTasks(in: secondaryPane)
            }
        }
    }

    /// Whether the popover was dragged to another size than its usual one,
    /// with one list or with two; `resetPopoverSizes()` undoes both.
    private(set) var hasCustomPopoverSize: Bool

    #if os(macOS)
    /// The size the popover was dragged to: a width of its own for one list
    /// and for two side by side, and one height for both. nil at its usual
    /// size. The popover fits it to the screen.
    func popoverSize(sideBySide: Bool) -> CGSize? {
        if let size = storedPopoverSize(sideBySide: sideBySide) { return size }
        guard let height = storedPopoverSize(sideBySide: !sideBySide)?.height else { return nil }
        let usual = TaskMenuMetrics.minimumPopoverSize(sideBySide: sideBySide)
        return height == usual.height ? nil : CGSize(width: usual.width, height: height)
    }

    /// The other layout takes the height and keeps its width.
    func setPopoverSize(_ size: CGSize, sideBySide: Bool) {
        let otherWidth = storedPopoverSize(sideBySide: !sideBySide)?.width
            ?? TaskMenuMetrics.minimumPopoverSize(sideBySide: !sideBySide).width
        storePopoverSize(size, sideBySide: sideBySide)
        storePopoverSize(CGSize(width: otherWidth, height: size.height), sideBySide: !sideBySide)
        hasCustomPopoverSize = [false, true].contains { storedPopoverSize(sideBySide: $0) != nil }
    }

    func resetPopoverSizes() {
        for sideBySide in [false, true] {
            userDefaults.removeObject(forKey: Self.popoverSizeKey(sideBySide: sideBySide))
        }
        hasCustomPopoverSize = false
    }

    private func storedPopoverSize(sideBySide: Bool) -> CGSize? {
        guard let sides = userDefaults.array(forKey: Self.popoverSizeKey(sideBySide: sideBySide)) as? [Double],
              sides.count == 2, sides.allSatisfy({ $0.isFinite && $0 > 0 })
        else { return nil }
        return CGSize(width: sides[0], height: sides[1])
    }

    /// The usual size is stored as nothing.
    private func storePopoverSize(_ size: CGSize, sideBySide: Bool) {
        let key = Self.popoverSizeKey(sideBySide: sideBySide)
        if size == TaskMenuMetrics.minimumPopoverSize(sideBySide: sideBySide) {
            userDefaults.removeObject(forKey: key)
        } else {
            userDefaults.set([Double(size.width), Double(size.height)], forKey: key)
        }
    }
    #endif

    private static func popoverSizeKey(sideBySide: Bool) -> String {
        sideBySide ? Constants.UserDefaults.sideBySidePopoverSizeKey : Constants.UserDefaults.popoverSizeKey
    }

    // MARK: Primary-pane forwarders

    // Kept so single-pane call sites and tests read and write the primary
    // pane exactly as they did before panes existed. Reading them inside an
    // observation closure tracks the pane's own stored properties.

    var selectedListId: String? {
        get { primaryPane.selectedListId }
        set { primaryPane.selectedListId = newValue }
    }

    var tasks: [TaskItem] {
        get { primaryPane.tasks }
        set { primaryPane.tasks = newValue }
    }

    var collapsedTaskIDs: Set<String> {
        get { primaryPane.collapsedTaskIDs }
        set { primaryPane.collapsedTaskIDs = newValue }
    }

    var searchText: String {
        get { primaryPane.searchText }
        set { primaryPane.searchText = newValue }
    }

    /// Primary pane's root-task ordering. Every pane sorts independently
    /// (`TaskListPane.sortOrder`); subtasks and the completed section always
    /// keep Google order. Persisted per pane and kept across sign-out,
    /// disconnect, and demo exit.
    var taskSortOrder: TaskSortOrder {
        get { primaryPane.sortOrder }
        set { setSortOrder(newValue, in: primaryPane) }
    }

    /// Sets `pane`'s (the primary when nil) root-task ordering and persists it
    /// under that pane's own key.
    func setSortOrder(_ order: TaskSortOrder, in pane: TaskListPane? = nil) {
        let pane = pane ?? primaryPane
        pane.sortOrder = order
        userDefaults.set(order.rawValue, forKey: Self.sortOrderKey(for: pane.id))
    }

    /// Whether the primary pane's sort runs backwards (`TaskListPane.isSortReversed`).
    /// Persisted per pane and kept across sign-out, like `taskSortOrder`.
    var isTaskSortReversed: Bool {
        get { primaryPane.isSortReversed }
        set { setSortReversed(newValue, in: primaryPane) }
    }

    /// Sets whether `pane`'s (the primary when nil) sort runs backwards and
    /// persists it under that pane's own key.
    func setSortReversed(_ reversed: Bool, in pane: TaskListPane? = nil) {
        let pane = pane ?? primaryPane
        pane.isSortReversed = reversed
        userDefaults.set(reversed, forKey: Self.sortReversedKey(for: pane.id))
    }

    /// Reordering (drag-and-drop and the Move commands) only makes sense while
    /// the list shows Google's own order; under any other sort a row's place
    /// would not map to a position.
    var canReorderTasks: Bool {
        canReorderTasks(in: primaryPane)
    }

    /// Whether `pane` currently shows Google's own order, top to bottom or
    /// reversed, so its rows can be moved into new positions. A reversed
    /// pane maps screen places back through `taskMovePreviousTaskID`.
    func canReorderTasks(in pane: TaskListPane) -> Bool {
        pane.sortOrder == .myOrder && pane.selectedViewID == nil
    }

    /// Whether `pane` shows Google's own order list by list, as All does. A
    /// task can then be dragged among its own list's, which only the iPhone
    /// and iPad app offers.
    func canReorderWithinLists(in pane: TaskListPane) -> Bool {
        savedView(in: pane).map { $0.sort == .byList && !$0.isSortReversed } ?? false
    }

    private static func sortOrderKey(for paneID: TaskListPaneID) -> String {
        switch paneID {
        case .primary: Constants.UserDefaults.taskSortOrderKey
        case .secondary: Constants.UserDefaults.secondaryTaskSortOrderKey
        }
    }

    private static func sortReversedKey(for paneID: TaskListPaneID) -> String {
        switch paneID {
        case .primary: Constants.UserDefaults.taskSortReversedKey
        case .secondary: Constants.UserDefaults.secondaryTaskSortReversedKey
        }
    }

    private static func selectedListIdKey(for paneID: TaskListPaneID) -> String {
        switch paneID {
        case .primary: Constants.UserDefaults.primarySelectedListIdKey
        case .secondary: Constants.UserDefaults.secondarySelectedListIdKey
        }
    }

    /// Menu-bar counter preference. Persisted; Off by default.
    var menuBarCounterMode: MenuBarCounterMode {
        didSet {
            userDefaults.set(menuBarCounterMode.rawValue, forKey: Constants.UserDefaults.menuBarCounterModeKey)
            guard menuBarCounterMode != oldValue else { return }
            if menuBarCounterMode == .off {
                stopMenuBarCountRefresh()
                // Reminders may still need the lists, less often.
                if isSignedIn { startMenuBarCountRefreshLoopIfNeeded() }
            } else if oldValue == .off {
                // Other lists have not been fetched while the counter was
                // off, or not as often.
                stopMenuBarCountRefresh()
                scheduleMenuBarCountRefresh()
            }
            // .openTasks <-> .dueToday needs no fetch; the count is recomputed from cache.
        }
    }

    /// Opens and closes the popover from any app; nil until the user records
    /// one in Settings. Persisted.
    private(set) var globalShortcut: GlobalShortcut?
    /// Why the shortcut last recorded, or the saved one at launch, was
    /// refused. Cleared by the next one that works.
    private(set) var globalShortcutRefusal: GlobalShortcutRefusal?
    /// Whether a popover the shortcut opens stays open when something else is
    /// clicked, as if pinned. Persisted; off by default.
    var shortcutKeepsPopoverOpen: Bool {
        didSet {
            userDefaults.set(shortcutKeepsPopoverOpen, forKey: Constants.UserDefaults.shortcutKeepsPopoverOpenKey)
        }
    }
    /// What a press does, once the menu bar app has asked for presses. Until
    /// then (tests, `--testing-window`) the shortcut is only stored.
    @ObservationIgnored private var globalShortcutHandler: (@MainActor () -> Void)?

    /// Makes the saved shortcut work, and any recorded later.
    func activateGlobalShortcut(onPress: @escaping @MainActor () -> Void) {
        globalShortcutHandler = onPress
        registerSavedGlobalShortcut()
    }

    /// nil removes the shortcut. One that is refused leaves the previous one
    /// in place and says why in `globalShortcutRefusal`.
    func setGlobalShortcut(_ shortcut: GlobalShortcut?) {
        if let shortcut {
            guard shortcut.hasRequiredModifier else { return }
            if systemShortcuts?.isReservedBySystem(shortcut) == true {
                globalShortcutRefusal = .usedByMacOS
                return
            }
            guard !shortcut.isLeftToApps else {
                globalShortcutRefusal = .leftToApps
                return
            }
            guard registerGlobalShortcut(shortcut) else {
                globalShortcutRefusal = .usedByAnotherApp
                return
            }
            userDefaults.set(try? JSONEncoder().encode(shortcut), forKey: Constants.UserDefaults.globalShortcutKey)
        } else {
            globalHotKeys?.unregister()
            userDefaults.removeObject(forKey: Constants.UserDefaults.globalShortcutKey)
        }
        globalShortcut = shortcut
        globalShortcutRefusal = nil
    }

    /// While Settings records a shortcut, the current one must not open the
    /// popover: pressing it again is a way to keep it.
    func setGlobalShortcutPaused(_ isPaused: Bool) {
        if isPaused {
            globalHotKeys?.unregister()
            globalShortcutRefusal = nil
        } else {
            registerSavedGlobalShortcut()
        }
    }

    private func registerSavedGlobalShortcut() {
        guard let globalShortcut else { return }
        globalShortcutRefusal = registerGlobalShortcut(globalShortcut) ? nil : .usedByAnotherApp
    }

    /// True as well when nobody has asked for presses yet.
    private func registerGlobalShortcut(_ shortcut: GlobalShortcut) -> Bool {
        guard let globalHotKeys, let globalShortcutHandler else { return true }
        return globalHotKeys.register(shortcut, onPress: globalShortcutHandler)
    }

    /// Account-wide count for the current `menuBarCounterMode`: 0 when signed
    /// out or Off. Reads each visible pane's live `tasks` for the list it
    /// shows and `taskCacheByListID` for every other known list, so local
    /// mutations committed through `commitTaskChange` show up immediately.
    var menuBarPendingCount: Int {
        pendingTaskCount(for: menuBarCounterMode)
    }

    /// Same as `menuBarPendingCount` for an explicit mode (used by tests and by
    /// the accessor above). Only lists present in `taskLists` (plus the lists
    /// the visible panes show) contribute, so a cache entry for a list that
    /// disappeared is ignored.
    func pendingTaskCount(for mode: MenuBarCounterMode, now: Date = Date()) -> Int {
        guard isSignedIn, mode != .off else { return 0 }
        var tasksByListID = taskCacheByListID
        var knownListIDs = Set(ordinaryLists.map(\.id))
        for pane in visiblePanes {
            guard let listId = pane.selectedListId, !settingsSync.isSettingsList(listId) else { continue }
            tasksByListID[listId] = pane.tasks
            knownListIDs.insert(listId)
        }
        return tasksByListID.reduce(0) { total, entry in
            guard knownListIDs.contains(entry.key) else { return total }
            return total + TaskMenu.pendingTaskCount(in: entry.value, mode: mode, now: now)
        }
    }

    /// Whether the periodic menu-bar count refresh loop is running (test probe).
    var isMenuBarCountRefreshLoopRunning: Bool { menuBarCountRefreshLoop != nil }

    var dueDateNotificationsEnabled: Bool {
        didSet {
            userDefaults.set(
                dueDateNotificationsEnabled,
                forKey: Constants.UserDefaults.dueDateNotificationsEnabledKey
            )
            if remindsAboutEveryList, menuBarCounterMode == .off, dueDateNotificationsEnabled != oldValue {
                if dueDateNotificationsEnabled {
                    scheduleMenuBarCountRefresh()
                } else {
                    stopMenuBarCountRefresh()
                }
            }
            // Enqueue synchronously so rapid flips run in flip order; each
            // operation re-reads the preference when it executes, so the
            // final notification state always matches the last flip.
            enqueueNotificationWork { [weak self] in
                guard let self else { return }
                if self.dueDateNotificationsEnabled {
                    await self.performDueDateNotificationSync()
                } else {
                    await self.dueDateNotificationService.removeAllNotifications()
                }
            }
        }
    }
    /// Reminders for every list, not only the ones on screen. The app turns
    /// it on. The sweep behind the menu-bar count loads the lists, whether or
    /// not the count shows.
    @ObservationIgnored var remindsAboutEveryList = false

    /// Whether the lists no pane shows are kept loaded too: for the menu-bar
    /// count, for reminders, or for both.
    private var loadsEveryList: Bool {
        menuBarCounterMode != .off || (remindsAboutEveryList && dueDateNotificationsEnabled)
    }

    let currentAppVersion: String
    /// Short git commit the running build was stamped with, or nil for builds
    /// made outside a git checkout.
    let currentBuildCommit: String?

    /// Version plus build commit, e.g. `1.3.0 (a1b2c3d)`. Unstamped builds
    /// show `dev` in place of the commit.
    var currentAppVersionDisplay: String {
        "\(currentAppVersion) (\(currentBuildCommit ?? "dev"))"
    }

    var selectedList: TaskList? {
        selectedList(in: primaryPane)
    }

    /// The list `pane` shows, if it is still one of `taskLists`.
    func selectedList(in pane: TaskListPane) -> TaskList? {
        taskLists.first { $0.id == pane.selectedListId }
    }

    var isShowingInitialTaskLoad: Bool {
        isSignedIn && !hasCompletedInitialTaskLoad && taskLists.isEmpty && tasks.isEmpty
    }

    /// Root-level tasks (no parent) in the user's chosen sort order.
    var rootTasks: [TaskItem] {
        rootTasks(in: primaryPane)
    }

    /// Root-level tasks of `pane` in the user's chosen sort order.
    func rootTasks(in pane: TaskListPane) -> [TaskItem] {
        sortedRoots(of: pane.tasks, in: pane)
    }

    /// Children of a given task, always ordered by Google's sibling position
    /// regardless of `taskSortOrder`.
    func subtasks(of taskID: String) -> [TaskItem] {
        subtasks(of: taskID, in: primaryPane)
    }

    func subtasks(of taskID: String, in pane: TaskListPane) -> [TaskItem] {
        tasksSortedByGooglePosition(pane.tasks.filter { $0.parent == taskID })
    }

    /// Whether search is currently active.
    var isSearching: Bool {
        primaryPane.isSearching
    }

    /// Tasks filtered by the current search text.
    /// When searching, includes tasks that match by title/notes, plus parents of matching subtasks.
    /// Returns all tasks when search text is empty.
    var searchFilteredTasks: [TaskItem] {
        searchFilteredTasks(in: primaryPane)
    }

    /// `pane`'s tasks filtered by that pane's search text (all of them while
    /// the filter is empty); parents of matching subtasks are included.
    func searchFilteredTasks(in pane: TaskListPane) -> [TaskItem] {
        guard pane.isSearching else { return pane.tasks }

        // Build the visible set: direct matches + parents of matching subtasks
        let directMatchIDs = directSearchMatchIDs(in: pane)
        var visibleIDs = directMatchIDs
        // Not where subtasks are rows of their own.
        let isFlat = savedView(in: pane)?.show.isFlat == true
        for task in pane.tasks where !isFlat && directMatchIDs.contains(task.id) {
            if let parentID = task.parent {
                visibleIDs.insert(parentID)
            }
        }

        return pane.tasks.filter { visibleIDs.contains($0.id) }
    }

    /// Number of tasks that directly match the current search text. Parents
    /// shown only as context for a matching subtask are not counted.
    var searchMatchCount: Int {
        searchMatchCount(in: primaryPane)
    }

    func searchMatchCount(in pane: TaskListPane) -> Int {
        guard pane.isSearching else { return 0 }
        return directSearchMatchIDs(in: pane).count
    }

    /// IDs of tasks whose title or notes match the pane's search text.
    private func directSearchMatchIDs(in pane: TaskListPane) -> Set<String> {
        let query = pane.searchText.lowercased()
        return Set(pane.tasks.filter { taskMatchesQuery($0, query: query) }.map(\.id))
    }

    /// Root-level tasks from the search-filtered set, in the chosen sort order.
    var searchFilteredRootTasks: [TaskItem] {
        searchFilteredRootTasks(in: primaryPane)
    }

    func searchFilteredRootTasks(in pane: TaskListPane) -> [TaskItem] {
        sortedRoots(of: searchFilteredTasks(in: pane), in: pane)
    }

    /// Subtasks of a given task from the search-filtered set, in Google order.
    func searchFilteredSubtasks(of taskID: String) -> [TaskItem] {
        searchFilteredSubtasks(of: taskID, in: primaryPane)
    }

    func searchFilteredSubtasks(of taskID: String, in pane: TaskListPane) -> [TaskItem] {
        tasksSortedByGooglePosition(searchFilteredTasks(in: pane).filter { $0.parent == taskID })
    }

    func taskMatchesQuery(_ task: TaskItem, query: String) -> Bool {
        if task.title.lowercased().contains(query) { return true }
        if let notes = task.notes, notes.lowercased().contains(query) { return true }
        return false
    }

    /// Tasks of a list as the app currently knows them: the visible pane
    /// showing it, else the cache; empty when the list was never loaded.
    func tasks(in listID: String) -> [TaskItem] {
        if let pane = visiblePanes.first(where: { $0.selectedListId == listID }) {
            return pane.tasks
        }
        return taskCacheByListID[listID] ?? []
    }

    /// How many open tasks a list has, subtasks included; nil until it has
    /// been fetched, and for a settings list, whose tasks are nothing to do.
    func openTaskCount(ofListID listID: String) -> Int? {
        guard let tasks = taskCacheByListID[listID], !partiallyCachedListIDs.contains(listID),
              !settingsSync.isSettingsList(listID)
        else { return nil }
        return tasks.filter { !$0.isCompleted }.count
    }

    // MARK: - Views

    private static let viewSelectionPrefix = "view:"

    /// The views from the settings list, in the order they came: new ones, and
    /// changed ones TaskMenu comes with, which have the same ID. They hold no
    /// tasks: those come from each list's cache, as in the fixed views.
    private(set) var savedViews: [SavedView] = []

    func view(withID id: UUID) -> SavedView? {
        let own = savedViews.first { $0.id == id }, shipped = SettingsDefaults.view(withID: id)
        // The demo has none of the lists a changed one may name.
        return isDemoMode ? shipped ?? own : own ?? shipped
    }

    /// The views TaskMenu comes with, each as the settings list changed it,
    /// then the ones people added there.
    var allViews: [SavedView] {
        let defaults = SettingsDefaults.views
        return defaults.map { view(withID: $0.id) ?? $0 }
            + savedViews.filter { view in !defaults.contains { $0.id == view.id } }
    }

    /// Adds `view`, or replaces the one with its ID. A pane showing it
    /// follows at once.
    func saveView(_ view: SavedView) {
        if let index = savedViews.firstIndex(where: { $0.id == view.id }) {
            savedViews[index] = view
        } else {
            savedViews.append(view)
        }
        SavedViewStore.save(savedViews, to: userDefaults)
        for pane in visiblePanes where pane.selectedViewID == view.id {
            pane.searchText = view.searchText
            rebuildView(in: pane)
            // Lists it has now may never have been fetched.
            if shownListIDs(in: pane).contains(where: { taskCacheByListID[$0] == nil }) {
                Task { [weak self] in await self?.refreshTasks(in: pane) }
            }
        }
    }

    /// Its lists and tasks stay. A pane showing it goes back to a list, or to
    /// the view as TaskMenu comes with it.
    func deleteView(_ id: UUID) {
        savedViews.removeAll { $0.id == id }
        SavedViewStore.save(savedViews, to: userDefaults)
        for pane in [primaryPane, secondaryPane] where pane.selectedViewID == id {
            if let view = view(withID: id) {
                pane.searchText = view.searchText
                rebuildView(in: pane)
                Task { [weak self] in await self?.refreshTasks(in: pane) }
                continue
            }
            let listID = pane.id == .primary
                ? taskLists.first?.id
                : TaskListPane.defaultSecondaryListID(in: ordinaryLists, after: primaryPane.selectedListId)
            setSelectedList(listID, in: pane)
            pane.searchText = ""
            if let listID {
                showCachedTasks(of: listID, in: pane)
                Task { [weak self] in await self?.refreshTasks(in: pane) }
            } else {
                pane.tasks = []
            }
        }
    }

    /// The view `pane` shows; nil while it shows a list.
    func savedView(in pane: TaskListPane) -> SavedView? {
        pane.selectedViewID.flatMap(view(withID:))
    }

    /// The time views go by; tests set it.
    var now: Date { currentDate() }

    func fixedView(in pane: TaskListPane) -> FixedView? {
        pane.selectedViewID.flatMap(FixedView.init(id:))
    }

    /// The fixed view `pane` shows under its headings; nil also for one that
    /// was changed so that they no longer fit.
    func viewWithHeadings(in pane: TaskListPane) -> FixedView? {
        guard let view = savedView(in: pane), let fixed = FixedView(id: view.id), fixed.keepsHeadings(in: view)
        else { return nil }
        return fixed
    }

    /// The view's name or the list's title.
    func paneTitle(_ pane: TaskListPane) -> String {
        savedView(in: pane)?.name ?? selectedList(in: pane)?.title ?? "Tasks"
    }

    /// The lists whose tasks `pane` shows.
    private func shownListIDs(in pane: TaskListPane) -> [String] {
        if let view = savedView(in: pane) { return view.lists(in: ordinaryLists).map(\.id) }
        return pane.selectedListId.map { [$0] } ?? []
    }

    /// Switches `pane` (the primary when nil) to a view: the known tasks
    /// right away, then every list of it is refreshed.
    func selectView(_ id: UUID, in pane: TaskListPane? = nil) async {
        let pane = pane ?? primaryPane
        guard view(withID: id) != nil else { return }
        selectViewWithoutRefresh(id, in: pane)
        await refreshTasks(in: pane, skippingRecent: true)
    }

    /// The view with its lists' tasks as last loaded.
    func selectViewWithoutRefresh(_ id: UUID, in pane: TaskListPane) {
        guard view(withID: id) != nil else { return }
        if pane.id == .primary, let listID = pane.selectedListId {
            userDefaults.set(listID, forKey: Constants.UserDefaults.widgetListIdKey)
        }
        pane.selectedListId = nil
        pane.selectedViewID = id
        pane.searchText = savedView(in: pane)?.searchText ?? ""
        userDefaults.set(Self.viewSelectionPrefix + id.uuidString, forKey: Self.selectedListIdKey(for: pane.id))
        rebuildView(in: pane)
    }

    /// Fills every visible view from the lists' caches. Runs whenever those
    /// or the lists change, and when the day does.
    func rebuildViews() {
        for pane in visiblePanes { rebuildView(in: pane) }
    }

    private func rebuildView(in pane: TaskListPane) {
        guard let view = savedView(in: pane) else { return }
        let now = currentDate()
        var merged: [TaskItem] = []
        var listIDByTaskID: [String: String] = [:]
        for list in view.lists(in: ordinaryLists) {
            for task in taskCacheByListID[list.id] ?? []
            where (view.showsCompleted || !task.isCompleted) && view.show.includes(task, now: now) {
                // On two lists for a moment while a move is on its way.
                guard listIDByTaskID.updateValue(list.id, forKey: task.id) == nil else { continue }
                merged.append(task)
            }
        }
        if pane.viewListIDByTaskID != listIDByTaskID { pane.viewListIDByTaskID = listIDByTaskID }
        if pane.tasks != merged { pane.tasks = merged }
        // The same tasks are under other headings the next day.
        let today = Calendar.current.startOfDay(for: now)
        if pane.viewDay != today { pane.viewDay = today }
    }

    /// Draws a refresh once, not for each list that arrives: a view of many
    /// tasks takes a while. A slow one shows what it has every second.
    private func rebuildViewsSoon() {
        guard viewRebuildTask == nil else { return }
        viewRebuildTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            viewRebuildTask = nil
            rebuildViews()
        }
    }

    private func rebuildViewsNow() {
        viewRebuildTask?.cancel()
        viewRebuildTask = nil
        rebuildViews()
    }

    @ObservationIgnored private var viewRebuildTask: Task<Void, Never>?
    /// While a refresh of a view stores one of its lists.
    @ObservationIgnored private var storesViewAnswer = false

    /// Top-level rows of `tasks`: by `pane`'s sort, or by its view's rules.
    private func sortedRoots(of tasks: [TaskItem], in pane: TaskListPane) -> [TaskItem] {
        guard let view = savedView(in: pane) else {
            return tasksSorted(tasks.filter { $0.parent == nil }, by: pane.sortOrder, reversed: pane.isSortReversed)
        }
        return SavedViewSorting.sorted(
            view.show.roots(of: tasks), by: view.sort, reversed: view.isSortReversed,
            listIDByTaskID: pane.viewListIDByTaskID, lists: view.lists(in: ordinaryLists)
        )
    }

    /// The list `taskID` belongs to as `pane` shows it. In a view also for a
    /// task the view hides, which can still be open in the editor. A settings
    /// list's task is found there even after the list was hidden and the pane
    /// moved on.
    func listID(ofTaskID taskID: String, in pane: TaskListPane) -> String? {
        let settingsList = taskCacheByListID.first { listID, tasks in
            settingsSync.isSettingsList(listID) && tasks.contains { $0.id == taskID }
        }
        if let settingsList { return settingsList.key }
        guard pane.selectedViewID != nil else { return pane.selectedListId }
        return pane.viewListIDByTaskID[taskID]
            ?? taskLists.first { taskCacheByListID[$0.id]?.contains { $0.id == taskID } == true }?.id
    }

    /// The tasks of the list `taskID` is in, those a view hides included.
    func siblingTasks(ofTaskID taskID: String, in pane: TaskListPane) -> [TaskItem] {
        guard pane.selectedViewID != nil else { return pane.tasks }
        return listID(ofTaskID: taskID, in: pane).map(tasks(in:)) ?? []
    }

    /// The list picked for tasks added in a view, see `newTaskList`. Only the
    /// iPhone and iPad app has the setting.
    private(set) var newTaskListID: String?

    /// Where a task added in a view goes: the picked list, else the default
    /// account's default list, which Google lists first.
    var newTaskList: TaskList? {
        ordinaryLists.first { $0.id == newTaskListID }
            ?? taskLists.first { isSameAccount($0.accountID, defaultSession?.account?.id) }
            ?? taskLists.first
    }

    /// Nil goes back to the default account's default list.
    func setNewTaskList(_ listID: String?) {
        newTaskListID = listID
        // An ID from before Google has the list is not kept: it changes.
        guard !isDemoMode, listID.map(PendingEditQueue.isTemporaryID) != true else { return }
        userDefaults.set(listID, forKey: Constants.UserDefaults.newTaskListIDKey)
    }

    /// Where a task added in `pane`'s view goes: the list the view names, else
    /// `newTaskList`, or in a view of only some lists its first one. Nil
    /// outside a view, and in one of completed tasks, which takes no new ones.
    func addTargetList(in pane: TaskListPane) -> TaskList? {
        guard let view = savedView(in: pane), view.show != .completed else { return nil }
        let lists = view.lists(in: ordinaryLists)
        if let list = lists.first(where: { $0.id == view.defaultListID }) { return list }
        return view.includesEveryAccount ? newTaskList : lists.first
    }

    /// How many open tasks `view` shows, subtasks included; nil until each
    /// of its lists has been fetched.
    func openTaskCount(of view: SavedView) -> Int? {
        let now = currentDate()
        var count = 0
        for list in view.lists(in: ordinaryLists) {
            guard let tasks = taskCacheByListID[list.id], !partiallyCachedListIDs.contains(list.id) else { return nil }
            count += tasks.filter { !$0.isCompleted && view.show.includes($0, now: now) }.count
        }
        return count
    }

    /// The list a row in `pane`'s view names; nil outside a view.
    func listTag(for task: TaskItem, in pane: TaskListPane) -> String? {
        guard pane.selectedViewID != nil,
              let listID = pane.viewListIDByTaskID[task.id],
              let list = taskLists.first(where: { $0.id == listID })
        else { return nil }
        return SavedViewPresentation.rowTag(for: list, among: taskLists, accountName: accountName(ofList: list))
    }

    /// All names the list in its headings, and a subtask is in the list of the
    /// task above it, unless it is a row of its own.
    func namesListInRow(of task: TaskItem, in pane: TaskListPane) -> Bool {
        guard let view = savedView(in: pane) else { return false }
        return view.show.isFlat || (viewWithHeadings(in: pane) == nil && task.parent == nil)
    }

    /// The heading over a list's tasks in All: "Errands", with the account
    /// too when there are several.
    func listHeading(forListID listID: String) -> String? {
        guard let list = taskLists.first(where: { $0.id == listID }) else { return nil }
        guard hasSeveralAccounts, let account = accountName(ofList: list) else { return list.title }
        return "\(list.title) · \(account)"
    }

    private func accountName(ofList list: TaskList) -> String? {
        accounts.first { $0.id == list.accountID }?.displayName
    }

    /// Refreshes every list `panes` show, at least one of them a view, a few
    /// at a time. `skippingRecent` leaves out a view's lists that were
    /// fetched in the last few minutes: each is a request.
    private func loadViews(in panes: [TaskListPane], skippingRecent: Bool) async {
        // Same reason as `loadTaskLists()`: queued edits are sent first.
        if !isDemoMode, !pendingEdits.isEmpty {
            startPendingEditSync()
            return
        }
        var listIDs: [String] = []
        for pane in panes {
            pane.taskLoadRequestID += 1
            pane.isLoading = true
            listIDs += shownListIDs(in: pane).filter { listID in
                !listIDs.contains(listID)
                    && !(skippingRecent && pane.selectedViewID != nil && wasFetchedRecently(listID))
            }
        }
        isLoading = true
        let requests = panes.map { (pane: $0, id: $0.taskLoadRequestID) }
        defer {
            for request in requests where request.pane.taskLoadRequestID == request.id {
                request.pane.isLoading = false
            }
            isLoading = primaryPane.isLoading || secondaryPane.isLoading
        }

        var failures: [(listID: String, error: any Error)] = []
        var fetchedAny = false
        for start in stride(from: 0, to: listIDs.count, by: Self.viewFetchesAtOnce) {
            let batch = listIDs[start..<min(start + Self.viewFetchesAtOnce, listIDs.count)]
            let fetches = batch.map { listID in
                (listID: listID, result: Task { [weak self] in await self?.fetchIntoCache(listID) })
            }
            for fetch in fetches {
                switch await fetch.result.value {
                case .success: fetchedAny = true
                case .failure(let error): failures.append((fetch.listID, error))
                case nil: break
                }
            }
        }
        rebuildViewsNow()
        if fetchedAny, failures.isEmpty { tasksUpdatedDate = currentDate() }
        guard isSignedIn, requests.contains(where: { $0.pane.taskLoadRequestID == $0.id }) else { return }
        await handleViewFailures(failures, fetchedAny: fetchedAny)
        guard isSignedIn else { return }
        await syncDueDateNotificationsIfNeeded()
    }

    private static let viewFetchesAtOnce = 4

    /// Fetches one of a view's lists. Nil when it wasn't asked for, or is no
    /// longer needed.
    private func fetchIntoCache(_ listID: String) async -> Result<Void, any Error>? {
        // Its account may have been removed since the refresh started.
        func isListed() -> Bool { taskLists.contains { $0.id == listID } }
        guard isSignedIn, isListed() else { return nil }
        // Checked before each: Google's answer would not have a change made
        // since the refresh started and still on its way there, and would
        // undo it on screen.
        guard pendingEdits.isEmpty, !hasUnconfirmedMove(in: listID), !hasUnansweredChange(in: listID) else { return nil }
        let generation = taskGeneration(of: listID)
        let requestStartedAt = Date()
        do {
            let fetched = try await api.listTasks(listId: listID)
            // Dropped as in `loadTasks(for:into:)`.
            guard isSignedIn, generation == taskGeneration(of: listID), isListed() else { return nil }
            for pane in visiblePanes where pane.selectedListId == listID { pane.tasks = fetched }
            storesViewAnswer = true
            cacheFetchedTasks(fetched, for: listID, requestStartedAt: requestStartedAt)
            storesViewAnswer = false
            rebuildViewsSoon()
            return .success(())
        } catch {
            return isSignedIn && isListed() ? .failure(error) : nil
        }
    }

    /// One message for all of a view's lists that couldn't be refreshed.
    private func handleViewFailures(_ failures: [(listID: String, error: any Error)], fetchedAny: Bool) async {
        for failure in failures where Self.endsSession(failure.error) {
            guard isSignedIn else { return }
            handleError(failure.error)
        }
        guard isSignedIn, let failure = failures.first(where: { !Self.endsSession($0.error) }) else { return }
        if let missing = failures.first(where: { isMissingListError($0.error) }), !isRecoveringFromMissingList {
            // As in `loadTasks(for:into:)`.
            isRecoveringFromMissingList = true
            taskCacheByListID[missing.listID] = nil
            partiallyCachedListIDs.remove(missing.listID)
            await loadTaskLists()
            isRecoveringFromMissingList = false
        } else if fetchedAny, Self.isNetworkError(failure.error),
                  let list = taskLists.first(where: { $0.id == failure.listID }) {
            // The app is online: other lists came through.
            errorMessage = "Couldn’t refresh \(listHeading(forListID: list.id) ?? list.title). Its tasks may be out of date."
        } else {
            handleError(failure.error)
        }
    }

    /// Expands a parent task so its subtasks are visible. Used when a new
    /// subtask row has to be shown under a collapsed parent.
    func expandTask(_ taskID: String) {
        primaryPane.expandTask(taskID)
    }

    /// Toggle collapse state for a parent task.
    func toggleCollapsed(_ taskID: String) {
        primaryPane.toggleCollapsed(taskID)
    }

    /// The same settings on every device, through a hidden list.
    let settingsSync: SettingsSync

    /// The sign-in of the first slot's account, the only one while the app has
    /// a single account. Signing out through it signs out of all of them.
    private let authService: GoogleAuthService
    /// Nil in tests and wherever only one account is possible.
    private let accountProvider: (any GoogleAccountProviding)?
    private let accountRouter: AccountRoutingTasksAPI?
    /// `authService`'s session.
    private let firstSlotSession: GoogleAccountSession
    /// Every account, in the user's order, including those that have to sign
    /// in again. Never empty: without any it holds `firstSlotSession`.
    @ObservationIgnored private var accountSessions: [GoogleAccountSession] = []
    @ObservationIgnored private var defaultAccountID: String?
    /// `accountSessions` as the views show them.
    private var listedAccounts: [SignedInAccount] = []
    /// The account of each list created here that Google has no id for yet.
    @ObservationIgnored private var accountIDByTemporaryListID: [String: String] = [:]
    /// The accounts of lists that left with a removed account or a refused
    /// sign-in. What was being typed in one is saved a moment later.
    @ObservationIgnored private var accountIDByHiddenListID: [String: String] = [:]
    /// Google's account chooser is open for Add Account or Sign In Again.
    private(set) var isAddingAccount = false
    /// Why the last change to the accounts failed, shown in Settings > Account
    /// where it was made. Cleared by the next one.
    private(set) var accountErrorMessage: String?
    /// Held separately so demo mode can swap `api` out and restore it on exit.
    private let liveAPI: any TasksAPIProtocol
    private var api: any TasksAPIProtocol
    private let userDefaults: UserDefaults
    private let dueDateNotificationService: any DueDateNotificationServicing
    /// Keeps the shared widget snapshot current. Every call site that
    /// touches it goes through `publishCatalogToWidget()`,
    /// `publishListToWidget(_:tasks:requestStartedAt:)`, or
    /// `publishDefaultListIDToWidget(_:)`, which skip demo mode so sample
    /// data never reaches a production publisher. See
    /// `TaskMenu/WidgetSupport/TaskWidgetSnapshotPublisher.swift`.
    private let widgetSnapshotPublisher: any TaskWidgetSnapshotPublishing
    /// Saves the account's lists and fully fetched tasks so the next launch
    /// can show them before Google answers, or with no connection. Written
    /// through `scheduleTaskCacheSave()`, cleared by `clearSignedInState()`,
    /// and never touched in demo mode.
    private let taskCacheStore: any TaskCacheStoring
    /// The debounced save waiting to run; replaced by each new change.
    private var taskCacheSaveTask: Task<Void, Never>?
    /// Debounce for `scheduleTaskCacheSave()`; tests inject zero.
    private let taskCacheSaveDelay: Duration
    /// The clock for the saved task cache: its save time and the offline
    /// message's "today" check. Tests inject a fixed date.
    private let currentDate: @Sendable () -> Date
    /// Keeps `pendingEdits` and `pendingEditConflicts` across launches.
    private let pendingEditStore: any PendingEditStoring
    /// Completions tapped in the widget while offline, waiting in the App
    /// Group for this app to queue them (`importWidgetCompletions()`).
    private let widgetPendingCompletions: any TaskWidgetPendingCompletionStoring
    /// Widget completions taken into the queue, with the task each is for.
    /// Their entries keep the task hidden in the widget until they are
    /// settled (`savePendingEdits()`).
    @ObservationIgnored private var takenWidgetCompletions: [UUID: String] = [:]
    /// Reports network path changes; nil means "always online".
    private let networkMonitor: (any NetworkPathMonitoring)?
    /// The Mac's hot keys and its own shortcuts; nil where there are none.
    private let globalHotKeys: (any GlobalHotKeyRegistering)?
    private let systemShortcuts: (any SystemShortcutChecking)?
    /// The one-time thank-you card. Demo mode neither counts toward it nor
    /// shows it.
    private let supportCard: SupportCard

    /// In-memory cache of visible tasks keyed by task list.
    private var taskCacheByListID: [String: [TaskItem]] = [:] {
        didSet { if !storesViewAnswer { rebuildViews() } }
    }
    /// Lists whose locally known tasks are not the list: a cache entry seeded
    /// by `moveTask(_:toList:)` before the list was ever fetched (only the
    /// moved task trees), or a list a pane was pointed at before its first
    /// fetch landed (the pane shows an empty placeholder meanwhile). Reminders
    /// are never synced from such state (a sync removes every pending and
    /// delivered reminder of the list that is not in the array it is handed,
    /// and forgets what it already fired); the next full fetch of the list
    /// clears the mark.
    private var partiallyCachedListIDs: Set<String> = []
    /// Bumped when lists go away (a sign-out, a removed account, a deleted
    /// list), so that no load in flight writes them back.
    private var taskStateGeneration = 0
    /// Bumped by every committed local change to a list's tasks, so that a
    /// load of that list whose server snapshot predates the change is dropped.
    /// Loads of other lists go on.
    @ObservationIgnored private var taskChangeCounts: [String: Int] = [:]

    /// What a load of one list compares before and after its request.
    private struct TaskGeneration: Equatable {
        let state: Int
        let changes: Int
    }

    private func taskGeneration(of listID: String) -> TaskGeneration {
        TaskGeneration(state: taskStateGeneration, changes: taskChangeCounts[listID, default: 0])
    }
    /// Tail of the FIFO chain that serializes notification-service work.
    private var notificationWorkTask: Task<Void, Never>?
    /// Pacing of the background count refresh loop; tests inject a short value.
    private let menuBarCountRefreshInterval: Duration
    /// The periodic loop; nil while nothing needs the other lists
    /// (`loadsEveryList`) or the app is signed out.
    private var menuBarCountRefreshLoop: Task<Void, Never>?
    /// The sweep currently fetching lists, so ticks and re-triggers never overlap.
    private var menuBarCountRefreshTask: Task<Void, Never>?
    /// Identifies the sweep that owns `menuBarCountRefreshTask`; a cancelled
    /// sweep that unwinds after its replacement started must not clear the slot.
    private var menuBarCountSweepID = 0
    /// `keepShownTasksFresh` and the refresh it has running.
    @ObservationIgnored private var shownRefreshLoop: Task<Void, Never>?
    @ObservationIgnored private var shownRefreshTask: Task<Void, Never>?

    init(
        authService: GoogleAuthService = GoogleAuthService(),
        api: (any TasksAPIProtocol)? = nil,
        userDefaults: UserDefaults = .standard,
        dueDateNotificationService: any DueDateNotificationServicing = DueDateNotificationService(),
        widgetSnapshotPublisher: any TaskWidgetSnapshotPublishing = TaskWidgetSnapshotPublisher(),
        taskCacheStore: any TaskCacheStoring = NoOpTaskCacheStore(),
        taskCacheSaveDelay: Duration = .seconds(1),
        currentDate: @escaping @Sendable () -> Date = { Date() },
        pendingEditStore: any PendingEditStoring = NoOpPendingEditStore(),
        widgetPendingCompletions: any TaskWidgetPendingCompletionStoring = NoOpTaskWidgetPendingCompletionStore(),
        networkMonitor: (any NetworkPathMonitoring)? = nil,
        globalHotKeys: (any GlobalHotKeyRegistering)? = nil,
        systemShortcuts: (any SystemShortcutChecking)? = nil,
        menuBarCountRefreshInterval: Duration = .seconds(5 * 60),
        currentAppVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0",
        currentBuildCommit: String? = Bundle.main.infoDictionary?["GITCommitHash"] as? String,
        accountProvider: (any GoogleAccountProviding)? = nil,
        settingsSync: SettingsSync? = nil
    ) {
        self.settingsSync = settingsSync ?? SettingsSync(userDefaults: userDefaults, now: currentDate)
        self.authService = authService
        self.accountProvider = accountProvider
        let firstSlotAPI = api ?? GoogleTasksAPI(authService: authService)
        self.firstSlotSession = GoogleAccountSession(account: nil, auth: authService, api: firstSlotAPI)
        let accountRouter = accountProvider.map { _ in AccountRoutingTasksAPI(mainAPI: firstSlotAPI) }
        self.accountRouter = accountRouter
        let liveAPI: any TasksAPIProtocol = accountRouter ?? firstSlotAPI
        self.liveAPI = liveAPI
        self.api = liveAPI
        self.userDefaults = userDefaults
        self.dueDateNotificationService = dueDateNotificationService
        self.widgetSnapshotPublisher = widgetSnapshotPublisher
        self.taskCacheStore = taskCacheStore
        self.taskCacheSaveDelay = taskCacheSaveDelay
        self.currentDate = currentDate
        self.pendingEditStore = pendingEditStore
        self.widgetPendingCompletions = widgetPendingCompletions
        self.networkMonitor = networkMonitor
        self.globalHotKeys = globalHotKeys
        self.systemShortcuts = systemShortcuts
        self.supportCard = SupportCard(userDefaults: userDefaults)
        self.menuBarCountRefreshInterval = menuBarCountRefreshInterval
        self.currentAppVersion = currentAppVersion
        let trimmedBuildCommit = currentBuildCommit?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.currentBuildCommit = (trimmedBuildCommit?.isEmpty ?? true) ? nil : trimmedBuildCommit
        self.dueDateNotificationsEnabled = userDefaults.object(
            forKey: Constants.UserDefaults.dueDateNotificationsEnabledKey
        ) as? Bool ?? true
        // An unknown stored value falls back to the default rather than crashing.
        // Assigned to the panes directly: `setSortOrder` would write straight
        // back to defaults while restoring them.
        for pane in [primaryPane, secondaryPane] {
            pane.sortOrder = userDefaults.string(forKey: Self.sortOrderKey(for: pane.id))
                .flatMap(TaskSortOrder.init(rawValue:)) ?? .myOrder
            pane.isSortReversed = userDefaults.bool(forKey: Self.sortReversedKey(for: pane.id))
            // Restored, not selected: `loadTaskLists` drops the id if the list
            // is gone by the time the account's lists come back.
            let selection = userDefaults.string(forKey: Self.selectedListIdKey(for: pane.id))
            if let selection, selection.hasPrefix(Self.viewSelectionPrefix) {
                pane.selectedViewID = UUID(uuidString: String(selection.dropFirst(Self.viewSelectionPrefix.count)))
            } else {
                pane.selectedListId = selection
            }
        }
        self.newTaskListID = userDefaults.string(forKey: Constants.UserDefaults.newTaskListIDKey)
        self.menuBarCounterMode = userDefaults.string(forKey: Constants.UserDefaults.menuBarCounterModeKey)
            .flatMap(MenuBarCounterMode.init(rawValue:)) ?? .off
        self.globalShortcut = userDefaults.data(forKey: Constants.UserDefaults.globalShortcutKey)
            .flatMap { try? JSONDecoder().decode(GlobalShortcut.self, from: $0) }
        self.sideBySideListsEnabled = userDefaults.object(
            forKey: Constants.UserDefaults.sideBySideListsEnabledKey
        ) as? Bool ?? false
        self.hasCustomPopoverSize = [false, true].contains {
            userDefaults.object(forKey: Self.popoverSizeKey(sideBySide: $0)) != nil
        }
        self.reduceTransparency = userDefaults.bool(forKey: Constants.UserDefaults.reduceTransparencyKey)
        self.isPopoverPinned = userDefaults.bool(forKey: Constants.UserDefaults.popoverPinnedKey)
        self.shortcutKeepsPopoverOpen = userDefaults.bool(
            forKey: Constants.UserDefaults.shortcutKeepsPopoverOpenKey
        )
        self.notesPreviewEnabled = userDefaults.object(
            forKey: Constants.UserDefaults.notesPreviewEnabledKey
        ) as? Bool ?? true
        self.markdownNotesEnabled = userDefaults.object(
            forKey: Constants.UserDefaults.markdownNotesEnabledKey
        ) as? Bool ?? true
        self.taskTextScale = TaskTextSize.snapped(
            userDefaults.object(forKey: Constants.UserDefaults.taskTextScaleKey) as? Double ?? TaskTextSize.normal
        )
        self.savedViews = SavedViewStore.load(from: userDefaults)
        for pane in [primaryPane, secondaryPane] {
            // A view opens with its own filter.
            pane.searchText = savedView(in: pane)?.searchText ?? ""
        }
        accountRouter?.accountIDOfList = { [weak self] in self?.accountID(ofList: $0) }
        openAccountSessions()
        self.isSignedIn = authService.isSignedIn || hasWorkingAccount
        self.googleAccountProfile = shownAccountProfile
        if isSignedIn {
            restoreSavedTasks()
            restorePendingEdits()
            importWidgetCompletions()
        } else if !isKeychainLocked {
            // The widget can sign the app out by deleting the shared
            // credentials after Google rejects them; the signed-out
            // account's saved tasks must not stay on disk.
            // The edits still waiting do, as after any sign-out the user did
            // not ask for: `completeSignIn` gives them back to their account.
            taskCacheStore.clear()
        }
        networkMonitor?.start { [weak self] isSatisfied in
            self?.networkPathChanged(isSatisfied: isSatisfied)
        }
        self.settingsSync.host = self
        #if os(iOS)
        // The iOS app has no switch for it yet: it only hides the list.
        self.settingsSync.launched(onNewDevice: false)
        #else
        self.settingsSync.launched(onNewDevice: !isSignedIn && accountSessions.allSatisfy { $0.account == nil })
        #endif
        self.settingsSync.watchSettings()
    }

    /// After a restart, iOS can launch the app in the background before the
    /// first unlock. The sign-in can't be read then, which does not mean that
    /// there is none.
    private var isKeychainLocked: Bool {
        do {
            _ = try accountProvider?.accountList()
            return false
        } catch KeychainError.readFailed(errSecInteractionNotAllowed) {
            return true
        } catch {
            return false
        }
    }

    var showsSupportCard: Bool { isSignedIn && !isDemoMode && supportCard.isShown }

    /// The popover is opening, the only time the card may appear.
    func updateSupportCard() {
        guard isSignedIn, !isDemoMode else { return }
        supportCard.popoverOpened(at: currentDate())
    }

    /// The card was answered, or a tip was left without it.
    func dismissSupportCard() {
        supportCard.answer()
    }

    private func countForSupportCard(isCompleted: Bool) {
        guard !isDemoMode else { return }
        supportCard.taskToggled(isCompleted: isCompleted)
    }

    // MARK: - Accounts

    /// Every account, in the user's order; empty when signed out and in demo
    /// mode, and until the only account is identified.
    var accounts: [SignedInAccount] {
        isSignedIn && !isDemoMode ? listedAccounts : []
    }

    /// Whether lists are grouped by account.
    var hasSeveralAccounts: Bool { accounts.count > 1 }

    var canAddAccount: Bool { accountProvider != nil && isSignedIn && !isDemoMode }

    /// The session behind `googleAccountProfile`: the first slot's while it
    /// works, else the first that does.
    private var shownAccountSession: GoogleAccountSession {
        let working = accountSessions.filter { !$0.needsSignIn }
        return working.first { $0 === firstSlotSession } ?? working.first ?? firstSlotSession
    }

    private var shownAccountProfile: GoogleAccountProfile? {
        let session = shownAccountSession
        if session === firstSlotSession {
            if let profile = authService.accountProfile { return profile }
            // Refused, but not ended yet: the email is still needed.
            guard isFirstSlotRefused else { return nil }
            return GoogleAccountProfile(email: session.email, sub: session.account?.id)
        }
        return session.account.map { GoogleAccountProfile(email: $0.email, sub: $0.id) }
    }

    private var hasWorkingAccount: Bool { accountSessions.contains { !$0.needsSignIn } }

    /// The emails of the accounts signed in now; nil for one not known.
    private var signedInEmails: [String?] {
        guard accountSessions.count > 1 else { return [googleAccountProfile?.email] }
        return accountSessions.filter { !$0.needsSignIn }.map(\.email)
    }

    private var emailsToSignInAgain: [String] {
        guard accountSessions.count > 1 else { return [] }
        return accountSessions.filter(\.needsSignIn).compactMap(\.email)
    }

    /// Matches the sessions to the stored accounts, keeping those already
    /// open. Called at launch and after every change to the accounts.
    ///
    /// A session Google has just refused stays as it is: `endSession(after:)`
    /// ends it, which also sets its unsent edits aside.
    private func openAccountSessions() {
        let isFirstSlotRefused = isFirstSlotRefused
        if !isFirstSlotRefused {
            firstSlotSession.account = nil
            firstSlotSession.needsSignIn = !authService.isSignedIn
            firstSlotSession.lastKnownEmail = authService.accountProfile?.displayEmail
        }
        // A list that can't be read is left alone, and the first slot's
        // account still works.
        let list = accountProvider.flatMap { try? $0.accountList() } ?? GoogleAccountList()
        // Until it is identified, the list may name another account for it.
        let isFirstSlotKnown = isFirstSlotRefused
            ? firstSlotSession.account != nil
            : !authService.needsAccountIdentification
        var sessions: [GoogleAccountSession] = []
        for account in list.accounts {
            let session: GoogleAccountSession
            if account.id == list.firstSlotAccountID {
                guard isFirstSlotKnown else { continue }
                session = firstSlotSession
            } else if let open = accountSessions.first(where: { $0 !== firstSlotSession && $0.account?.id == account.id }) {
                session = open
                if let auth = open.auth {
                    if auth.isSignedIn { open.needsSignIn = false } else if !isSignedIn { open.needsSignIn = true }
                }
            } else if let accountProvider {
                session = accountProvider.makeSession(for: account)
            } else {
                continue
            }
            session.account = account
            sessions.append(session)
        }
        if !sessions.contains(where: { $0 === firstSlotSession }), !firstSlotSession.needsSignIn || sessions.isEmpty {
            sessions.insert(firstSlotSession, at: 0)
        }
        accountSessions = sessions
        accountRouter?.sessions = sessions
        defaultAccountID = list.resolvedDefaultAccountID
        listAccounts()
        tagTaskLists()
    }

    /// Google refused the first slot's sign-in, but the session here has not
    /// ended yet: a request for the profile found it out.
    private var isFirstSlotRefused: Bool {
        isSignedIn && !isDemoMode && !authService.isSignedIn && !firstSlotSession.needsSignIn
    }

    private func endFirstSlotSessionIfRefused() {
        guard isFirstSlotRefused else { return }
        handleError(accountSessions.count > 1
            ? AccountSignInError(accountID: firstSlotSession.account?.id, error: .unauthorized)
            : APIError.unauthorized)
    }

    private func listAccounts() {
        let accounts = accountSessions.compactMap { session in
            session.account.map {
                SignedInAccount(
                    id: $0.id,
                    email: session.email,
                    isDefault: $0.id == defaultAccountID,
                    needsSignIn: session.needsSignIn
                )
            }
        }
        if accounts != listedAccounts { listedAccounts = accounts }
    }

    /// The account of `listID`; nil while it is not known, which only the
    /// first slot's lists can be.
    private func accountID(ofList listID: String) -> String? {
        if let list = taskLists.first(where: { $0.id == listID }) {
            return list.accountID ?? firstSlotSession.account?.id
        }
        if let accountID = accountIDByTemporaryListID[listID] { return accountID }
        // Hidden while something typed there is saved.
        if let accountID = settingsSync.accountID(ofSettingsList: listID) { return accountID }
        // A list that is gone from the account, or not fetched yet.
        let edits = pendingEdits.edits + pendingEditConflicts.map(\.edit)
        return edits.first { $0.listID == listID && $0.accountID != nil }?.accountID
            ?? firstSlotSession.account?.id
    }

    private func accountID(of edit: PendingEdit) -> String? {
        edit.accountID ?? accountID(ofList: edit.listID)
    }

    /// An account that is not known is the first slot's.
    private func isSameAccount(_ first: String?, _ second: String?) -> Bool {
        guard accountSessions.count > 1 else { return true }
        let unknown = firstSlotSession.account?.id
        return (first ?? unknown) == (second ?? unknown)
    }

    /// Lists loaded before the first slot's account was identified are its.
    private func tagTaskLists() {
        guard !isDemoMode, let accountID = firstSlotSession.account?.id,
              taskLists.contains(where: { $0.accountID == nil })
        else { return }
        for index in taskLists.indices where taskLists[index].accountID == nil {
            taskLists[index].accountID = accountID
        }
    }

    private func noteAccountsOfEdits() {
        // On a copy: finding a list's account reads the queue.
        var edits = pendingEdits
        edits.fillAccountIDs { accountID(ofList: $0) }
        if edits != pendingEdits { pendingEdits = edits }
        for index in pendingEditConflicts.indices where pendingEditConflicts[index].edit.accountID == nil {
            guard let accountID = accountID(ofList: pendingEditConflicts[index].edit.listID) else { continue }
            pendingEditConflicts[index].edit.accountID = accountID
        }
    }

    /// Groups the lists by account, in the accounts' order. Each account's
    /// keep Google's order.
    private func sortTaskListsByAccount() {
        guard accountSessions.count > 1, !isDemoMode else { return }
        taskLists = accountSessions.flatMap { session in
            taskLists.filter { isSameAccount($0.accountID, session.account?.id) }
        }
    }

    /// The lists `task`, shown in `pane`, can move to: Google can't move a
    /// task to another account.
    func moveDestinationLists(for task: TaskItem, in pane: TaskListPane) -> [TaskList] {
        guard let selectedID = listID(ofTaskID: task.id, in: pane) else { return [] }
        let selectedAccountID = accountID(ofList: selectedID)
        return ordinaryLists.filter { $0.id != selectedID && isSameAccount($0.accountID, selectedAccountID) }
    }

    /// Every account's lists, in the accounts' order. An account that has to
    /// sign in again leaves (`endSession(after:)`). One that can't be reached
    /// while another can keeps the lists it had, and is named in the result.
    private func fetchTaskLists() async throws -> (lists: [TaskList], unavailableAccount: String?) {
        guard !isDemoMode, accountSessions.count > 1 else {
            var lists = try await api.listTaskLists()
            if !isDemoMode {
                let accountID = accountSessions.first?.account?.id
                lists = settingsSync.hidingSettingsLists(lists, accountID: accountID)
                if let accountID {
                    for index in lists.indices { lists[index].accountID = accountID }
                }
            }
            return (lists, nil)
        }
        let generation = sessionGeneration
        let api = api
        let fetches = accountSessions.filter { !$0.needsSignIn }.map { session in
            let accountID = session.account?.id
            return (session: session, lists: Task { try await api.listTaskLists(accountID: accountID) })
        }
        var fetched: [ObjectIdentifier: [TaskList]] = [:]
        var failures: [(session: GoogleAccountSession, error: any Error)] = []
        for fetch in fetches {
            do {
                fetched[ObjectIdentifier(fetch.session)] = try await fetch.lists.value
            } catch {
                failures.append((fetch.session, error))
            }
        }
        for failure in failures where Self.endsSession(failure.error) {
            guard generation == sessionGeneration else { break }
            handleError(failure.error)
        }
        // The caller drops the answer of a session that has ended.
        guard generation == sessionGeneration else { return ([], nil) }
        let failure = failures.first { !Self.endsSession($0.error) }
        if let failure, fetched.isEmpty { throw failure.error }

        var lists: [TaskList] = []
        // The accounts as they are now: one may have been added or removed.
        for session in accountSessions where !session.needsSignIn {
            let accountID = session.account?.id
            guard let own = fetched[ObjectIdentifier(session)] else {
                lists += taskLists.filter { isSameAccount($0.accountID, accountID) }
                continue
            }
            lists += settingsSync.hidingSettingsLists(own, accountID: accountID).map { list in
                var list = list
                list.accountID = accountID
                return list
            }
        }
        return (lists, failure.map { $0.session.email ?? "a Google account" })
    }

    /// Google refused one account's sign-in. Only that account's lists leave
    /// the screen, and its unsent edits wait for its next sign-in. When it was
    /// the last one working, the app signs out as with a single account.
    private func endSession(after signInError: AccountSignInError) {
        guard !isDisconnecting,
              let session = accountSessions.first(where: { $0.account?.id == signInError.accountID }),
              !session.needsSignIn
        else { return }
        let isPermissionMissing = if case .insufficientScope = signInError.error { true } else { false }
        guard accountSessions.contains(where: { $0 !== session && !$0.needsSignIn }) else {
            forceSignOutOfListedAccounts()
            errorMessage = isPermissionMissing
                ? GoogleAuthError.missingTasksPermission.localizedDescription
                : "Session expired. Please sign in again."
            return
        }
        let accountID = signInError.accountID
        let edits = takeUnsentEdits(of: session)
        if !edits.isEmpty { keptEdits.append(edits) }
        savePendingEdits()
        session.auth?.clearOwnCredentials()
        session.needsSignIn = true
        listAccounts()
        googleAccountProfile = shownAccountProfile
        hideTaskLists(ofAccount: accountID)
        errorMessage = Self.signInAgainMessage(for: session, isPermissionMissing: isPermissionMissing)
        finishSignOutIfNothingWaits()
    }

    /// What to do comes first: the narrow window cuts the end off.
    private static func signInAgainMessage(for session: GoogleAccountSession, isPermissionMissing: Bool) -> String {
        let name = session.email ?? "a Google account"
        return isPermissionMissing
            ? "Allow Google Tasks in Settings: \(name)"
            : "Sign in again in Settings: \(name)"
    }

    /// Once `session`'s account signed in again or left, there is nothing to do.
    private func clearSignInAgainMessage(for session: GoogleAccountSession) {
        let messages = [true, false].map { Self.signInAgainMessage(for: session, isPermissionMissing: $0) }
        if let errorMessage, messages.contains(errorMessage) { self.errorMessage = nil }
    }

    /// Takes everything `session`'s account changed that Google has not
    /// confirmed out of the queue, including moves and requests on their way.
    private func takeUnsentEdits(of session: GoogleAccountSession) -> PendingEditSnapshot {
        let accountID = session.account?.id
        func isOwn(_ listID: String) -> Bool { isSameAccount(self.accountID(ofList: listID), accountID) }

        if let burst = pendingMoveBurst, isOwn(burst.listID) { enqueuePendingMoveBurst() }
        let moves = queuedMoves.enumerated().filter { isOwn($0.element.listID) }
        queuedMoves.removeAll { isOwn($0.listID) }
        for (index, move) in moves {
            guard let kind = pendingMoveEdit(for: move) else { continue }
            // Only the first of the queue was sent.
            queueEdit(kind, failedRequest: move.requestOrder, attempted: index == 0, startsSync: false)
        }
        for (order, request) in unansweredRequests.sorted(by: { $0.key < $1.key }) {
            guard let listID = request.edits.first?.listID, isOwn(listID) else { continue }
            // Its answer is ignored from now on (`sendDirectly`).
            unansweredRequests[order] = nil
            queueForNextSignIn(request.edits, request: order, attempted: true, knownIDs: request.knownIDs)
        }
        if unansweredRequests.isEmpty { resumeUnansweredRequestWaiters() }

        noteAccountsOfEdits()
        var all = PendingEditSnapshot(accountEmail: nil, queue: pendingEdits, conflicts: pendingEditConflicts)
        var own = all.extract(accountID: accountID, email: session.email)
        let taken = takenWidgetCompletions.filter { completion in
            (own.queue.edits + own.conflicts.map(\.edit)).contains { $0.taskID == currentTaskID(completion.value) }
        }
        for id in taken.keys { takenWidgetCompletions[id] = nil }
        own.widgetCompletionIDs = taken.isEmpty ? nil : Array(taken.keys)
        pendingEdits = all.queue
        if own.conflicts.count > 0 { pendingEditConflicts = all.conflicts }
        return own
    }

    /// Takes an account's lists, with their tasks and reminders, off the
    /// screen, and moves the panes to a list that is left.
    private func hideTaskLists(ofAccount accountID: String?) {
        let listIDs = Set(taskLists.filter { isSameAccount($0.accountID, accountID) }.map(\.id))
        for listID in listIDs { accountIDByHiddenListID[listID] = accountID }
        hideTaskLists(listIDs)
    }

    private func hideTaskLists(_ listIDs: Set<String>) {
        // Loads in flight must not write them back.
        taskStateGeneration += 1
        taskLists.removeAll { listIDs.contains($0.id) }
        for listID in listIDs {
            taskCacheByListID[listID] = nil
            partiallyCachedListIDs.remove(listID)
            taskSavedAtByListID[listID] = nil
            savedOnlyListIDs.remove(listID)
            staleListIDs.remove(listID)
        }
        let panes = [primaryPane, secondaryPane].filter { pane in
            pane.selectedListId.map(listIDs.contains) == true
        }
        for pane in panes {
            pane.taskLoadRequestID += 1
            pane.isLoading = false
            setSelectedList(nil, in: pane)
            pane.tasks = []
        }
        // A view stays, without those lists. What it was fetching of the
        // others is dropped too, so it starts over.
        let refreshingViews = visiblePanes.filter { $0.selectedViewID != nil && $0.isLoading }
        isLoading = primaryPane.isLoading || secondaryPane.isLoading
        reconcilePaneSelections()
        publishCatalogToWidget()
        scheduleTaskCacheSave()
        let dueDateNotificationService = dueDateNotificationService
        enqueueNotificationWork {
            for listID in listIDs {
                await dueDateNotificationService.removeNotifications(forListID: listID)
            }
        }
        for pane in panes where visiblePanes.contains(where: { $0 === pane }) && pane.selectedListId != nil {
            Task { [weak self] in await self?.refreshTasks(in: pane) }
        }
        for pane in refreshingViews {
            Task { [weak self] in await self?.refreshTasks(in: pane) }
        }
    }

    /// Opens Google's account chooser and adds the account picked there. One
    /// that is already here gets the new sign-in instead, which is how
    /// "Sign In Again" works: `accountID` only preselects it.
    func addAccount(signingInAgainTo accountID: String? = nil) async {
        guard canAddAccount, !isAddingAccount, !isDisconnecting, let accountProvider else { return }
        isAddingAccount = true
        accountErrorMessage = nil
        defer { isAddingAccount = false }
        let generation = sessionGeneration
        do {
            if authService.needsAccountIdentification {
                await authService.refreshAccountProfile()
                guard generation == sessionGeneration else { return }
                openAccountSessions()
                googleAccountProfile = shownAccountProfile
            }
            // Else the new account could take its place, and its unsent edits.
            endFirstSlotSessionIfRefused()
            guard generation == sessionGeneration, isSignedIn else { return }
            // Said before the browser opens, not after the user signed in.
            guard !authService.needsAccountIdentification else {
                throw GoogleAccountStoreError.firstAccountNotIdentified
            }
            let signIn = try await accountProvider.signIn(email: accounts.first { $0.id == accountID }?.email)
            // Signed out meanwhile: the new sign-in was not stored either.
            guard generation == sessionGeneration, !isDisconnecting else { return }
            let slot = try accountProvider.addAccount(signIn)
            let session = slot == .first
                ? firstSlotSession
                : accountSessions.first { $0 !== firstSlotSession && $0.account?.id == signIn.account.id }
            session?.auth?.reloadCredentials()
            session?.needsSignIn = false
            if let session { clearSignInAgainMessage(for: session) }
        } catch {
            guard generation == sessionGeneration else { return }
            accountErrorMessage = Self.addAccountFailureMessage(for: error)
            return
        }
        openAccountSessions()
        googleAccountProfile = shownAccountProfile
        await loadTaskLists()
    }

    /// Nil when the user closed Google's page: they know.
    private static func addAccountFailureMessage(for error: any Error) -> String? {
        switch error {
        case GoogleAuthError.canceled:
            return nil
        case GoogleAuthError.missingTasksPermission:
            return "That account didn’t give TaskMenu access to Google Tasks. Try again, "
                + "and on Google’s page tick the box that lets TaskMenu see and edit your tasks."
        case is GoogleAccountStoreError, is KeychainError:
            return "The account couldn’t be added because TaskMenu couldn’t confirm the accounts already here. "
                + "Check your connection and try again."
        default:
            return "The account couldn’t be added. \(error.localizedDescription)"
        }
    }

    /// Unsynced changes that removing `accountID` would lose.
    func unsyncedChangeCount(forAccount accountID: String) -> Int {
        guard let session = accountSessions.first(where: { $0.account?.id == accountID }) else { return 0 }
        func isOwn(_ listID: String) -> Bool { isSameAccount(self.accountID(ofList: listID), accountID) }
        let queued = (pendingEdits.edits + pendingEditConflicts.map(\.edit))
            .filter { self.accountID(of: $0) == accountID }.count
        let moves = (queuedMoves + [pendingMoveBurst].compactMap { $0 }).filter { isOwn($0.listID) }.count
        let requests = unansweredRequests.values
            .filter { $0.edits.first.map { isOwn($0.listID) } == true }
            .reduce(0) { $0 + $1.edits.count }
        let kept = keptEdits.filter { isKept($0, for: session) }
            .reduce(0) { $0 + $1.queue.count + $1.conflicts.count }
        return queued + moves + requests + kept
    }

    private func isKept(_ kept: PendingEditSnapshot, for session: GoogleAccountSession) -> Bool {
        guard let savedEmail = kept.accountEmail, let email = session.email else { return false }
        return savedEmail.caseInsensitiveCompare(email) == .orderedSame
    }

    /// Signs out of one account, with its unsynced changes, and revokes its
    /// access. The others are not touched. Removing the only account is
    /// Disconnect.
    func removeAccount(_ accountID: String) async {
        guard canAddAccount, !isDisconnecting, !isAddingAccount, let accountProvider,
              let session = accountSessions.first(where: { $0.account?.id == accountID })
        else { return }
        guard accountSessions.count > 1 else {
            await disconnectGoogleAccount()
            return
        }
        accountErrorMessage = nil
        // First, so that when it fails everything is still in place.
        let accessToken = session.auth?.revocableToken
        do {
            try accountProvider.removeAccount(accountID)
        } catch {
            accountErrorMessage = "The account couldn’t be removed. \(error.localizedDescription)"
            return
        }
        clearSignInAgainMessage(for: session)
        let edits = takeUnsentEdits(of: session)
        let kept = keptEdits.filter { isKept($0, for: session) }
        keptEdits.removeAll { isKept($0, for: session) }
        let key = TaskWidgetAccountKey.make(email: session.email)
        let taps = widgetPendingCompletions.read().filter { $0.accountKey != nil && $0.accountKey == key }.map(\.id)
        widgetPendingCompletions.remove(ids: Set(taps + ([edits] + kept).flatMap { $0.widgetCompletionIDs ?? [] }))
        savePendingEdits()

        session.auth?.clearOwnCredentials()
        session.needsSignIn = true
        hideTaskLists(ofAccount: accountID)
        openAccountSessions()
        googleAccountProfile = shownAccountProfile
        settingsSync.accountRemoved(accountID)
        if hasWorkingAccount {
            publishCatalogToWidget()
            finishSignOutIfNothingWaits()
        } else {
            clearSignedInState(unsyncedEdits: .saved)
        }

        guard let accessToken, let auth = session.auth else { return }
        if await !auth.revoke(accessToken) {
            let message = "Removed, but Google revocation failed. Review access at myaccount.google.com/permissions."
            if isSignedIn { accountErrorMessage = message } else { errorMessage = message }
        }
    }

    /// Puts an account at `index` in the order of the list picker.
    func moveAccount(_ accountID: String, to index: Int) {
        var accountIDs = accounts.map(\.id)
        guard let current = accountIDs.firstIndex(of: accountID) else { return }
        accountIDs.remove(at: current)
        accountIDs.insert(accountID, at: min(max(index, 0), accountIDs.count))
        changeAccounts { try $0.reorderAccounts(accountIDs) }
        sortTaskListsByAccount()
        // Its views have the lists in this order too.
        publishCatalogToWidget()
        scheduleTaskCacheSave()
    }

    /// Makes `accountID` the one new tasks in a view go to.
    func setDefaultAccount(_ accountID: String) {
        guard accounts.contains(where: { $0.id == accountID }) else { return }
        changeAccounts { try $0.setDefaultAccount(accountID) }
        publishCatalogToWidget()
    }

    private func changeAccounts(_ change: (any GoogleAccountProviding) throws -> Void) {
        guard let accountProvider else { return }
        accountErrorMessage = nil
        do {
            try change(accountProvider)
        } catch {
            accountErrorMessage = "The change couldn’t be saved. \(error.localizedDescription)"
        }
        openAccountSessions()
    }

    private var signInTask: Task<Void, Never>?
    /// Retired when the app moves on, so a stale attempt cannot write back.
    private var signInGeneration = 0
    /// Until the sign-in is complete, which can take an answer about another
    /// account's unsent edits.
    var isSigningIn: Bool { signInTask != nil || heldSignIn != nil }

    func signIn() {
        guard signInTask == nil, heldSignIn == nil, !isDemoMode, !isDisconnecting else { return }

        errorMessage = nil
        isLoading = true
        signInGeneration += 1
        let generation = signInGeneration
        signInTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.signInGeneration == generation {
                    self.isLoading = false
                    self.signInTask = nil
                }
            }
            do {
                try await authService.signIn()
                guard self.signInGeneration == generation else { return }
                await self.completeSignIn(profile: authService.accountProfile)
            } catch {
                guard self.signInGeneration == generation else { return }
                self.errorMessage = "Sign in failed: \(error.localizedDescription)"
            }
        }
    }

    /// Swaps in sample data and marks the session signed in so the task UI
    /// renders. Takes over from a sign-in still in flight: an abandoned web
    /// authentication never resumes, so waiting for it would wait forever.
    func enterDemoMode() {
        guard !isDemoMode, !isSignedIn, heldSignIn == nil else { return }

        signInGeneration += 1
        signInTask?.cancel()
        signInTask = nil
        isLoading = false

        errorMessage = nil
        isDemoMode = true
        api = DemoTasksAPI()
        isSignedIn = true
        googleAccountProfile = nil
        Task { await loadTaskLists() }
    }

    /// Discards the sample data and returns to the signed-out screen, so a
    /// real sign-in afterwards talks to Google again.
    func exitDemoMode() {
        guard isDemoMode else { return }

        isDemoMode = false
        api = liveAPI
        // The demo saves no edits: any on disk are a real account's.
        clearSignedInState(unsyncedEdits: .untouched)
    }

    func signOut() {
        // Demo mode has no token to discard; "sign out" means "leave the demo".
        guard !isDemoMode else {
            exitDemoMode()
            return
        }

        authService.signOut()
        clearSignedInState(unsyncedEdits: .deleted)
    }

    /// Sign-out the user did not ask for (expired or revoked session):
    /// unsynced edits stay on disk for the same account's next sign-in.
    private func forceSignOut() {
        guard !isDemoMode else {
            exitDemoMode()
            return
        }
        // Revoking the access is what ended the session: that sign-out
        // finishes on its own.
        guard !isDisconnecting else { return }
        queueEverythingUnsent()
        authService.signOut()
        clearSignedInState(unsyncedEdits: .saved)
    }

    /// Google refused the last sign-in during a background refresh, and iOS
    /// ended the app before a refresh on screen could sign out. Does it now:
    /// otherwise its reminders would stay.
    func finishLostSignIn() {
        // Signing out leaves no accounts, unless several have to sign in again.
        guard !isSignedIn, !isDemoMode, !isSigningIn,
              let accounts = try? accountProvider?.accountList().accounts, !accounts.isEmpty else { return }
        if accounts.count > 1 {
            clearSignedInState(unsyncedEdits: .saved)
        } else {
            forceSignOut()
        }
        errorMessage = "Session expired. Please sign in again."
    }

    /// The last of several accounts has to sign in again. As
    /// `forceSignOut()`, but the accounts stay listed, so signing in to one
    /// neither asks about the others' unsent edits nor forgets the accounts.
    private func forceSignOutOfListedAccounts() {
        queueEverythingUnsent()
        for session in accountSessions {
            session.auth?.clearOwnCredentials()
            session.needsSignIn = true
        }
        clearSignedInState(unsyncedEdits: .saved)
    }

    /// Moves what Google has not confirmed into the saved queue: the moves
    /// not sent yet, and the requests without an answer.
    private func queueEverythingUnsent() {
        enqueuePendingMoveBurst()
        queueUnsentMovesOffline()
        // Google may have these, or not: their retry finds out.
        for (order, request) in unansweredRequests.sorted(by: { $0.key < $1.key }) {
            queueForNextSignIn(request.edits, request: order, attempted: true, knownIDs: request.knownIDs)
        }
    }

    /// The app is about to quit: saves the edits still on their way to
    /// Google, and the tasks as shown, which are normally saved a moment
    /// after a change.
    func prepareForTermination() {
        guard isSignedIn, !isDemoMode, !isDisconnecting else { return }
        queueEverythingUnsent()
        guard taskCacheSaveTask != nil else { return }
        taskCacheSaveTask?.cancel()
        saveTaskCacheNow()
    }

    func disconnectGoogleAccount() async {
        guard !isDemoMode else {
            exitDemoMode()
            return
        }

        guard !isDisconnecting else { return }
        isDisconnecting = true
        let revocationSucceeded = await authService.disconnect()
        clearSignedInState(unsyncedEdits: .deleted)
        isDisconnecting = false
        if !revocationSucceeded {
            errorMessage = "Signed out, but Google revocation failed. "
                + "Review access at myaccount.google.com/permissions."
        }
    }

    func refreshGoogleAccountProfileIfNeeded() async {
        guard isSignedIn, !isDemoMode,
              googleAccountProfile == nil || authService.needsAccountIdentification else { return }
        let generation = sessionGeneration
        await authService.refreshAccountProfile()
        // If Google refused the sign-in, the profile is gone from the service.
        // Keep the email: the sign-out that follows saves unsent edits under it.
        guard generation == sessionGeneration, isSignedIn else { return }
        guard authService.isSignedIn else {
            // The other accounts go on, so there may be no such sign-out.
            if accountSessions.count > 1 { endFirstSlotSessionIfRefused() }
            return
        }
        openAccountSessions()
        googleAccountProfile = shownAccountProfile
        widgetSnapshotPublisher.setAccountKey(widgetAccountKey)
        settingsSync.syncSoon()
        let hasClaimedEdits = claimKeptEdits()
        if importWidgetCompletions() || hasClaimedEdits { startPendingEditSync() }
    }

    /// What a sign-out does with the edits Google has not received.
    private enum UnsyncedEditsOnSignOut {
        case deleted
        /// Saved for the same account's next sign-in.
        case saved
        /// The store is not this session's (leaving the demo).
        case untouched
    }

    private func clearSignedInState(unsyncedEdits: UnsyncedEditsOnSignOut) {
        if unsyncedEdits == .saved {
            // Written while the account email is still known.
            savePendingEdits()
        }
        // Told apart by the lists too, so before those are cleared.
        let ownWidgetCompletionIDs = unsyncedEdits == .deleted
            ? Set(widgetPendingCompletions.read().filter { isFromThisAccount($0) == true }.map(\.id))
                .union(takenWidgetCompletions.keys)
            : []
        discardPendingMoves()
        stopMenuBarCountRefresh()
        isSignedIn = false
        googleAccountProfile = nil
        settingsSync.sessionEnded()
        taskLists = []
        for pane in [primaryPane, secondaryPane] {
            // Also drops the stored id: the next account must not open on a
            // list belonging to the one that just signed out.
            setSelectedList(nil, in: pane)
            pane.tasks = []
            pane.isLoading = false
            pane.taskLoadRequestID += 1
        }
        userDefaults.removeObject(forKey: Constants.UserDefaults.widgetListIdKey)
        newTaskListID = nil
        userDefaults.removeObject(forKey: Constants.UserDefaults.newTaskListIDKey)
        hasCompletedInitialTaskLoad = false
        taskCacheByListID = [:]
        partiallyCachedListIDs = []
        taskStateGeneration += 1
        savedTasksDate = nil
        tasksUpdatedDate = nil
        savedOnlyListIDs = []
        staleListIDs = []
        taskSavedAtByListID = [:]
        // A pending save would write the signed-out account's tasks back.
        taskCacheSaveTask?.cancel()
        taskCacheSaveTask = nil
        taskCacheStore.clear()
        // Unsynced edits belong to the account that is leaving. A replay in
        // flight sees the new generation and stops after its current request.
        sessionGeneration += 1
        pendingEditInFlightID = nil
        adoptedTaskIDs = [:]
        adoptedListIDs = [:]
        idsCreatedHere = []
        unansweredRequests = [:]
        resumeUnansweredRequestWaiters()
        failedRequestOrders = [:]
        pendingEditSyncTask?.cancel()
        pendingEdits = PendingEditQueue()
        pendingEditConflicts = []
        pendingEditSyncProgress = nil
        pendingSignOut = nil
        lastRequestFailedOffline = false
        if unsyncedEdits == .deleted {
            pendingEditStore.clear()
            widgetPendingCompletions.remove(ids: ownWidgetCompletionIDs)
            // Another account's stay: only its owner can decide about them.
            if !keptEdits.isEmpty {
                pendingEditStore.save(PendingEditSnapshot(
                    accountEmail: nil,
                    queue: PendingEditQueue(),
                    conflicts: [],
                    kept: keptEdits
                ))
            }
        }
        keptEdits = []
        otherAccountEdits = nil
        heldSignIn = nil
        takenWidgetCompletions = [:]
        accountIDByTemporaryListID = [:]
        accountIDByHiddenListID = [:]
        accountErrorMessage = nil
        openAccountSessions()
        // Unconditional: sign-out, disconnect, and demo exit all funnel
        // through this method, and `isDemoMode` is always false by the time
        // this body runs (`exitDemoMode()` clears it before calling this),
        // so this never has a chance to publish sample data — it only ever
        // wipes real (or already-empty) shared state.
        widgetSnapshotPublisher.clear()
        // Enqueue on the notification chain so the removal deterministically
        // runs after any sync already in flight; post-sign-out continuations
        // re-check `isSignedIn` before enqueueing new syncs.
        let dueDateNotificationService = dueDateNotificationService
        enqueueNotificationWork {
            await dueDateNotificationService.removeAllNotifications()
        }
    }

    func bootstrapSignedInState() async {
        // Not gated on `selectedListId`: a pane restored from defaults already
        // has one before its account's lists have ever been fetched.
        guard isSignedIn, taskLists.isEmpty || savedTasksDate != nil, !isLoading else { return }
        await loadTaskLists()
    }

    /// `skippingRecent` leaves out the lists off screen, and those of a view,
    /// that were fetched in the last few minutes: each is a request.
    func loadTaskLists(skippingRecent: Bool = false) async {
        // Google's copy would hide edits it has not received yet: send them
        // first; the replay reloads once the queue is empty. With no lists
        // yet (a sign-in that found kept edits), those are fetched before,
        // so a sync that stops early leaves more than a spinner.
        let hasEditsToSend = !isDemoMode && !pendingEdits.isEmpty
        if hasEditsToSend, !taskLists.isEmpty {
            startPendingEditSync()
            return
        }
        isLoading = true
        defer {
            isLoading = false
            if isSignedIn {
                hasCompletedInitialTaskLoad = true
            }
        }
        do {
            let (lists, unavailableAccount) = try await fetchTaskLists()
            // Discard the response when the user signed out during the fetch
            // so stale lists cannot repopulate signed-out state.
            guard isSignedIn else { return }
            // A list created meanwhile is not on Google yet: keep it.
            let previousLists = taskLists
            taskLists = lists + taskLists.filter { list in
                isPending(listID: list.id) && !lists.contains { $0.id == list.id }
            }
            sortTaskListsByAccount()
            removeReminders(ofListsGoneFrom: previousLists)
            // The lists are fresh; each restored list's tasks stay the saved
            // copy (`savedOnlyListIDs`) until they are fetched too.
            savedTasksDate = nil
            savedOnlyListIDs.formIntersection(lists.map(\.id))
            noteGoogleAnswered()
            if let unavailableAccount {
                errorMessage = "Couldn’t refresh \(unavailableAccount). Its lists may be out of date."
            }
            reconcilePaneSelections()
            publishCatalogToWidget()
            scheduleTaskCacheSave()
            let hasClaimedEdits = claimKeptEdits()
            if importWidgetCompletions() || hasClaimedEdits || hasEditsToSend {
                startPendingEditSync()
                return
            }
            if !keptEdits.isEmpty {
                // The account's email settles whose they are.
                Task { [weak self] in await self?.refreshGoogleAccountProfileIfNeeded() }
            }
            await refreshTasks(skippingRecent: skippingRecent)
            // Spawned, not awaited: the visible load returns as fast as before
            // while the other lists fill in for the menu-bar count.
            scheduleMenuBarCountRefresh(skippingRecent: skippingRecent)
        } catch {
            guard isSignedIn else { return }
            handleError(error)
        }
    }

    /// Points every pane at a list that still exists, and is called every time
    /// `taskLists` is replaced. A pane holding a list that is gone — deleted
    /// from the Google Tasks website, or restored from defaults for an account
    /// that no longer has it — would otherwise keep asking for it and only
    /// recover on relaunch.
    private func reconcilePaneSelections() {
        let knownListIDs = Set(taskLists.map(\.id))
        if let id = primaryPane.selectedListId, !knownListIDs.contains(id) {
            setSelectedList(nil, in: primaryPane)
            primaryPane.tasks = []
        }
        for pane in [primaryPane, secondaryPane] where pane.selectedViewID != nil && savedView(in: pane) == nil {
            // A view this version doesn't have.
            setSelectedList(nil, in: pane)
            pane.tasks = []
        }
        if primaryPane.selectedListId == nil, primaryPane.selectedViewID == nil, let first = taskLists.first {
            setSelectedList(first.id, in: primaryPane)
            showCachedTasks(of: first.id, in: primaryPane)
        }
        ensureSecondaryPaneSelection()
    }

    /// Gives the secondary pane a list when it is shown and has none, or its
    /// list vanished: the one after the primary's, wrapping around (see
    /// `TaskListPane.defaultSecondaryListID`). Seeds its tasks from the cache
    /// so it is not blank until the load lands.
    private func ensureSecondaryPaneSelection() {
        guard sideBySideListsEnabled, !taskLists.isEmpty, savedView(in: secondaryPane) == nil else { return }
        if let id = secondaryPane.selectedListId, taskLists.contains(where: { $0.id == id }) { return }
        setSelectedList(
            TaskListPane.defaultSecondaryListID(in: ordinaryLists, after: primaryPane.selectedListId),
            in: secondaryPane
        )
        if let listId = secondaryPane.selectedListId {
            showCachedTasks(of: listId, in: secondaryPane)
        } else {
            secondaryPane.tasks = []
        }
    }

    /// Assigns `pane`'s list and persists it, so the pane opens on the same
    /// list next launch. Clearing it removes the stored id rather than keeping
    /// one that reconciliation just rejected.
    private func setSelectedList(_ listId: String?, in pane: TaskListPane) {
        pane.selectedListId = listId
        pane.selectedViewID = nil
        pane.viewListIDByTaskID = [:]
        if let listId {
            userDefaults.set(listId, forKey: Self.selectedListIdKey(for: pane.id))
        } else {
            userDefaults.removeObject(forKey: Self.selectedListIdKey(for: pane.id))
        }
        if pane.id == .primary {
            publishDefaultListIDToWidget(listId)
        }
    }

    /// Shows what the app knows of `listId` in `pane` right away: the cached
    /// tasks, or an empty placeholder when the list has never been fetched.
    /// The placeholder is not the list, so in that case the list is marked
    /// like a move-seeded cache and no reminder sync reads it before the first
    /// load lands (a sync of an empty array would drop the list's pending and
    /// delivered reminders and re-fire today's once the real tasks arrive).
    private func showCachedTasks(of listId: String, in pane: TaskListPane) {
        if let cachedTasks = taskCacheByListID[listId] {
            pane.tasks = cachedTasks
        } else {
            pane.tasks = []
            partiallyCachedListIDs.insert(listId)
        }
    }

    /// Creates a task list from a trimmed, non-empty title, appends it to
    /// `taskLists`, and selects it in `pane` (the primary when nil). Blank
    /// titles are ignored. Failures surface through `errorMessage`; nothing is
    /// added optimistically, so there is no rollback. Returns the created
    /// list, or nil when nothing was created. Offline, or while earlier
    /// edits wait, the list is queued with a temporary id instead.
    @discardableResult
    func createTaskList(title: String, in pane: TaskListPane? = nil, accountID: String? = nil) async -> TaskList? {
        guard !isDisconnecting else { return nil }
        let pane = pane ?? primaryPane
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, isSignedIn, acceptsListTitle(trimmedTitle) else { return nil }
        // Settings may have removed it while the New List field was open.
        if let accountID, !isDemoMode,
           !accountSessions.contains(where: { $0.account?.id == accountID && !$0.needsSignIn }) {
            errorMessage = Self.listAccountGoneMessage
            return nil
        }
        // Without a choice, the account of the list `pane` shows.
        let accountID = accountID
            ?? pane.selectedListId.flatMap(self.accountID(ofList:))
            ?? shownAccountSession.account?.id
        if shouldQueueEdits {
            return createTaskListOffline(title: trimmedTitle, accountID: accountID, in: pane)
        }
        // Stands for the list in the queue, should it have to go there.
        let temporaryID = PendingEditQueue.makeTemporaryID()
        accountIDByTemporaryListID[temporaryID] = accountID
        let request = nextRequestOrder()
        // Saved lists may miss some that Google has.
        let knownIDs = savedTasksDate == nil ? self.knownIDs(taskLists.map(\.id)) : nil
        do {
            var list = try await sendDirectly(
                request,
                edits: [.createList(listID: temporaryID, title: trimmedTitle)],
                knownIDs: knownIDs
            ) { try await api.createTaskList(title: trimmedTitle, accountID: accountID) }
            list.accountID = isDemoMode ? nil : accountID
            // Sign-out (or leaving the demo) during the request cleared the
            // lists; do not repopulate signed-out state.
            guard isSignedIn else { return nil }
            noteCreatedHere(list.id)
            taskLists.removeAll { $0.id == list.id }
            taskLists.append(list)
            sortTaskListsByAccount()
            publishCatalogToWidget()
            scheduleTaskCacheSave()
            // A secondary pane that had no list yet (the account had none)
            // now has one to show.
            ensureSecondaryPaneSelection()
            await selectList(list.id, in: pane)
            return list
        } catch {
            guard isSignedIn, !(error is SessionEndedError) else { return nil }
            if canQueue(after: error) {
                markRequestFailedOffline()
                // The reply was lost, but a fetch has shown the list since.
                if let knownIDs, let arrived = taskLists.first(where: {
                    $0.title == trimmedTitle && !self.knownIDs(knownIDs).contains($0.id)
                        && isSameAccount($0.accountID, accountID)
                }) {
                    noteCreatedHere(arrived.id)
                    await selectList(arrived.id, in: pane)
                    return arrived
                }
                return createTaskListOffline(
                    title: trimmedTitle,
                    accountID: accountID,
                    in: pane,
                    failedRequest: request,
                    knownIDs: knownIDs
                )
            }
            handleUnsavedEdit(
                error,
                [.createList(listID: temporaryID, title: trimmedTitle)],
                request: request
            )
            return nil
        }
    }

    // MARK: - Renaming and deleting lists

    /// The first account's default list, which Google refuses to delete. The Tasks
    /// API marks no list as the default; it always lists it first.
    var defaultTaskListID: String? {
        isSignedIn ? taskLists.first?.id : nil
    }

    /// Whether `listID` is the default list of its account.
    func isDefaultTaskList(_ listID: String) -> Bool {
        guard isSignedIn, let list = taskLists.first(where: { $0.id == listID }) else { return false }
        return taskLists.first { isSameAccount($0.accountID, list.accountID) }?.id == listID
    }

    /// Whether `listID` can be renamed or deleted: not while it is still the
    /// saved copy (`savedOnlyListIDs`), and not while it was only created
    /// offline (a temporary id Google doesn't know yet). Neither is queued.
    /// Never a settings list: the sync goes by its name, and Settings deletes it.
    func canManageTaskList(_ listID: String) -> Bool {
        !savedOnlyListIDs.contains(listID) && !PendingEditQueue.isTemporaryID(listID)
            && !settingsSync.isSettingsList(listID)
    }

    /// Whether `listID` can be deleted from the app right now: a known list
    /// other than the default one, one it can manage (`canManageTaskList`), with
    /// no delete of it already in flight.
    func canDeleteTaskList(_ listID: String) -> Bool {
        isSignedIn
            && canManageTaskList(listID)
            && !isDefaultTaskList(listID)
            && taskLists.contains { $0.id == listID }
            && !taskListIDsBeingDeleted.contains(listID)
    }

    /// Renames `listID` to the trimmed `title` once Google confirms; the
    /// picker, the other pane and the widget catalog follow from
    /// `taskLists`, and the saved offline copy is saved again. Blank and
    /// unchanged titles are ignored, and so is a list it can't manage yet
    /// (`canManageTaskList`). Failures surface through `errorMessage` and
    /// leave the old title. Returns whether the list was renamed.
    @discardableResult
    func renameTaskList(_ listID: String, to title: String) async -> Bool {
        guard !isDisconnecting else { return false }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isSignedIn,
              canManageTaskList(listID),
              !trimmedTitle.isEmpty,
              !taskListIDsBeingDeleted.contains(listID),
              let current = taskLists.first(where: { $0.id == listID }),
              current.title != trimmedTitle,
              acceptsListTitle(trimmedTitle)
        else { return false }
        do {
            let renamed = try await api.renameTaskList(listId: listID, title: trimmedTitle)
            // Sign-out during the request cleared the lists; a delete that
            // finished meanwhile removed this one.
            guard isSignedIn, let index = taskLists.firstIndex(where: { $0.id == listID }) else { return false }
            taskLists[index].title = renamed.title
            publishCatalogToWidget()
            // Or the next offline launch shows the old name.
            scheduleTaskCacheSave()
            return true
        } catch {
            guard isSignedIn else { return false }
            handleError(error)
            return false
        }
    }

    /// Fetches what deleting `listID` would remove, completed and hidden
    /// tasks included, just before the app asks for confirmation. Nil, with
    /// the error shown, when the fetch fails, and nil for a list that cannot
    /// be deleted, or that a queued edit still needs. Waiting edits are sent
    /// first, so the count is what Google will delete.
    func deletionSummary(forList listID: String) async -> TaskListDeletionSummary? {
        guard canDeleteTaskList(listID), await sendEdits(using: listID) else { return nil }
        do {
            let tasks = try await api.listTasks(listId: listID, showCompleted: true, showHidden: true)
            guard isSignedIn, let list = taskLists.first(where: { $0.id == listID }) else { return nil }
            return TaskListDeletionSummary(
                listID: listID,
                listTitle: list.title,
                taskCount: tasks.count,
                completedTaskCount: tasks.filter(\.isCompleted).count
            )
        } catch {
            guard isSignedIn else { return nil }
            handleError(error)
            return nil
        }
    }

    /// Deleting a list takes every task Google still has in it, also one
    /// already moved out of it on screen. Sends the queue when an edit in it
    /// uses `listID`, then says whether the list is free; if not, the error
    /// strip says why.
    private func sendEdits(using listID: String) async -> Bool {
        if pendingEdits.usesList(listID), !isOffline {
            await syncPendingEdits()
        }
        guard isSignedIn, canDeleteTaskList(listID) else { return false }
        let isInUse = pendingEdits.usesList(listID)
            || unansweredRequests.values.contains { $0.listIDs.contains(listID) }
        if isInUse {
            errorMessage = "This list can’t be deleted yet: some changes to it are still waiting to sync."
        }
        return !isInUse
    }

    /// Lists with a delete request in flight, so a second confirmation (a
    /// double click, or the other pane) does not send another.
    private var taskListIDsBeingDeleted: Set<String> = []

    /// Deletes `listID` once Google confirms, never optimistically: then the
    /// list, its cached tasks and its reminders go, every pane showing it
    /// moves to the next list (the previous one for the last), and the
    /// widget catalog is republished. A hidden secondary pane holding it is
    /// cleared, so turning side by side on picks a list that exists, and the
    /// saved offline copy is saved again without it. On an error nothing
    /// changes and the error shows in the strip. The default
    /// list is refused without asking Google, and so is one that an edit
    /// still waiting to sync uses (`sendEdits(using:)`). Returns whether the list was
    /// deleted.
    @discardableResult
    func deleteTaskList(_ listID: String) async -> Bool {
        guard !isDisconnecting else { return false }
        guard canDeleteTaskList(listID), await sendEdits(using: listID) else { return false }
        taskListIDsBeingDeleted.insert(listID)
        defer { taskListIDsBeingDeleted.remove(listID) }
        do {
            try await api.deleteTaskList(listId: listID)
        } catch {
            guard isSignedIn else { return false }
            handleError(error)
            return false
        }
        guard isSignedIn, let index = taskLists.firstIndex(where: { $0.id == listID }) else { return false }

        // In-flight loads and sweeps of the deleted list now discard their
        // results instead of writing it back into a pane or the cache.
        taskStateGeneration += 1
        taskLists.remove(at: index)
        taskCacheByListID[listID] = nil
        partiallyCachedListIDs.remove(listID)
        taskSavedAtByListID[listID] = nil
        savedOnlyListIDs.remove(listID)
        let isOrdinary = { (list: TaskList) in !self.settingsSync.isSettingsList(list.id) }
        let nextListID = (taskLists[index...].first(where: isOrdinary) ?? taskLists[..<index].last(where: isOrdinary))?.id

        var listsToLoad: [(listID: String, pane: TaskListPane)] = []
        for pane in [primaryPane, secondaryPane] where pane.selectedListId == listID {
            pane.taskLoadRequestID += 1
            pane.isLoading = false
            let isVisible = visiblePanes.contains { $0 === pane }
            setSelectedList(isVisible ? nextListID : nil, in: pane)
            if isVisible, let nextListID {
                showCachedTasks(of: nextListID, in: pane)
                if !listsToLoad.contains(where: { $0.listID == nextListID }) {
                    listsToLoad.append((nextListID, pane))
                }
            } else {
                pane.tasks = []
            }
        }
        isLoading = primaryPane.isLoading || secondaryPane.isLoading
        publishCatalogToWidget()
        // Or the next offline launch brings the deleted list back.
        scheduleTaskCacheSave()

        let dueDateNotificationService = dueDateNotificationService
        await enqueueNotificationWork {
            await dueDateNotificationService.removeNotifications(forListID: listID)
        }.value

        // One load per list; it fills every visible pane now showing it.
        for (_, pane) in listsToLoad {
            await refreshTasks(in: pane)
        }
        return true
    }

    /// A list with the settings list's name would be hidden.
    private func acceptsListTitle(_ title: String) -> Bool {
        guard !isDemoMode, SettingsSync.isReserved(title: title) else { return true }
        errorMessage = "\u{201C}\(title)\u{201D} is the name of TaskMenu\u{2019}s own settings list. Choose another name."
        return false
    }

    /// Adds a list with a temporary id, selects it in `pane`, and queues its
    /// creation. Tasks added to it are queued against the temporary id.
    /// `failedRequest` is the order of the direct request that failed first.
    private func createTaskListOffline(
        title: String,
        accountID: String?,
        in pane: TaskListPane,
        failedRequest: Int? = nil,
        knownIDs: [String]? = nil
    ) -> TaskList {
        let list = TaskList(
            id: PendingEditQueue.makeTemporaryID(),
            title: title,
            selfLink: nil,
            updated: nil,
            accountID: accountID
        )
        accountIDByTemporaryListID[list.id] = accountID
        taskLists.append(list)
        sortTaskListsByAccount()
        taskCacheByListID[list.id] = []
        queueEdit(.createList(listID: list.id, title: title), failedRequest: failedRequest, knownIDs: knownIDs)
        ensureSecondaryPaneSelection()
        setSelectedList(list.id, in: pane)
        pane.tasks = []
        return list
    }

    // MARK: - Menu-bar counter refresh

    /// Kicks off the account-wide fetch that keeps `menuBarPendingCount` covering
    /// every list, and makes sure the periodic loop is running. No-op when the
    /// other lists are not needed (`loadsEveryList`) or the app is signed out; a
    /// sweep already in flight is not duplicated. Never awaited by the callers on
    /// the visible load path.
    private func scheduleMenuBarCountRefresh(includingSelectedList: Bool = false, skippingRecent: Bool = false) {
        guard loadsEveryList, isSignedIn else { return }
        startMenuBarCountRefreshLoopIfNeeded()
        guard menuBarCountRefreshTask == nil else { return }
        menuBarCountSweepID += 1
        let sweepID = menuBarCountSweepID
        // One after the other: an older answer must not replace a newer one.
        let pickerRefresh = pickerCountRefreshTask
        menuBarCountRefreshTask = Task { [weak self] in
            await pickerRefresh?.value
            guard let self else { return }
            // Or the older of two answers for one list could land last.
            await self.shownRefreshTask?.value
            await self.refreshMenuBarCounts(
                includingSelectedList: includingSelectedList, skippingRecent: skippingRecent
            )
            // Off → On (or sign-out → sign-in) cancels this sweep and may start
            // a new one before this task unwinds; only the current sweep may
            // free the slot, or the next tick would run a duplicate sweep
            // alongside the replacement.
            guard self.menuBarCountSweepID == sweepID else { return }
            self.menuBarCountRefreshTask = nil
        }
    }

    /// Whether an account-wide count sweep is currently fetching (test probe).
    var isMenuBarCountSweepInFlight: Bool { menuBarCountRefreshTask != nil }

    private func startMenuBarCountRefreshLoopIfNeeded() {
        guard loadsEveryList, menuBarCountRefreshLoop == nil else { return }
        // Reminders alone can wait longer than a number on screen.
        let interval = menuBarCounterMode == .off ? menuBarCountRefreshInterval * 3 : menuBarCountRefreshInterval
        menuBarCountRefreshLoop = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }
                guard let self, self.isSignedIn, self.loadsEveryList else { return }
                // Ticks refresh the selected list too, so a popover left closed
                // for hours does not pin a stale contribution.
                self.scheduleMenuBarCountRefresh(includingSelectedList: true)
            }
        }
    }

    private func stopMenuBarCountRefresh() {
        menuBarCountRefreshLoop?.cancel()
        menuBarCountRefreshLoop = nil
        menuBarCountRefreshTask?.cancel()
        menuBarCountRefreshTask = nil
    }

    private func refreshMenuBarCounts(includingSelectedList: Bool, skippingRecent: Bool) async {
        let shownIDs = visiblePanes.compactMap(\.selectedListId)
        let listIDs = taskLists.map(\.id).filter { listID in
            !(skippingRecent && wasFetchedRecently(listID))
                && (!settingsSync.isSettingsList(listID) || shownIDs.contains(listID))
        }
        await fetchQuietly(listIDs, includingSelectedList: includingSelectedList) {
            loadsEveryList
        }
    }

    /// The list picker opened: its counts need every list, and with the menu
    /// bar count off nothing else fetches those not on screen. Waits for a
    /// sweep or an earlier call still running; lists fetched in the last few
    /// minutes are left alone.
    func refreshPickerCounts() async {
        if let running = pickerCountRefreshTask {
            await running.value
            return
        }
        guard isSignedIn else { return }
        // Each waits only for one that started before it, so the two can't
        // end up waiting for each other.
        let sweep = menuBarCountRefreshTask
        let refresh = Task { [weak self] in
            await sweep?.value
            await self?.fetchPickerCounts()
        }
        pickerCountRefreshTask = refresh
        await refresh.value
        pickerCountRefreshTask = nil
    }

    private func fetchPickerCounts() async {
        let listIDs = ordinaryLists.map(\.id).filter { !PendingEditQueue.isTemporaryID($0) && !wasFetchedRecently($0) }
        await fetchQuietly(listIDs, includingSelectedList: false) { true }
    }

    /// Whether the picker's counts, the views and a return to the iOS app can
    /// do without fetching a list again.
    private func wasFetchedRecently(_ listID: String) -> Bool {
        guard openTaskCount(ofListID: listID) != nil, isUpToDate(listID),
              let savedAt = taskSavedAtByListID[listID]
        else { return false }
        return currentDate().timeIntervalSince(savedAt) <= Self.recentFetchLifetime
    }

    private static let recentFetchLifetime: TimeInterval = 5 * 60
    @ObservationIgnored private var pickerCountRefreshTask: Task<Void, Never>?

    /// Fetches lists into `taskCacheByListID` for counting, and brings their
    /// reminders up to date. Off the visible load path on purpose: never
    /// toggles `isLoading`, never sets
    /// `errorMessage` (failures are skipped), never bumps a pane's
    /// `taskLoadRequestID`, and never calls `handleError` (a background 401
    /// must not sign the user out; the next foreground refresh surfaces it).
    /// Each list captures the task-state generation before its request and
    /// discards the snapshot if anything was committed meanwhile, exactly like
    /// `refreshTasks()`. A list a visible pane shows is only written when
    /// `includingSelectedList` is true, every pane showing it was already
    /// showing it when the request started with no newer foreground load
    /// since, and the generation is unchanged; then those panes' `tasks` and
    /// the cache entry are replaced. Fetches are sequential on purpose (small
    /// N, no request burst), and stop once `isWanted` is false. With
    /// `skipsUnchanged`, a list that came back as it was is not drawn, saved
    /// or handed to the widget again.
    private func fetchQuietly(
        _ listIDs: [String],
        includingSelectedList: Bool,
        skipsUnchanged: Bool = false,
        while isWanted: @MainActor () -> Bool
    ) async {
        for listID in listIDs {
            guard isSignedIn, isWanted(), !Task.isCancelled else { return }
            // Fetched lists would overwrite queued edits shown in the caches.
            // Checked before each fetch: an edit may be queued during one.
            guard pendingEdits.isEmpty else { return }
            // Gone with its account or deleted meanwhile: another account must
            // not be asked for it.
            guard taskLists.contains(where: { $0.id == listID }) else { continue }
            let showingPanes = visiblePanes.filter { $0.selectedListId == listID }
            let wasShown = !showingPanes.isEmpty
            if !includingSelectedList, visiblePanes.contains(where: { shownListIDs(in: $0).contains(listID) }) { continue }
            // The answer could predate the move; the next sweep has it.
            if hasUnconfirmedMove(in: listID) { continue }
            let generation = taskGeneration(of: listID)
            let requestIDsByPane = showingPanes.map { ($0, $0.taskLoadRequestID) }
            // Captured before the request for the same stale-write reason as
            // `loadTasks(for:into:)`.
            let requestStartedAt = Date()
            guard let fetched = try? await api.listTasks(listId: listID) else { continue }
            guard isSignedIn, isWanted(),
                  taskGeneration(of: listID) == generation,
                  taskLists.contains(where: { $0.id == listID })
            else { continue }
            let nowShowingPanes = visiblePanes.filter { $0.selectedListId == listID }
            if !nowShowingPanes.isEmpty {
                guard includingSelectedList else { continue }
                // A pane that switched onto the list during the request, or
                // started a newer load, is served by the foreground path.
                let isCurrentForEveryPane = nowShowingPanes.allSatisfy { pane in
                    requestIDsByPane.contains { $0.0 === pane && $0.1 == pane.taskLoadRequestID }
                }
                guard isCurrentForEveryPane else { continue }
                for pane in nowShowingPanes where !skipsUnchanged || pane.tasks != fetched {
                    pane.tasks = fetched
                }
                tasksUpdatedDate = currentDate()
            } else if wasShown {
                // Was shown when the request started but not any more; the
                // list switch already loaded it through the foreground path.
                continue
            }
            // A list known only from the saved copy still has to be marked fresh.
            if skipsUnchanged, taskCacheByListID[listID] == fetched,
               !partiallyCachedListIDs.contains(listID), !staleListIDs.contains(listID),
               !savedOnlyListIDs.contains(listID), !lastRequestFailedOffline {
                taskSavedAtByListID[listID] = currentDate()
                continue
            }
            cacheFetchedTasks(fetched, for: listID, requestStartedAt: requestStartedAt)
            if remindsAboutEveryList {
                // Not awaited: the first one can wait for the answer to
                // macOS's permission question, and the count should not.
                enqueueNotificationWork { [weak self] in
                    await self?.performDueDateNotificationSync(forListID: listID)
                }
            }
        }
    }

    /// While the iOS app is not on screen: sends waiting edits, then fetches
    /// every known list and updates its reminders. New lists wait for the next
    /// refresh on screen. The fetches show no error and sign nobody out;
    /// sending an edit with a revoked sign-in signs out as it does on screen.
    func refreshInBackground() async {
        guard isSignedIn, !isDemoMode else { return }
        let hadEdits = !pendingEdits.isEmpty
        if hadEdits { await syncPendingEdits() }
        // One after the other: an older answer must not replace a newer one.
        await menuBarCountRefreshTask?.value
        // Sending edits ends with a fetch of every list: those are not asked
        // for twice.
        await refreshMenuBarCounts(includingSelectedList: true, skippingRecent: hadEdits)
        // iOS suspends the app once this returns.
        await notificationWorkTask?.value
        await waitForTaskCacheSave()
    }

    // MARK: - Lists on screen

    /// Every `interval` while `isOnScreen`, brings the lists on screen up to
    /// date. The app starts it once, at launch.
    func keepShownTasksFresh(every interval: Duration = .seconds(60), while isOnScreen: @escaping @MainActor () -> Bool) {
        shownRefreshLoop?.cancel()
        shownRefreshLoop = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }
                guard let self else { return }
                if isOnScreen() { await self.refreshShownQuietly() }
            }
        }
    }

    /// Fetches only the lists on screen, each once (those of a view only when
    /// not fetched in the last 5 minutes), as quietly as the count
    /// sweep. Waits for the next time when a load or a sweep is running already.
    func refreshShownQuietly() async {
        guard isSignedIn, !isDemoMode, !isLoading, !isPathForcedDown,
              shownRefreshTask == nil, menuBarCountRefreshTask == nil else { return }
        var listIDs: [String] = []
        for pane in visiblePanes {
            // A view can show many lists: each is asked for every 5 minutes.
            let shown = pane.selectedListId.map { [$0] } ?? shownListIDs(in: pane).filter { !wasFetchedRecently($0) }
            for listID in shown where !listIDs.contains(listID) && !PendingEditQueue.isTemporaryID(listID) {
                listIDs.append(listID)
            }
        }
        guard !listIDs.isEmpty else { return }
        let task = Task {
            await fetchQuietly(listIDs, includingSelectedList: true, skipsUnchanged: true) { true }
        }
        shownRefreshTask = task
        await task.value
        shownRefreshTask = nil
    }

    func refreshForMenuPresentation() async {
        // The day may have changed since the views were last filled.
        rebuildViews()
        guard isSignedIn, !isLoading else { return }

        // Opening the popover is a natural moment to retry: the path may
        // look fine while Google was unreachable a moment ago.
        if !isDemoMode, !pendingEdits.isEmpty {
            await syncPendingEdits()
            return
        }

        if taskLists.isEmpty || (selectedListId == nil && primaryPane.selectedViewID == nil) || savedTasksDate != nil {
            await loadTaskLists()
        } else {
            ensureSecondaryPaneSelection()
            await refreshTasks(skippingRecent: true)
        }
    }

    /// Explicit refresh: fetches both active and completed tasks fresh from
    /// the server for every visible pane, one request per distinct list
    /// (concurrently when the panes show different lists).
    /// `skippingRecent` is for views, which show many lists (`loadViews`).
    func refreshTasks(skippingRecent: Bool = false) async {
        // Beside the tasks, which don't wait for it.
        settingsSync.syncSoon()
        // A fetch would otherwise overwrite an order Google does not have yet.
        await flushPendingMoves()
        if visiblePanes.contains(where: { $0.selectedViewID != nil }) {
            await loadViews(in: visiblePanes, skippingRecent: skippingRecent)
            return
        }
        var listIDs: [String] = []
        for pane in visiblePanes {
            if let listId = pane.selectedListId, !listIDs.contains(listId) {
                listIDs.append(listId)
            }
        }
        guard !listIDs.isEmpty else { return }
        if listIDs.count == 1 {
            let listId = listIDs[0]
            await loadTasks(for: listId, into: visiblePanes.filter { $0.selectedListId == listId })
            return
        }
        // Two lists: fetch in parallel. `Task {}` inherits the main actor, so
        // the pane references never leave it.
        let loads = listIDs.map { listId in
            Task { [weak self] in
                guard let self else { return }
                await self.loadTasks(for: listId, into: self.visiblePanes.filter { $0.selectedListId == listId })
            }
        }
        for load in loads {
            await load.value
        }
    }

    /// Refreshes the list `pane` shows, applying the response to every visible
    /// pane showing that list as well.
    func refreshTasks(in pane: TaskListPane, skippingRecent: Bool = false) async {
        await flushPendingMoves()
        if pane.selectedViewID != nil {
            await loadViews(in: [pane], skippingRecent: skippingRecent)
            return
        }
        guard let listId = pane.selectedListId else { return }
        var targets = visiblePanes.filter { $0.selectedListId == listId }
        if !targets.contains(where: { $0 === pane }) {
            targets.append(pane)
        }
        await loadTasks(for: listId, into: targets)
    }

    /// Guards the reload in `loadTasks`: the recovery refreshes the lists,
    /// which loads tasks again, and a second 404 must not recurse.
    private var isRecoveringFromMissingList = false

    /// One request for `listId`, applied to every pane in `targetPanes`
    /// through its own load token, so each pane's stale-load protection and
    /// loading flag work independently.
    private func loadTasks(for listId: String, into targetPanes: [TaskListPane]) async {
        // Same reason as `loadTaskLists()`: queued edits are sent first.
        if !isDemoMode, !pendingEdits.isEmpty {
            startPendingEditSync()
            return
        }
        // Captured before the request so the widget publisher can reject an
        // older overlapping fetch that happens to finish later; see
        // `cacheFetchedTasks(_:for:requestStartedAt:)`.
        let requestStartedAt = Date()
        let tokens = targetPanes.map { beginTaskLoad(for: listId, in: $0) }
        defer { tokens.forEach(finishTaskLoad) }
        do {
            let allTasks = try await api.listTasks(listId: listId)
            // A change to this list or a sign-out during the fetch makes this snapshot
            // stale for the cache as well as the visible list; drop it. Every
            // token shares the generation captured before the request.
            guard tokens.first?.generation == taskGeneration(of: listId) else { return }
            cacheFetchedTasks(allTasks, for: listId, requestStartedAt: requestStartedAt)
            for token in tokens {
                applyLoadedTasks(allTasks, for: token)
            }
            if tokens.contains(where: isCurrentTaskLoad) {
                await syncDueDateNotificationsIfNeeded()
            }
        } catch {
            // A 404 means the list is gone from the account — deleted from the
            // Google Tasks website while the app was running. Re-fetch the
            // lists so the panes move off it; asking again would fail the same
            // way until the next launch.
            if isMissingListError(error), isSignedIn, !isRecoveringFromMissingList {
                isRecoveringFromMissingList = true
                taskCacheByListID[listId] = nil
                partiallyCachedListIDs.remove(listId)
                await loadTaskLists()
                isRecoveringFromMissingList = false
                return
            }
            // Once, not per pane.
            if tokens.contains(where: isCurrentTaskLoad) {
                handleError(error)
            }
        }
    }

    /// Whether `error` says the list itself is gone, rather than the request
    /// failing for a reason a retry could survive.
    private func isMissingListError(_ error: Error) -> Bool {
        guard case let APIError.serverError(status, _) = error else { return false }
        return status == 404
    }

    @discardableResult
    func addTask(
        title: String,
        dueDate: Date? = nil,
        in pane: TaskListPane? = nil
    ) async -> TaskItem? {
        guard !isDisconnecting else { return nil }
        let pane = pane ?? primaryPane
        guard let listId = addTargetList(in: pane)?.id ?? pane.selectedListId else { return nil }
        // A chosen date wins over the one the view gives.
        let due = (dueDate ?? savedView(in: pane)?.show.newTaskDueDate(now: currentDate()))
            .map { DateFormatting.formatGoogleTaskDueDate($0) }
        if shouldQueueEdit(to: listId) || shouldQueueCreate(in: listId) {
            return createTaskOffline(title: title, due: due, parentId: nil, in: listId)
        }
        let request = nextRequestOrder()
        let knownIDs = knownTaskIDs(in: listId)
        let create = PendingEdit.Kind.createTask(
            listID: listId,
            task: Self.newTask(title: title, due: due, parentId: nil)
        )
        do {
            let task = try await sendDirectly(request, edits: [create], knownIDs: knownIDs) {
                try await api.createTask(listId: listId, title: title, due: due)
            }
            guard isSignedIn else { return nil }
            noteCreatedHere(task.id)
            commitTaskChange(to: listId) { tasks in
                // A fetch may have shown it before the reply came.
                tasks.removeAll { $0.id == task.id }
                tasks.insert(task, at: 0)
            }
            await syncDueDateNotificationsIfNeeded()
            return task
        } catch {
            guard isSignedIn, !(error is SessionEndedError) else { return nil }
            if canQueue(after: error) {
                markRequestFailedOffline()
                if let arrived = taskShownWithoutReply(
                    title: title, due: due, parentId: nil, in: listId, knownIDs: knownIDs
                ) {
                    return arrived
                }
                return createTaskOffline(
                    title: title,
                    due: due,
                    parentId: nil,
                    in: listId,
                    failedRequest: request,
                    knownIDs: knownIDs
                )
            }
            handleUnsavedEdit(error, [create], request: request)
            return nil
        }
    }

    /// Shows a task with a temporary id where Google would put it (first
    /// among its siblings) and queues its creation. `failedRequest` is the
    /// order of the direct request that failed first, if there was one.
    private func createTaskOffline(
        title: String,
        notes: String? = nil,
        due: String? = nil,
        parentId: String?,
        in listId: String,
        failedRequest: Int? = nil,
        knownIDs: [String]? = nil
    ) -> TaskItem {
        let task = Self.newTask(title: title, notes: notes, due: due, parentId: parentId)
        commitTaskChange(to: listId) { tasks in
            tasks = tasksWithCreatedTask(task, in: tasks)
        }
        queueEdit(.createTask(listID: listId, task: task), failedRequest: failedRequest, knownIDs: knownIDs)
        if due != nil {
            enqueueNotificationWork { [weak self] in await self?.performDueDateNotificationSync() }
        }
        return task
    }

    /// A task Google does not have yet, with a temporary id.
    private static func newTask(
        title: String,
        notes: String? = nil,
        due: String? = nil,
        parentId: String?
    ) -> TaskItem {
        TaskItem(
            id: PendingEditQueue.makeTemporaryID(),
            title: title,
            notes: notes,
            status: .needsAction,
            due: due,
            selfLink: nil,
            parent: parentId,
            position: nil,
            updated: nil
        )
    }

    /// Creates a subtask under `parentId`. The Tasks API inserts a task that
    /// carries a parent and no `previous` as the parent's first child, and
    /// the existing siblings' positions can change server-side to make room,
    /// so the created task's returned position is not comparable with the
    /// stale sibling positions held locally: it can tie with, or sort after,
    /// the sibling it actually precedes on the server. The commit therefore
    /// places the task first among its siblings the way a move would,
    /// rewriting the sibling group's positions; the exact server positions
    /// reconcile on the next refresh.
    @discardableResult
    func addSubtask(title: String, parentId: String, in pane: TaskListPane? = nil) async -> TaskItem? {
        guard !isDisconnecting else { return nil }
        let parentId = currentTaskID(parentId)
        let pane = pane ?? primaryPane
        guard let listId = listID(ofTaskID: parentId, in: pane) else { return nil }
        if shouldQueueEdit(to: listId, changing: [parentId]) || shouldQueueCreate(in: listId) {
            return createTaskOffline(title: title, parentId: parentId, in: listId)
        }
        let request = nextRequestOrder()
        let knownIDs = knownTaskIDs(in: listId)
        let create = PendingEdit.Kind.createTask(listID: listId, task: Self.newTask(title: title, parentId: parentId))
        do {
            let task = try await sendDirectly(request, edits: [create], knownIDs: knownIDs) {
                try await api.createTask(listId: listId, title: title, parentId: parentId)
            }
            guard isSignedIn else { return nil }
            noteCreatedHere(task.id)
            commitTaskChange(to: listId) { tasks in
                tasks.removeAll { $0.id == task.id }
                // File it under the parent that was asked for; the reorder
                // reads the parent off the task.
                var subtask = task
                subtask.parent = parentId
                tasks = tasksWithCreatedTask(subtask, in: tasks)
            }
            await syncDueDateNotificationsIfNeeded()
            return task
        } catch {
            guard isSignedIn, !(error is SessionEndedError) else { return nil }
            if canQueue(after: error) {
                markRequestFailedOffline()
                if let arrived = taskShownWithoutReply(title: title, parentId: parentId, in: listId, knownIDs: knownIDs) {
                    return arrived
                }
                return createTaskOffline(
                    title: title,
                    parentId: parentId,
                    in: listId,
                    failedRequest: request,
                    knownIDs: knownIDs
                )
            }
            handleUnsavedEdit(error, [create], request: request)
            return nil
        }
    }

    /// Completes or reopens `task`, or does nothing when it is that way
    /// already, for example because Google refused the change being undone,
    /// or was deleted while its row was still on screen.
    func setTask(_ task: TaskItem, completed: Bool, in pane: TaskListPane? = nil) async {
        let taskID = currentTaskID(task.id)
        // Looked up in its list: a view may show it no longer.
        let current = siblingTasks(ofTaskID: taskID, in: pane ?? primaryPane).first { $0.id == taskID }
        guard let current, current.isCompleted != completed else { return }
        await toggleTask(task, in: pane)
    }

    /// `knownListID` is the task's list where no pane shows it.
    func toggleTask(_ task: TaskItem, in pane: TaskListPane? = nil, listID knownListID: String? = nil) async {
        guard !isDisconnecting else { return }
        let task = withCurrentTaskIDs(task)
        let pane = pane ?? primaryPane
        guard let listId = knownListID ?? listID(ofTaskID: task.id, in: pane) else { return }
        // Hand over a pending Move burst first: its place is counted among
        // the open tasks, which this changes.
        enqueuePendingMoveBurst()
        // Toggle from the live value so a rapid second click on a stale row
        // snapshot reverses the first toggle instead of repeating it.
        // A view may hide the task's subtasks, so look in the list itself.
        let listTasks = pane.selectedListId == listId ? pane.tasks : tasks(in: listId)
        let original = listTasks.first(where: { $0.id == task.id }) ?? task
        // Stamped like Google will stamp it, so under Last modified the task
        // moves once, now, instead of again when the response lands.
        let modifiedAt = Date()
        var updated = original.stampedAsModified(at: modifiedAt)
        updated.isCompleted.toggle()

        // Completing a parent also completes its open subtasks, matching Google Tasks.
        // Un-completing a parent does not cascade.
        let cascadedChildren = updated.isCompleted
            ? tasksSortedByGooglePosition(listTasks.filter { $0.parent == original.id && !$0.isCompleted })
            : []
        let completedChildren = cascadedChildren.map { child in
            var completedChild = child.stampedAsModified(at: modifiedAt)
            completedChild.isCompleted = true
            return completedChild
        }

        // Optimistic update: immediately reflect in UI
        commitTaskChange(to: listId) { tasks in
            for optimisticTask in [updated] + completedChildren {
                if let index = tasks.firstIndex(where: { $0.id == optimisticTask.id }) {
                    tasks[index] = optimisticTask
                }
            }
        }

        countForSupportCard(isCompleted: updated.isCompleted)

        if shouldQueueEdit(to: listId, changing: [original.id] + cascadedChildren.map(\.id)) {
            queueEdit(.update(listID: listId, before: original, after: updated))
            for (child, completedChild) in zip(cascadedChildren, completedChildren) {
                queueEdit(.update(listID: listId, before: child, after: completedChild))
            }
            await syncDueDateNotificationsIfNeeded()
            return
        }

        let request = nextRequestOrder()
        let childEdits = zip(cascadedChildren, completedChildren).map { child, completedChild in
            PendingEdit.Kind.update(listID: listId, before: child, after: completedChild)
        }
        let edits = [PendingEdit.Kind.update(listID: listId, before: original, after: updated)] + childEdits
        do {
            // The subtasks count as unanswered too: theirs are sent next.
            let result = try await sendDirectly(
                request,
                changing: [original.id] + cascadedChildren.map(\.id),
                edits: edits
            ) {
                try await api.updateTask(listId: listId, taskId: original.id, task: updated)
            }
            guard isSignedIn else { return }
            // Update with server response
            commitSavedTask(result, to: listId)
        } catch {
            guard isSignedIn, !(error is SessionEndedError) else { return }
            if Self.endsSession(error) {
                handleUnsavedEdit(error, edits, request: request)
                return
            }
            if canQueue(after: error) {
                // Keep the optimistic completions; Google gets them later.
                markRequestFailedOffline()
                queueEdit(.update(listID: listId, before: original, after: updated), failedRequest: request)
                for (child, completedChild) in zip(cascadedChildren, completedChildren) {
                    queueEdit(
                        .update(listID: listId, before: child, after: completedChild),
                        failedRequest: request,
                        attempted: false
                    )
                }
                await syncDueDateNotificationsIfNeeded()
                return
            }
            // Revert the optimistic completions on failure and skip the
            // cascaded child updates. Only the status field is rewound, and
            // only while it still holds the optimistic value, so edits
            // committed while the request was in flight survive the revert.
            countForSupportCard(isCompleted: original.isCompleted)
            commitTaskChange(to: listId) { tasks in
                revertOptimisticCompletion(from: updated, to: original, in: &tasks)
                for (child, completedChild) in zip(cascadedChildren, completedChildren) {
                    revertOptimisticCompletion(from: completedChild, to: child, in: &tasks)
                }
            }
            for task in [original] + cascadedChildren {
                rebaseQueuedUpdates(onto: task, in: listId)
            }
            handleUnsavedEdit(error, edits, request: request)
            return
        }

        for (index, completedChild) in completedChildren.enumerated() {
            do {
                let result = try await sendDirectly(
                    request,
                    changing: completedChildren[index...].map(\.id),
                    edits: Array(childEdits[index...])
                ) {
                    try await api.updateTask(listId: listId, taskId: completedChild.id, task: completedChild)
                }
                guard isSignedIn else { return }
                commitSavedTask(result, to: listId)
            } catch {
                guard isSignedIn, !(error is SessionEndedError) else { return }
                if canQueue(after: error), let child = cascadedChildren.first(where: { $0.id == completedChild.id }) {
                    markRequestFailedOffline()
                    queueEdit(.update(listID: listId, before: child, after: completedChild), failedRequest: request)
                    continue
                }
                // Leave the optimistic completion in place; the next refresh reconciles
                handleUnsavedEdit(error, Array(childEdits[index...]), request: request)
                guard isSignedIn else { return }
            }
        }
        await syncDueDateNotificationsIfNeeded()
    }

    /// Saves an edited task. Pass `changesDeadline` when the edit sets, moves
    /// or clears the deadline; otherwise it is left as Google has it.
    /// `opened` is the copy an editor started from: only what differs from it
    /// is the user's change. The task may have been refreshed since, and when
    /// the same field changed there too, the replay asks which one to keep.
    /// `openedInListID` is the task's list when `pane` may show another one by
    /// now. `keepsDeadlineRefusal` leaves the message saying why the deadline
    /// of this same edit is missing.
    @discardableResult
    func updateTask(
        _ task: TaskItem,
        openedAs opened: TaskItem? = nil,
        changesDeadline: Bool = false,
        in pane: TaskListPane? = nil,
        openedInListID: String? = nil,
        keepsDeadlineRefusal: Bool = false
    ) async -> TaskSaveOutcome {
        guard !isDisconnecting else { return .failed }
        var task = withCurrentTaskIDs(task)
        let pane = pane ?? primaryPane
        let openedListID = openedInListID.map { adoptedListIDs[$0] ?? $0 }
        // A view finds the task where it is now.
        let viewedListID = pane.selectedViewID == nil ? nil : listID(ofTaskID: task.id, in: pane)
        guard let listId = viewedListID ?? openedListID ?? pane.selectedListId else { return .failed }
        // Gone with its account: the request would go to another one.
        if openedListID != nil, !taskLists.contains(where: { $0.id == listId }), !settingsSync.isSettingsList(listId) {
            errorMessage = "Changes to “\(task.title)” weren’t saved: its list is no longer here."
            return .failed
        }
        // Taken now: by the time the request fails, the task on screen may
        // hold a newer change.
        let before = tasks(in: listId).first { $0.id == task.id } ?? task
        if !changesDeadline {
            // `task` may be an editor's older copy.
            task.deadline = (opened ?? before).deadline
        }
        if let opened = opened.map(withCurrentTaskIDs) {
            let edited = task
            task = before.applyingChanges(from: opened, to: edited)
            // Differs where both changed the same field. With edits of the
            // task still queued, the other change was made here.
            let changedThere = edited.applyingChanges(from: opened, to: before)
            if !PendingEditQueue.hasSameFields(task, changedThere),
               !pendingEdits.edits.contains(where: { $0.taskID == task.id }) {
                await askAboutUpdate(from: opened, to: edited, showing: task, in: listId)
                return .saved
            }
        }
        if shouldQueueEdit(to: listId, changing: [task.id]) {
            await updateTaskOffline(task, in: listId)
            return .saved
        }
        let request = nextRequestOrder()
        let edits: [PendingEdit.Kind] = PendingEditQueue.hasSameFields(before, task)
            ? []
            : [.update(listID: listId, before: before, after: task)]
        do {
            let result = try await sendDirectly(request, changing: [task.id], edits: edits) { [task] in
                try await api.updateTask(
                    listId: listId,
                    taskId: task.id,
                    task: task,
                    changesDeadline: changesDeadline
                )
            }
            guard isSignedIn else { return .failed }
            if !keepsDeadlineRefusal {
                clearDeadlineRefusal(in: pane)
            }
            commitSavedTask(result, to: listId)
            await syncDueDateNotificationsIfNeeded()
            return .saved
        } catch {
            guard isSignedIn, !(error is SessionEndedError) else { return .failed }
            if canQueue(after: error) {
                markRequestFailedOffline()
                if let edit = edits.first {
                    queueEdit(edit, failedRequest: request)
                    showQueuedUpdates(of: task.id)
                }
                await syncDueDateNotificationsIfNeeded()
                return .saved
            }
            // The API doesn't say which tasks repeat, so a deadline on one is
            // only found out here. Short, so the popover's strip shows it whole.
            if changesDeadline, task.deadline != nil, case APIError.serverError(400, let body) = error {
                let message = Self.deadlineRefusalMessage(body)
                // Nothing was saved: a sign-out waiting for it stops.
                pendingSignOut = nil
                errorMessage = message
                shownDeadlineRefusal = (message, pane)
                return .deadlineRefused
            }
            handleUnsavedEdit(error, edits, request: request)
            return .failed
        }
    }

    private static func deadlineRefusalMessage(_ body: String?) -> String {
        GoogleErrorText.isAboutRepeatingTask(body)
            ? "Repeating tasks can't have a deadline."
            : "Couldn't save: \(GoogleErrorText.message(in: body) ?? "Server error 400")"
    }

    /// Takes a refused deadline's message down once it no longer applies: a
    /// later save in `pane` went through, or another editor opens or this one
    /// closes there. An error that replaced it stays until dismissed.
    func clearDeadlineRefusal(in pane: TaskListPane) {
        guard let refusal = shownDeadlineRefusal, refusal.pane === pane else { return }
        if errorMessage == refusal.message {
            errorMessage = nil
        }
        shownDeadlineRefusal = nil
    }

    /// Queues an edit made on a copy older than the one on screen, of a field
    /// that changed since: against that older copy, so the replay finds the
    /// other device's change and asks instead of writing over it.
    private func askAboutUpdate(
        from opened: TaskItem,
        to edited: TaskItem,
        showing task: TaskItem,
        in listId: String
    ) async {
        commitTaskChange(to: listId) { tasks in
            if let index = tasks.firstIndex(where: { $0.id == task.id }) {
                tasks[index] = tasks[index].withFields(of: task)
            }
        }
        queueEdit(.update(listID: listId, before: opened, after: edited))
        await syncDueDateNotificationsIfNeeded()
    }

    /// Shows an edit at once and queues it against the copy Google last sent.
    private func updateTaskOffline(_ task: TaskItem, in listId: String) async {
        let before = tasks(in: listId).first { $0.id == task.id } ?? task
        commitTaskChange(to: listId) { tasks in
            if let index = tasks.firstIndex(where: { $0.id == task.id }) {
                // Only the fields: `task` may be an editor's older copy.
                tasks[index] = tasks[index].withFields(of: task)
            }
        }
        queueEdit(.update(listID: listId, before: before, after: task))
        await syncDueDateNotificationsIfNeeded()
    }

    // MARK: - Editing in the list (iOS)

    /// Saves an edit from a row or screen that may be closing, so nothing can
    /// come back to it: the edit is on disk when this returns, and is then
    /// sent like one made offline. If Google refuses it, or the task changed
    /// or vanished there, it waits for review. `before` is the task the edit
    /// was made on.
    func saveEdit(before: TaskItem, after: TaskItem, listID: String) {
        guard isSignedIn, !isDisconnecting, !PendingEditQueue.hasSameFields(before, after) else { return }
        let edit = PendingEdit.Kind.update(listID: listID, before: before, after: after)
        if let accountID = accountIDByHiddenListID[listID], !taskLists.contains(where: { $0.id == listID }) {
            keepForNextSignIn(edit, accountID: accountID)
            return
        }
        commitTaskChange(to: listID) { tasks in
            if let index = tasks.firstIndex(where: { $0.id == after.id }) {
                tasks[index] = after
            }
        }
        guard !isDemoMode else {
            let changesDeadline = PendingEditQueue.changesDeadline(from: before, to: after)
            Task { [api] in
                _ = try? await api.updateTask(
                    listId: listID, taskId: after.id, task: after, changesDeadline: changesDeadline
                )
            }
            return
        }
        queueEdit(edit)
        Task { await syncDueDateNotificationsIfNeeded() }
    }

    /// Saves an edit in a list that left the screen with its account. One
    /// that has to sign in again gets the edit then; a removed one never.
    private func keepForNextSignIn(_ edit: PendingEdit.Kind, accountID: String) {
        guard let session = accountSessions.first(where: { $0.account?.id == accountID }) else { return }
        var queue = PendingEditQueue()
        queue.enqueue(edit)
        queue.fillAccountIDs { _ in accountID }
        keptEdits.append(PendingEditSnapshot(accountEmail: session.email, queue: queue, conflicts: []))
        savePendingEdits()
    }

    /// Adds a task typed in a list the way `saveEdit` saves an edit. Google
    /// puts a new task first; `isLast` moves it after its open siblings.
    /// `added` gets the task, which has a temporary id unless in the demo.
    func saveNewTask(
        title: String,
        notes: String? = nil,
        due: Date? = nil,
        deadline: Date? = nil,
        parentID: String? = nil,
        listID: String,
        isLast: Bool = false,
        added: (@MainActor (TaskItem) -> Void)? = nil
    ) {
        let listID = adoptedListIDs[listID] ?? listID
        guard isSignedIn, !isDisconnecting, taskLists.contains(where: { $0.id == listID }) else { return }
        let parentID = parentID.map(currentTaskID)
        let due = due.map { DateFormatting.formatGoogleTaskDueDate($0) }
        guard !isDemoMode else {
            Task {
                await addDemoTask(
                    title: title, notes: notes, due: due, deadline: deadline,
                    parentID: parentID, listID: listID, added: added
                )
            }
            return
        }
        let siblings = tasksSortedByGooglePosition(
            tasks(in: listID).filter { $0.parent == parentID && !$0.isCompleted }
        )
        let task = createTaskOffline(title: title, notes: notes, due: due, parentId: parentID, in: listID)
        if isLast, let last = siblings.last, let reordered = tasksReorderedAfterMove(
            tasks(in: listID), movedTaskID: task.id, newParentID: parentID, previousTaskID: last.id
        ) {
            commitTaskChange(to: listID) { $0 = reordered }
            queueEdit(.move(
                listID: listID, task: task, parentID: parentID, previousID: last.id, destinationListID: nil
            ))
        }
        // Google takes a deadline only on a task it has.
        if deadline != nil, let created = tasks(in: listID).first(where: { $0.id == task.id }) {
            var edited = created
            edited.deadlineDate = deadline
            saveEdit(before: created, after: edited, listID: listID)
        }
        if let created = tasks(in: listID).first(where: { $0.id == task.id }) { added?(created) }
    }

    /// Demo mode has no queue, so there a new task shows a moment later.
    private func addDemoTask(
        title: String, notes: String?, due: String?, deadline: Date?, parentID: String?, listID: String,
        added: (@MainActor (TaskItem) -> Void)?
    ) async {
        guard var task = try? await api.createTask(
            listId: listID, title: title, notes: notes, due: due, parentId: parentID
        ) else { return }
        if deadline != nil {
            task.deadlineDate = deadline
            _ = try? await api.updateTask(listId: listID, taskId: task.id, task: task, changesDeadline: true)
        }
        guard isDemoMode else { return }
        commitTaskChange(to: listID) { [task] tasks in
            tasks.removeAll { $0.id == task.id }
            tasks = tasksWithCreatedTask(task, in: tasks)
        }
        added?(task)
    }

    func deleteTask(_ task: TaskItem, in pane: TaskListPane? = nil) async {
        guard !isDisconnecting else { return }
        let task = withCurrentTaskIDs(task)
        let pane = pane ?? primaryPane
        guard let listId = listID(ofTaskID: task.id, in: pane) else { return }
        if shouldQueueEdit(to: listId, changing: [task.id]) {
            await deleteTaskOffline(task, in: listId)
            return
        }
        let request = nextRequestOrder()
        let known = tasks(in: listId).first { $0.id == task.id } ?? task
        let edits = [PendingEdit.Kind.delete(listID: listId, task: known)]
        do {
            try await sendDirectly(request, changing: [task.id], edits: edits) {
                try await api.deleteTask(listId: listId, taskId: task.id)
            }
            guard isSignedIn else { return }
            await removeDeletedTask(task.id, from: listId)
        } catch {
            guard isSignedIn, !(error is SessionEndedError) else { return }
            if canQueue(after: error) {
                markRequestFailedOffline()
                await deleteTaskOffline(task, in: listId, attempted: true)
                return
            }
            handleUnsavedEdit(error, edits, request: request)
        }
    }

    /// Removes the task at once and queues the delete against the copy
    /// Google last sent. A delete always goes last: it replaces the queued
    /// changes of the task. `attempted` says a direct request for it failed.
    private func deleteTaskOffline(_ task: TaskItem, in listId: String, attempted: Bool = false) async {
        let shown = tasks(in: listId)
        let known = shown.first { $0.id == task.id } ?? task
        // Nothing is sent for a task Google never got, so the subtasks Google
        // has that were put under it need their own delete.
        let deleted = pendingEdits.isUnsentCreate(of: task.id, sending: pendingEditInFlightID)
            ? knownTasks(topmostBeneath: task.id, in: shown) + [known]
            : [known]
        for task in deleted {
            let beneath = Set(taskIDsIncludingDescendants(of: task.id, in: shown)).subtracting([task.id])
            queueEdit(
                .delete(listID: listId, task: task),
                attempted: attempted,
                knownSubtasks: shown.filter { beneath.contains($0.id) }
            )
        }
        await removeDeletedTask(task.id, from: listId)
    }

    /// The tasks Google has that are beneath `taskID`, created offline,
    /// without those beneath another one of them.
    private func knownTasks(topmostBeneath taskID: String, in tasks: [TaskItem]) -> [TaskItem] {
        tasks.filter { $0.parent == taskID }.flatMap { child in
            PendingEditQueue.isTemporaryID(child.id) ? knownTasks(topmostBeneath: child.id, in: tasks) : [child]
        }
    }

    /// Drops a deleted task and its subtasks from the list and their reminders.
    private func removeDeletedTask(_ taskID: String, from listId: String) async {
        do {
            var removedIDs: [String] = []
            commitTaskChange(to: listId) { tasks in
                removedIDs = taskIDsIncludingDescendants(of: taskID, in: tasks)
                tasks.removeAll { removedIDs.contains($0.id) }
            }
            let removedTaskIDs = removedIDs
            let dueDateNotificationService = dueDateNotificationService
            await enqueueNotificationWork {
                await dueDateNotificationService.removeNotifications(
                    forTaskIDs: removedTaskIDs,
                    inListID: listId
                )
            }.value
        }
    }

    /// Moves a task under `newParentID` (top level when nil), directly after
    /// sibling `previousTaskID` (first among siblings when nil). Applies the
    /// reorder optimistically, sends it after any earlier moves
    /// (`enqueueMove(_:)`), and rolls back if the API move fails. Ignored
    /// unless `canReorderTasks`: under any other sort the visible order is not
    /// the position order the drop indices describe.
    func moveTask(
        _ task: TaskItem,
        toParent newParentID: String?,
        after previousTaskID: String?,
        in pane: TaskListPane? = nil
    ) async {
        guard !isDisconnecting else { return }
        let task = withCurrentTaskIDs(task)
        let newParentID = newParentID.map(currentTaskID)
        let previousTaskID = previousTaskID.map(currentTaskID)
        // A pending Move burst goes first, so Google sees the moves in the
        // order they were made.
        enqueuePendingMoveBurst()
        let pane = pane ?? primaryPane
        guard canReorderTasks(in: pane) || canReorderWithinLists(in: pane),
              let listId = listID(ofTaskID: task.id, in: pane)
        else { return }
        // In a view only the task's own list is reordered.
        let tasks = pane.selectedViewID == nil ? pane.tasks : self.tasks(in: listId)
        if pane.selectedViewID != nil {
            let ids = Set(tasks.map(\.id))
            guard [newParentID, previousTaskID].compactMap(\.self).allSatisfy(ids.contains) else { return }
        }
        guard let reordered = tasksReorderedAfterMove(
                tasks,
                movedTaskID: task.id,
                newParentID: newParentID,
                previousTaskID: previousTaskID
              )
        else {
            return
        }

        // Skip drops that leave the task exactly where it was.
        let currentParentID = tasks.first(where: { $0.id == task.id })?.parent
        if currentParentID == newParentID {
            let siblingIDs = { (source: [TaskItem]) in
                tasksSortedByGooglePosition(source.filter { $0.parent == newParentID }).map(\.id)
            }
            if siblingIDs(tasks) == siblingIDs(reordered) { return }
        }

        // Remember where the task came from so a failure can undo just the move.
        let originalSiblings = tasksSortedByGooglePosition(tasks.filter { $0.parent == currentParentID })
        let originalIndex = originalSiblings.firstIndex { $0.id == task.id }
        let originalPreviousTaskID = originalIndex.flatMap { index in
            index > 0 ? originalSiblings[index - 1].id : nil
        }

        commitTaskChange(to: listId) { tasks in
            tasks = reordered
        }

        enqueueMove(TaskMove(
            taskID: task.id,
            listID: listId,
            original: TaskMoveDestination(parentID: currentParentID, previousTaskID: originalPreviousTaskID),
            destination: TaskMoveDestination(parentID: newParentID, previousTaskID: previousTaskID)
        ))
        await moveSender?.value
    }

    // MARK: - Move commands

    /// How long a burst of Move commands waits after the last press before
    /// its one `tasks.move` is sent. Tests shorten or lengthen it.
    @ObservationIgnored var moveCommandSyncDelay: Duration = .milliseconds(500)

    /// A move already shown on screen that Google has not confirmed: where the
    /// task was before it (for rollback) and where it goes.
    private final class TaskMove {
        let taskID: String
        let listID: String
        var original: TaskMoveDestination
        var destination: TaskMoveDestination
        /// When it was handed over for sending, among the direct requests.
        var requestOrder = 0

        init(taskID: String, listID: String, original: TaskMoveDestination, destination: TaskMoveDestination) {
            self.taskID = taskID
            self.listID = listID
            self.original = original
            self.destination = destination
        }
    }

    /// The burst of Move commands still taking presses, and the timer that
    /// ends it.
    @ObservationIgnored private var pendingMoveBurst: TaskMove?
    @ObservationIgnored private var pendingMoveTimer: Task<Void, Never>?

    /// Moves handed over for sending, oldest first. The first one's request is
    /// in flight; the others wait for it.
    @ObservationIgnored private var queuedMoves: [TaskMove] = []

    /// Sends `queuedMoves` one at a time; nil when there are none.
    @ObservationIgnored private var moveSender: Task<Void, Never>?

    /// Applies a Move command (menu or keyboard) to `task` in `pane` (the
    /// primary when nil). The list changes at once; Google gets one
    /// `tasks.move` per burst, `moveCommandSyncDelay` after the last press on
    /// the same task, with where the task ended up. A press on another task,
    /// a drag, a completion, or a refresh ends the burst early. Never waits for a request:
    /// moves are sent in order behind the screen (`enqueueMove(_:)`). Ignored unless
    /// `canReorderTasks(in:)` and the command applies
    /// (`taskMoveDestination(for:taskID:in:rootsReversed:)`).
    func moveTask(_ task: TaskItem, by command: TaskMoveCommand, in pane: TaskListPane? = nil) async {
        guard !isDisconnecting else { return }
        let task = withCurrentTaskIDs(task)
        let pane = pane ?? primaryPane
        guard canReorderTasks(in: pane), let listId = pane.selectedListId else { return }

        if let burst = pendingMoveBurst, burst.taskID != task.id || burst.listID != listId {
            enqueuePendingMoveBurst()
        }

        let tasks = pane.tasks
        guard let destination = taskMoveDestination(
                for: command,
                taskID: task.id,
                in: tasks,
                rootsReversed: pane.isSortReversed
              ),
              let original = taskCurrentPlacement(of: task.id, in: tasks),
              let reordered = tasksReorderedAfterMove(
                tasks,
                movedTaskID: task.id,
                newParentID: destination.parentID,
                previousTaskID: destination.previousTaskID
              )
        else {
            return
        }

        if let burst = pendingMoveBurst {
            burst.destination = destination
        } else {
            pendingMoveBurst = TaskMove(
                taskID: task.id,
                listID: listId,
                original: original,
                destination: destination
            )
        }
        commitTaskChange(to: listId) { tasks in
            tasks = reordered
        }

        pendingMoveTimer?.cancel()
        let delay = moveCommandSyncDelay
        pendingMoveTimer = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.enqueuePendingMoveBurst()
        }
    }

    /// Ends the pending Move burst now, if there is one, and waits until
    /// Google has answered every move, including any made during the wait. A
    /// fetch started right after it returns cannot bring back an older order.
    func flushPendingMoves() async {
        enqueuePendingMoveBurst()
        while let moveSender {
            await moveSender.value
            enqueuePendingMoveBurst()
        }
    }

    /// Ends the pending Move burst: one move to the task's current place, or
    /// nothing when it is back where the burst started or gone.
    private func enqueuePendingMoveBurst() {
        guard let burst = pendingMoveBurst else { return }
        pendingMoveBurst = nil
        pendingMoveTimer?.cancel()
        pendingMoveTimer = nil
        guard let current = taskCurrentPlacement(of: burst.taskID, in: tasks(in: burst.listID)),
              current != burst.original
        else {
            return
        }
        burst.destination = current
        enqueueMove(burst)
    }

    /// Sends `move`, which is already on screen, once every earlier move has
    /// been answered: overlapping requests could reach Google out of order.
    /// A move still waiting is replaced by a newer one of the same task.
    private func enqueueMove(_ move: TaskMove) {
        // Offline, or edits already wait: the move joins the offline queue
        // behind them, so Google gets everything in the order it was made.
        if shouldQueueEdit(to: move.listID) {
            if let kind = pendingMoveEdit(for: move) {
                queueEdit(kind)
            }
            return
        }
        if queuedMoves.count > 1, let last = queuedMoves.last,
           last.taskID == move.taskID, last.listID == move.listID {
            last.destination = move.destination
            return
        }
        move.requestOrder = nextRequestOrder()
        queuedMoves.append(move)
        guard moveSender == nil else { return }
        // Its own task, so nothing that is cancelled (the burst's timer)
        // takes the request with it.
        moveSender = Task { await sendQueuedMoves() }
    }

    private func sendQueuedMoves() async {
        let generation = sessionGeneration
        while let move = queuedMoves.first {
            var failure: (any Error)?
            // Deleted or moved to another list while it waited: nothing to send.
            if tasks(in: move.listID).contains(where: { $0.id == move.taskID }) {
                do {
                    // The optimistic order already matches the server outcome;
                    // exact server positions reconcile on the next refresh.
                    let moved = try await api.moveTask(
                        listId: move.listID,
                        taskId: move.taskID,
                        parentId: move.destination.parentID,
                        previousTaskId: move.destination.previousTaskID
                    )
                    if queuedMoves.first === move {
                        adoptStamp(ofMoved: moved, in: move.listID)
                    }
                } catch {
                    failure = error
                }
                // Signing out emptied the queue; what is in it now, if
                // anything, belongs to a newer session and its own sender.
                guard queuedMoves.first === move else {
                    // Or its account has to sign in again, and took its moves
                    // along: the others' are still to be sent.
                    if generation == sessionGeneration { continue }
                    return
                }
                if let failure, canQueue(after: failure) {
                    // Google could not be reached: keep this move and the
                    // ones behind it for the replay instead of undoing them.
                    markRequestFailedOffline()
                    queueUnsentMovesOffline()
                    break
                }
                if let failure, Self.endsSession(failure) {
                    // Kept with the moves behind it for the next sign-in.
                    handleError(failure)
                    if generation == sessionGeneration, queuedMoves.first !== move { continue }
                    if queuedMoves.first === move {
                        // The access is being revoked, which signs out on its
                        // own: these can't be sent any more, and whoever
                        // waits for them must not wait forever.
                        queuedMoves = []
                        moveSender = nil
                    }
                    return
                }
            }
            queuedMoves.removeFirst()
            if let failure {
                undoFailedMove(move, error: failure)
            }
        }
        moveSender = nil
    }

    /// Takes `failed` out of the order on screen, keeping the moves made after
    /// it: they are undone newest first, then made again from where Google has
    /// the tasks, which also corrects their `original`. Changes other than
    /// moves survive. When a later move of the same task is still to be sent,
    /// the task stays put and no error shows: that move carries its place.
    private func undoFailedMove(_ failed: TaskMove, error: any Error) {
        let laterMoves = (queuedMoves + [pendingMoveBurst].compactMap { $0 }).filter { $0.listID == failed.listID }
        commitTaskChange(to: failed.listID) { tasks in
            func place(_ taskID: String, at destination: TaskMoveDestination) {
                tasks = tasksReorderedAfterMove(
                    tasks,
                    movedTaskID: taskID,
                    newParentID: destination.parentID,
                    previousTaskID: destination.previousTaskID
                ) ?? tasks
            }
            for move in laterMoves.reversed() {
                place(move.taskID, at: move.original)
            }
            // Only while the task still sits under the parent this move gave it.
            if tasks.first(where: { $0.id == failed.taskID })?.parent == failed.destination.parentID {
                place(failed.taskID, at: failed.original)
            }
            for move in laterMoves {
                move.original = taskCurrentPlacement(of: move.taskID, in: tasks) ?? move.original
                place(move.taskID, at: move.destination)
            }
        }
        if !laterMoves.contains(where: { $0.taskID == failed.taskID }) {
            // Signing out now would hide that this move was not saved.
            pendingSignOut = nil
            handleError(error)
        }
    }

    /// Keeps the `updated` stamp Google gave a task it just moved, so the
    /// next offline edit of it is checked against Google's current copy, not
    /// one that only looks changed elsewhere. Only while the local copy has
    /// the same fields: otherwise the stamp may cover a change this device
    /// has not seen, which the conflict check must still catch.
    private func adoptStamp(ofMoved moved: TaskItem, in listID: String) {
        guard let local = tasks(in: listID).first(where: { $0.id == moved.id }),
              local.updated != moved.updated,
              PendingEditQueue.hasSameFields(local, moved)
        else { return }
        commitTaskChange(to: listID) { tasks in
            if let index = tasks.firstIndex(where: { $0.id == moved.id }) {
                tasks[index] = tasks[index].with(updated: .some(moved.updated))
            }
        }
    }

    /// The offline-queue form of a move already shown on screen; nil when
    /// the task is gone. The snapshot is the task as Google last sent it,
    /// still under the parent it had before the move, for the replay's
    /// conflict check.
    private func pendingMoveEdit(for move: TaskMove) -> PendingEdit.Kind? {
        guard let task = tasks(in: move.listID).first(where: { $0.id == move.taskID }) else { return nil }
        return .move(
            listID: move.listID,
            task: task.with(parent: .some(move.original.parentID)),
            parentID: move.destination.parentID,
            previousID: move.destination.previousTaskID,
            destinationListID: nil
        )
    }

    /// Hands the move that just failed with a network error, and every move
    /// waiting behind it, to the offline queue in order, ahead of any edit
    /// queued meanwhile. Only the first was sent.
    /// Also called when the session ends, to keep them for the next sign-in.
    private func queueUnsentMovesOffline() {
        let moves = queuedMoves
        queuedMoves = []
        for (index, move) in moves.enumerated() {
            guard let kind = pendingMoveEdit(for: move) else { continue }
            queueEdit(kind, failedRequest: move.requestOrder, attempted: index == 0)
        }
    }

    /// Whether `listID` has a move Google has not confirmed, so a fetch now
    /// could return the order before it.
    private func hasUnconfirmedMove(in listID: String) -> Bool {
        pendingMoveBurst?.listID == listID || queuedMoves.contains { $0.listID == listID }
    }

    /// Drops every move not sent yet and ignores the answer to the one in
    /// flight (sign-out).
    private func discardPendingMoves() {
        pendingMoveTimer?.cancel()
        pendingMoveTimer = nil
        pendingMoveBurst = nil
        queuedMoves = []
        moveSender = nil
    }

    /// Moves a top-level task together with its subtasks from the list `pane`
    /// shows (the primary's when nil) to `destinationListID`, where it lands
    /// first among the root tasks. Optimistic: both lists change immediately
    /// (every visible pane showing either list, plus the caches) and the move
    /// is undone with `errorMessage` set if the API call fails. Subtasks are
    /// never moved on their own, since that would leave their parent behind.
    func moveTask(_ task: TaskItem, toList destinationListID: String, from pane: TaskListPane? = nil) async {
        guard !isDisconnecting else { return }
        let task = withCurrentTaskIDs(task)
        let pane = pane ?? primaryPane
        guard let sourceListID = listID(ofTaskID: task.id, in: pane) else { return }
        let tasks = pane.selectedViewID == nil ? pane.tasks : self.tasks(in: sourceListID)
        guard destinationListID != sourceListID,
              let liveTask = tasks.first(where: { $0.id == task.id }),
              liveTask.parent == nil,
              // Google can't move a task to another account.
              isSameAccount(accountID(ofList: sourceListID), accountID(ofList: destinationListID)),
              !settingsSync.isSettingsList(destinationListID)
        else { return }

        let move = showMove(of: liveTask, from: sourceListID, to: destinationListID, in: tasks)
        let movedIDs = move.taskIDs
        let queuedMove = move.edit
        if shouldQueueEdit(to: sourceListID, changing: movedIDs) || shouldQueueEdit(to: destinationListID) {
            queueEdit(queuedMove)
            await moveReminders(ofTaskIDs: movedIDs, from: sourceListID, to: destinationListID)
            return
        }

        let request = nextRequestOrder()
        do {
            // The returned position is not comparable with the cached sibling
            // positions (same reason as `addSubtask`); the next refresh reconciles.
            let moved = try await sendDirectly(
                request,
                changing: movedIDs,
                movingBetween: [sourceListID, destinationListID],
                edits: [queuedMove]
            ) {
                try await api.moveTask(
                    listId: sourceListID,
                    taskId: task.id,
                    parentId: nil,
                    previousTaskId: nil,
                    destinationListId: destinationListID
                )
            }
            guard isSignedIn else { return }
            // A load of either list that started before Google had made the
            // move still has the task where it was.
            for listID in [sourceListID, destinationListID] {
                taskChangeCounts[listID, default: 0] += 1
            }
            adoptStamp(ofMoved: moved, in: destinationListID)
            await moveReminders(ofTaskIDs: movedIDs, from: sourceListID, to: destinationListID)
        } catch {
            guard isSignedIn, !(error is SessionEndedError) else { return }
            if Self.endsSession(error) {
                handleUnsavedEdit(error, [queuedMove], request: request)
                return
            }
            if canQueue(after: error) {
                markRequestFailedOffline()
                queueEdit(queuedMove, failedRequest: request)
                await moveReminders(ofTaskIDs: movedIDs, from: sourceListID, to: destinationListID)
                return
            }
            // Roll back against the current state so edits committed during
            // the request survive.
            commitTaskChange(to: destinationListID) { tasks in
                tasks.removeAll { movedIDs.contains($0.id) }
            }
            commitTaskChange(to: sourceListID) { tasks in
                tasks.removeAll { movedIDs.contains($0.id) }
                tasks.insert(contentsOf: move.tasks, at: min(move.originalIndex, tasks.endIndex))
            }
            handleUnsavedEdit(error, [queuedMove], request: request)
        }
    }

    /// A move to another list, as shown on screen, and what undoing it takes.
    private struct ShownListMove {
        let taskIDs: [String]
        let tasks: [TaskItem]
        let originalIndex: Int
        let edit: PendingEdit.Kind
    }

    /// Moves `task` and its subtasks on screen, from `tasks` (the source
    /// list's) to the top of the destination, without telling Google.
    private func showMove(
        of task: TaskItem,
        from sourceListID: String,
        to destinationListID: String,
        in tasks: [TaskItem]
    ) -> ShownListMove {
        // Snapshot the tree (array order preserved) so a failure can put it
        // back exactly where it was; source positions are never rewritten.
        let movedIDs = taskIDsIncludingDescendants(of: task.id, in: tasks)
        let movedTasks = tasks.filter { movedIDs.contains($0.id) }
        let originalIndex = tasks.firstIndex { $0.id == task.id } ?? 0
        // A destination that was never fetched gets a cache holding only the
        // moved tree; mark it so no reminder sync treats that as the list.
        // The mark outlives a rollback on purpose (the entry stays, empty).
        if taskCacheByListID[destinationListID] == nil {
            partiallyCachedListIDs.insert(destinationListID)
        }
        commitTaskChange(to: sourceListID) { tasks in
            tasks.removeAll { movedIDs.contains($0.id) }
        }
        commitTaskChange(to: destinationListID) { tasks in
            tasks = tasksInsertingMovedTaskTree(movedTasks, rootTaskID: task.id, into: tasks)
        }
        return ShownListMove(
            taskIDs: movedIDs,
            tasks: movedTasks,
            originalIndex: originalIndex,
            edit: .move(
                listID: sourceListID,
                task: task,
                parentID: nil,
                previousID: nil,
                destinationListID: destinationListID
            )
        )
    }

    // MARK: - Several tasks at once

    // These show the whole change at once and send it through the edit queue,
    // online too: Google gets one request at a time, in order, and switching
    // lists or quitting meanwhile loses nothing. Demo mode has no queue, so
    // there each task goes through the single-task method.

    /// The current tasks among `tasks` by the list each is in, keeping their
    /// order: a view can show several lists.
    private func currentTasksByList(_ tasks: [TaskItem], in pane: TaskListPane) -> [(listID: String, tasks: [TaskItem])] {
        var result: [(listID: String, tasks: [TaskItem])] = []
        for task in tasks {
            let id = currentTaskID(task.id)
            guard let listID = listID(ofTaskID: id, in: pane),
                  let live = siblingTasks(ofTaskID: id, in: pane).first(where: { $0.id == id })
            else { continue }
            if let index = result.firstIndex(where: { $0.listID == listID }) {
                result[index].tasks.append(live)
            } else {
                result.append((listID, [live]))
            }
        }
        return result
    }

    /// The lists all the top-level tasks among `tasks` can move to: none when
    /// they are from different accounts.
    func moveDestinationLists(for tasks: [TaskItem], in pane: TaskListPane) -> [TaskList] {
        let sourceIDs = Set(tasks.filter { $0.parent == nil }.compactMap { listID(ofTaskID: $0.id, in: pane) })
        guard !sourceIDs.isEmpty else { return [] }
        return ordinaryLists.filter { list in
            sourceIDs != [list.id] && sourceIDs.allSatisfy { isSameAccount(accountID(ofList: $0), list.accountID) }
        }
    }

    /// Marks `tasks` done or not done, leaving those that already are.
    /// Completing a parent completes its open subtasks, as `toggleTask` does.
    func setTasksCompleted(_ isCompleted: Bool, _ tasks: [TaskItem], in pane: TaskListPane? = nil) async {
        let pane = pane ?? primaryPane
        guard !isDisconnecting else { return }
        if isDemoMode {
            for task in tasks {
                // Its parent may have completed it by now.
                await setTask(task, completed: isCompleted, in: pane)
            }
            return
        }
        // Its place is counted among the open tasks, which this changes.
        enqueuePendingMoveBurst()
        let modifiedAt = Date()
        for (listID, selected) in currentTasksByList(tasks, in: pane) {
            let listTasks = pane.selectedViewID == nil ? pane.tasks : self.tasks(in: listID)
            var changedIDs: [String] = []
            for task in selected where task.isCompleted != isCompleted {
                let subtaskIDs = isCompleted
                    ? tasksSortedByGooglePosition(listTasks.filter { $0.parent == task.id && !$0.isCompleted }).map(\.id)
                    : []
                for changedID in [task.id] + subtaskIDs where !changedIDs.contains(changedID) {
                    changedIDs.append(changedID)
                }
                countForSupportCard(isCompleted: isCompleted)
            }
            let changes = changedIDs.compactMap { id -> (before: TaskItem, after: TaskItem)? in
                guard let before = listTasks.first(where: { $0.id == id }) else { return nil }
                var after = before.stampedAsModified(at: modifiedAt)
                after.isCompleted = isCompleted
                return (before, after)
            }
            guard !changes.isEmpty else { continue }
            commitTaskChange(to: listID) { tasks in
                for change in changes {
                    if let index = tasks.firstIndex(where: { $0.id == change.after.id }) {
                        tasks[index] = change.after
                    }
                }
            }
            for change in changes {
                queueEdit(.update(listID: listID, before: change.before, after: change.after))
            }
        }
        await syncDueDateNotificationsIfNeeded()
    }

    /// Deletes `tasks` and their subtasks.
    func deleteTasks(_ tasks: [TaskItem], in pane: TaskListPane? = nil) async {
        let pane = pane ?? primaryPane
        guard !isDisconnecting else { return }
        // Their lists first: the pane can show another meanwhile.
        for (listID, tasks) in currentTasksByList(tasks, in: pane) {
            let selectedIDs = Set(tasks.map(\.id))
            for task in tasks {
                // A subtask goes with its parent.
                if let parent = task.parent, selectedIDs.contains(parent) { continue }
                if isDemoMode {
                    await deleteTask(task, in: pane)
                } else if self.tasks(in: listID).contains(where: { $0.id == task.id }) {
                    await deleteTaskOffline(task, in: listID)
                }
            }
        }
    }

    /// Moves the top-level tasks among `tasks`, with their subtasks, to the
    /// top of another list, in the order given. A subtask can't leave its
    /// parent, so one selected on its own stays, as does a task of another
    /// account or one that is in the list already.
    func moveTasks(_ tasks: [TaskItem], toList destinationListID: String, from pane: TaskListPane? = nil) async {
        let pane = pane ?? primaryPane
        guard !isDisconnecting else { return }
        var movedIDs: [String: [String]] = [:]
        // Each lands first, so the last one goes first.
        for task in tasks.reversed() {
            guard let (sourceListID, found) = currentTasksByList([task], in: pane).first,
                  let live = found.first, live.parent == nil, sourceListID != destinationListID,
                  // Google can't move a task to another account.
                  isSameAccount(accountID(ofList: sourceListID), accountID(ofList: destinationListID))
            else { continue }
            if isDemoMode {
                await moveTask(live, toList: destinationListID, from: pane)
                continue
            }
            let move = showMove(
                of: live, from: sourceListID, to: destinationListID,
                in: siblingTasks(ofTaskID: live.id, in: pane)
            )
            queueEdit(move.edit)
            movedIDs[sourceListID, default: []] += move.taskIDs
        }
        for (sourceListID, taskIDs) in movedIDs {
            await moveReminders(ofTaskIDs: taskIDs, from: sourceListID, to: destinationListID)
        }
    }

    /// Takes the reminders of tasks moved to another list along.
    private func moveReminders(ofTaskIDs taskIDs: [String], from sourceListID: String, to destinationListID: String) async {
        let dueDateNotificationService = dueDateNotificationService
        await enqueueNotificationWork {
            await dueDateNotificationService.removeNotifications(forTaskIDs: taskIDs, inListID: sourceListID)
        }.value
        await syncDueDateNotificationsIfNeeded()
        // Re-syncs the destination's reminders, unless its cache is still
        // only the moved trees (`partiallyCachedListIDs`, checked inside):
        // syncing a partial cache would wipe that list's other reminders,
        // so the next full load of the list schedules them instead.
        await enqueueNotificationWork { [weak self] in
            await self?.performDueDateNotificationSync(forListID: destinationListID)
        }.value
    }

    /// Switches `pane` (the primary when nil) to `listId`: shows the cached
    /// tasks right away, then refreshes that list for every pane showing it.
    func selectList(_ listId: String, in pane: TaskListPane? = nil) async {
        let pane = pane ?? primaryPane
        selectListWithoutRefresh(listId, in: pane)
        await refreshTasks(in: pane)
    }

    /// Shows `listId` at once, with its tasks as last loaded.
    func selectListWithoutRefresh(_ listId: String, in pane: TaskListPane) {
        setSelectedList(listId, in: pane)
        showCachedTasks(of: listId, in: pane)
    }

    private func handleError(_ error: Error) {
        if let signInError = error as? AccountSignInError {
            endSession(after: signInError)
            return
        }
        if let apiError = error as? APIError {
            switch apiError {
            case .unauthorized:
                errorMessage = "Session expired. Please sign in again."
                forceSignOut()
            case .insufficientScope:
                forceSignOut()
                errorMessage = GoogleAuthError.missingTasksPermission.localizedDescription
            case .networkError(let underlying):
                // Later edits queue at once instead of waiting on a request
                // that will fail too; a successful load clears this.
                if isSignedIn, !isDemoMode {
                    lastRequestFailedOffline = true
                }
                // Saved tasks are on screen while the lists are the saved
                // copy, or the lists were fetched but this list's tasks not.
                let showsSavedTasks = savedTasksDate != nil
                    || shownListIDs(in: primaryPane).contains { savedOnlyListIDs.contains($0) }
                // The time of the list on screen: a list not fetched
                // since an earlier launch is older than the rest. A view is as
                // old as its oldest list.
                let shownListSavedAt = shownListIDs(in: primaryPane).compactMap { taskSavedAtByListID[$0] }.min()
                let message: String
                if showsSavedTasks, let savedAt = shownListSavedAt ?? savedTasksDate {
                    message = Self.offlineMessage(savedAt: savedAt, now: currentDate())
                    shownOfflineMessage = message
                } else {
                    message = "Network error: \(underlying.localizedDescription)"
                }
                shownConnectionError = message
                errorMessage = message
            case .serverError(let code, let message):
                errorMessage = "Server error \(code): \(message ?? "Unknown")"
            case .decodingError:
                errorMessage = "Failed to parse server response."
            }
        } else {
            errorMessage = error.localizedDescription
        }
    }

    /// Chains notification-service work in FIFO enqueue order. The service is
    /// internally serial too, but chaining here makes the enqueue order (and
    /// therefore the final notification state) deterministic when a sign-out
    /// or preference flip races an in-flight sync. Operations should re-check
    /// state when they execute, not when they are enqueued.
    @discardableResult
    private func enqueueNotificationWork(
        _ operation: @escaping @MainActor () async -> Void
    ) -> Task<Void, Never> {
        let previousWork = notificationWorkTask
        let nextWork = Task {
            await previousWork?.value
            await operation()
        }
        notificationWorkTask = nextWork
        return nextWork
    }

    private func syncDueDateNotificationsIfNeeded() async {
        await enqueueNotificationWork { [weak self] in
            await self?.performDueDateNotificationSync()
        }.value
    }

    /// Guarded syncs against current state: one for `listID` when given,
    /// otherwise one per loaded list, or per distinct list the visible panes
    /// show without `remindsAboutEveryList`. Only call from
    /// the notification work chain so it cannot interleave with a sign-out's
    /// removeAll or a preference flip's removal. The service caps pending
    /// requests globally, so syncing two lists is safe.
    private func performDueDateNotificationSync(forListID listID: String? = nil) async {
        // Demo tasks are sample data, so they never schedule real reminders.
        guard isSignedIn, !isDemoMode, dueDateNotificationsEnabled else { return }
        var targetListIDs: [String] = []
        if let listID {
            targetListIDs = [listID]
        } else if remindsAboutEveryList {
            targetListIDs = ordinaryLists.map(\.id).filter { listID in
                taskCacheByListID[listID] != nil && (isUpToDate(listID) || isOnScreen(listID))
            }
        } else {
            for pane in visiblePanes {
                for id in shownListIDs(in: pane) where !targetListIDs.contains(id) {
                    // A view's list that was never fetched has no tasks to
                    // go by, only reminders to lose. An old copy waits too.
                    if pane.selectedViewID != nil, taskCacheByListID[id] == nil || !isUpToDate(id) { continue }
                    targetListIDs.append(id)
                }
            }
        }
        for targetListID in targetListIDs {
            // A cache seeded only by moves, or a pane's empty placeholder for
            // a list whose first fetch has not landed, is not the list;
            // syncing it would drop every other pending reminder of that list
            // until it is next loaded.
            guard isSignedIn, !isDemoMode, dueDateNotificationsEnabled,
                  !partiallyCachedListIDs.contains(targetListID),
                  !settingsSync.isSettingsList(targetListID),
                  let list = taskLists.first(where: { $0.id == targetListID })
            else { continue }
            // The account is named only where there are several.
            let accountName = hasSeveralAccounts
                ? accounts.first { $0.id == list.accountID }?.displayName
                : nil
            await dueDateNotificationService.syncNotifications(
                for: tasks(in: targetListID), in: list, accountName: accountName
            )
        }
    }

    /// A list or task created offline got Google's ID.
    private func replaceIDInReminders(_ temporaryID: String, with id: String) {
        let dueDateNotificationService = dueDateNotificationService
        enqueueNotificationWork {
            await dueDateNotificationService.replaceID(temporaryID, with: id)
        }
    }

    /// Whether a list's tasks came from Google, in this session and since the
    /// connection last returned. An older copy may have tasks that were
    /// finished elsewhere, so it gives no new reminders: the sweep syncs the
    /// list once it is fetched.
    private func isUpToDate(_ listID: String) -> Bool {
        !savedOnlyListIDs.contains(listID) && !staleListIDs.contains(listID)
    }

    /// By itself: a list that only a view shows waits for its fetch too.
    private func isOnScreen(_ listID: String) -> Bool {
        visiblePanes.contains { $0.selectedListId == listID }
    }

    /// Lists deleted elsewhere are never synced again, so their reminders
    /// would still come.
    private func removeReminders(ofListsGoneFrom previousLists: [TaskList]) {
        guard remindsAboutEveryList else { return }
        let goneIDs = Set(previousLists.map(\.id)).subtracting(taskLists.map(\.id))
        guard !goneIDs.isEmpty else { return }
        let dueDateNotificationService = dueDateNotificationService
        enqueueNotificationWork {
            for listID in goneIDs {
                await dueDateNotificationService.removeNotifications(forListID: listID)
            }
        }
    }

    /// Read-only view of the per-list cache; a visible pane's list entry
    /// mirrors that pane's `tasks`. Nil when the list has never been loaded or
    /// written.
    func cachedTasks(forListID listID: String) -> [TaskItem]? {
        taskCacheByListID[listID]
    }

    /// Applies a committed local change to the list captured before a
    /// request's await: every visible pane showing that list gets the result
    /// (so two panes on one list stay identical), and so does that list's
    /// cache; a list switch during the request therefore cannot leak the
    /// change into the wrong list. A hidden secondary pane is deliberately not
    /// a target; it is re-seeded from the cache when shown again. Counts as a
    /// change to the list, so its in-flight loads discard stale snapshots.
    private func commitTaskChange(to listId: String, _ apply: (inout [TaskItem]) -> Void) {
        taskChangeCounts[listId, default: 0] += 1
        let showingPanes = visiblePanes.filter { $0.selectedListId == listId }
        var updatedTasks = showingPanes.first?.tasks ?? taskCacheByListID[listId] ?? []
        apply(&updatedTasks)
        for pane in showingPanes {
            pane.tasks = updatedTasks
        }
        taskCacheByListID[listId] = updatedTasks
        publishListToWidget(listId, tasks: updatedTasks)
        scheduleTaskCacheSave()
        settingsSync.listEdited(listId)
    }

    /// Puts Google's answer to a save in place of the task on screen, except
    /// for its place in the list. A save never moves a task, so the answer
    /// only repeats where Google has it, which is the old place while a move
    /// is still to be sent or confirmed. Taking it would undo the move on
    /// screen, or make a pending one of a neighbour go somewhere else.
    /// Changes queued since the save was sent stay on screen, on top of it.
    private func commitSavedTask(_ saved: TaskItem, to listId: String) {
        if rebaseQueuedUpdates(onto: saved, in: listId) { return }
        commitTaskChange(to: listId) { tasks in
            guard let index = tasks.firstIndex(where: { $0.id == saved.id }) else { return }
            var updated = saved
            updated.parent = tasks[index].parent
            updated.position = tasks[index].position
            tasks[index] = updated
        }
    }

    /// Restores the pre-toggle completion status for one task, but only while
    /// the live value still carries the optimistic status, so concurrent
    /// edits committed during the failed request are not clobbered.
    private func revertOptimisticCompletion(
        from optimistic: TaskItem,
        to original: TaskItem,
        in tasks: inout [TaskItem]
    ) {
        guard let index = tasks.firstIndex(where: { $0.id == original.id }),
              tasks[index].status == optimistic.status
        else { return }
        tasks[index].status = original.status
        // The optimistic `updated` stamp goes too, unless something newer
        // replaced it meanwhile.
        if tasks[index].updated == optimistic.updated {
            tasks[index] = tasks[index].withUpdated(original.updated)
        }
    }

    /// Identifies one in-flight task load for one pane: the pane and list it
    /// was started for, the pane's load request it belongs to, and the
    /// task-state generation it saw. Main-actor only (it holds a pane).
    private struct TaskLoadToken {
        let pane: TaskListPane
        let listID: String
        let requestID: Int
        let generation: TaskGeneration
    }

    private func beginTaskLoad(for listId: String, in pane: TaskListPane) -> TaskLoadToken {
        pane.taskLoadRequestID += 1
        pane.isLoading = true
        isLoading = true
        return TaskLoadToken(
            pane: pane,
            listID: listId,
            requestID: pane.taskLoadRequestID,
            generation: taskGeneration(of: listId)
        )
    }

    private func finishTaskLoad(_ token: TaskLoadToken) {
        // Only the newest load for the pane's visible list owns that pane's
        // loading indicator; a mutation bumping the generation must not leave
        // it on. The app-wide flag stays on while any pane still loads.
        guard token.pane.selectedListId == token.listID,
              token.pane.taskLoadRequestID == token.requestID
        else { return }
        token.pane.isLoading = false
        isLoading = primaryPane.isLoading || secondaryPane.isLoading
    }

    private func isCurrentTaskLoad(_ token: TaskLoadToken) -> Bool {
        token.pane.selectedListId == token.listID
            && token.pane.taskLoadRequestID == token.requestID
            && taskGeneration(of: token.listID) == token.generation
    }

    /// Stores a full server snapshot for `listId`, which also clears the
    /// partial mark left by a move into, or a pane pointed at, a list that
    /// had never been fetched. `requestStartedAt` is the wall-clock time the
    /// network request that produced `fetchedTasks` began — see
    /// `publishListToWidget(_:tasks:requestStartedAt:)`.
    private func cacheFetchedTasks(_ fetchedTasks: [TaskItem], for listId: String, requestStartedAt: Date) {
        taskCacheByListID[listId] = fetchedTasks
        taskSavedAtByListID[listId] = currentDate()
        partiallyCachedListIDs.remove(listId)
        // Fresh from Google: no longer only the saved copy.
        staleListIDs.remove(listId)
        savedOnlyListIDs.remove(listId)
        noteGoogleAnswered()
        publishListToWidget(listId, tasks: fetchedTasks, requestStartedAt: requestStartedAt)
        scheduleTaskCacheSave()
    }

    /// A fetch from Google succeeded, by any path (the lists, the Refresh
    /// button, a list switch, the widget-change refresh, the menu-bar count
    /// sweep): the app is back online, so later edits are sent instead of
    /// queued and the "Offline. Showing tasks saved at …" message goes.
    private func noteGoogleAnswered() {
        // Google answered, so later edits are sent instead of queued.
        lastRequestFailedOffline = false
        // Only the offline message: an unrelated error stays until dismissed.
        if let shownOfflineMessage, errorMessage == shownOfflineMessage {
            errorMessage = nil
        }
        shownOfflineMessage = nil
    }

    private func applyLoadedTasks(_ loadedTasks: [TaskItem], for token: TaskLoadToken) {
        guard isCurrentTaskLoad(token) else { return }
        token.pane.tasks = loadedTasks
        tasksUpdatedDate = currentDate()
    }

    // MARK: - Saved task cache

    /// Shows the saved lists and tasks at launch, before any network call.
    /// Skips a snapshot saved for a different account; restores nothing when
    /// the store is empty. Leaves `savedTasksDate` set so the launch bootstrap
    /// and the next popover presentation still load from Google. Called by
    /// `init`, and by `--testing-window --offline` after it marks its session
    /// signed in.
    func restoreSavedTasks() {
        guard !isDemoMode, let snapshot = taskCacheStore.load() else { return }
        var isOtherEmail = false
        if let savedEmail = snapshot.accountEmail,
           let currentEmail = googleAccountProfile?.email,
           savedEmail.caseInsensitiveCompare(currentEmail) != .orderedSame {
            isOtherEmail = true
        }
        // A list that names its account is shown while that one is signed in.
        // The saved email speaks for the others.
        let accountIDs = Set(accountSessions.filter { !$0.needsSignIn }.compactMap { $0.account?.id })
        var ownLists = snapshot.taskLists.filter { list in
            guard let accountID = list.accountID, !accountIDs.isEmpty else { return !isOtherEmail }
            return accountIDs.contains(accountID)
        }
        // Remembers each account's settings list, and leaves it out unless it
        // is shown here.
        let savedAccountIDs = ownLists.map(\.accountID).reduce(into: [String?]()) { if !$0.contains($1) { $0.append($1) } }
        ownLists = savedAccountIDs.flatMap { accountID in
            settingsSync.hidingSettingsLists(ownLists.filter { $0.accountID == accountID }, accountID: accountID)
        }
        if ownLists.isEmpty, isOtherEmail || !snapshot.taskLists.isEmpty {
            taskCacheStore.clear()
            return
        }
        let knownListIDs = Set(ownLists.map(\.id))
        taskLists = ownLists
        tagTaskLists()
        taskCacheByListID = snapshot.tasksByListID.filter { knownListIDs.contains($0.key) }
        taskSavedAtByListID = Dictionary(uniqueKeysWithValues: taskCacheByListID.keys.map { ($0, snapshot.savedAt(forList: $0)) })
        savedTasksDate = snapshot.savedAt
        savedOnlyListIDs = knownListIDs
        // Only the tasks moved into them are known: no reminder sync.
        partiallyCachedListIDs.formUnion(snapshot.partialListIDs ?? [])
        reconcilePaneSelections()
        for pane in visiblePanes {
            if let listId = pane.selectedListId {
                showCachedTasks(of: listId, in: pane)
            }
        }
        hasCompletedInitialTaskLoad = true
    }

    /// Saves the current lists and fully fetched tasks after a short
    /// debounce, so a burst of commits writes once. The write itself runs on
    /// the main actor, after re-checking the session, so it can never land
    /// after a sign-out's `clear()`.
    private func scheduleTaskCacheSave() {
        guard isSignedIn, !isDemoMode else { return }
        taskCacheSaveTask?.cancel()
        let delay = taskCacheSaveDelay
        taskCacheSaveTask = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled, let self else { return }
            self.saveTaskCacheNow()
        }
    }

    /// Awaits the save that is due, if any.
    func waitForTaskCacheSave() async {
        await taskCacheSaveTask?.value
    }

    private func saveTaskCacheNow() {
        taskCacheSaveTask = nil
        guard isSignedIn, !isDemoMode, !taskLists.isEmpty else { return }
        let knownListIDs = Set(taskLists.map(\.id))
        let fullyFetched = taskCacheByListID.filter { listID, _ in
            knownListIDs.contains(listID) && !partiallyCachedListIDs.contains(listID)
        }
        // Tasks moved into a list never fetched are gone from their old list,
        // so nothing else would show them after an offline relaunch.
        let movedInto = taskCacheByListID.filter { listID, tasks in
            knownListIDs.contains(listID) && partiallyCachedListIDs.contains(listID) && !tasks.isEmpty
        }
        let now = currentDate()
        taskCacheStore.save(TaskCacheSnapshot(
            accountEmail: googleAccountProfile?.email,
            // Saving queued edits onto the saved copy shown offline does not
            // make it any newer: it keeps the time Google last answered.
            savedAt: savedTasksDate ?? now,
            taskLists: taskLists,
            tasksByListID: fullyFetched.merging(movedInto) { fetched, _ in fetched },
            // A restored list that wasn't fetched again keeps its own time
            // rather than taking this save's.
            savedAtByListID: Dictionary(uniqueKeysWithValues: fullyFetched.keys.map { ($0, taskSavedAtByListID[$0] ?? now) }),
            partialListIDs: movedInto.isEmpty ? nil : Set(movedInto.keys)
        ))
    }

    /// The error strip text for a failed request while saved tasks are shown.
    static func offlineMessage(savedAt: Date, now: Date, calendar: Calendar = .current) -> String {
        let time = savedAt.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(savedAt, inSameDayAs: now) {
            return "Offline. Showing tasks saved at \(time)."
        }
        let day = savedAt.formatted(date: .abbreviated, time: .omitted)
        return "Offline. Showing tasks saved \(day), \(time)."
    }

    // MARK: - Offline edit queue

    /// Queues an edit already shown on screen, saves the queue, and sends it
    /// at once when Google looks reachable (edits made while earlier ones
    /// wait still go through the queue, so Google gets them in order).
    ///
    /// `failedRequest` is the order of the direct request for this edit that
    /// failed: direct requests only start while the queue is empty, so
    /// everything queued by then is newer, and the edit goes ahead of it.
    /// `attempted` says Google may have the edit already, and `knownIDs`, for
    /// a create, what Google had before that request (`PendingEdit.knownIDs`).
    private func queueEdit(
        _ kind: PendingEdit.Kind,
        failedRequest: Int? = nil,
        attempted: Bool? = nil,
        knownIDs: [String]? = nil,
        knownSubtasks: [TaskItem]? = nil,
        startsSync: Bool = true
    ) {
        let attempted = attempted ?? (failedRequest != nil)
        if let failedRequest {
            let edit = PendingEdit(kind: kind, sendAttempted: attempted, knownIDs: knownIDs.map(self.knownIDs))
            let index = pendingEdits.edits.prefix { (failedRequestOrders[$0.id] ?? .max) <= failedRequest }.count
            failedRequestOrders[edit.id] = failedRequest
            pendingEdits.insert(edit, at: index)
        } else {
            enqueueAfterOthers(kind, attempted: attempted, knownSubtasks: knownSubtasks)
        }
        savePendingEdits()
        // The edit is already on screen; save it with the tasks so an
        // offline relaunch shows it too. The queue is not re-applied at
        // launch, so it is never applied twice.
        scheduleTaskCacheSave()
        if startsSync, isNetworkPathSatisfied, !lastRequestFailedOffline {
            startPendingEditSync()
        }
        finishSignOutIfNothingWaits()
    }

    /// Queues edits whose direct request can't be repeated in this session,
    /// just before it ends: they are saved and sent once the same account
    /// signs in again. `attempted` says Google may have the first of them.
    private func queueForNextSignIn(
        _ edits: [PendingEdit.Kind],
        request: Int,
        attempted: Bool,
        knownIDs: [String]? = nil
    ) {
        guard isSignedIn, !isDemoMode, !isDisconnecting else { return }
        for (index, kind) in edits.enumerated() {
            let isAttempted = attempted && index == 0
            queueEdit(
                kind,
                failedRequest: request,
                attempted: isAttempted,
                knownIDs: isAttempted ? knownIDs : nil,
                startsSync: false
            )
        }
    }

    /// Google refused a direct request. When that ends the session, `edits`
    /// (what the request, and those that were to follow it, change) wait for
    /// the next sign-in; otherwise they are given up, and a sign-out waiting
    /// for them is called off, since it would hide the error.
    private func handleUnsavedEdit(_ error: Error, _ edits: [PendingEdit.Kind], request: Int) {
        if Self.endsSession(error) {
            queueForNextSignIn(edits, request: request, attempted: false)
        } else {
            pendingSignOut = nil
        }
        handleError(error)
    }

    /// Adds an edit, already on screen, behind those in the queue.
    private func enqueueAfterOthers(
        _ kind: PendingEdit.Kind,
        attempted: Bool = false,
        knownSubtasks: [TaskItem]? = nil
    ) {
        let unchanged = pendingEdits.enqueue(
            kind,
            sending: pendingEditInFlightID,
            attempted: attempted,
            knownSubtasks: knownSubtasks
        )
        guard let unchanged, case let .update(listID, _, _) = kind else { return }
        // The changes cancelled out. The time this Mac stamped the task with
        // goes too, or the next edit would look as if it was made on a copy
        // Google never had.
        commitTaskChange(to: listID) { tasks in
            if let index = tasks.firstIndex(where: { $0.id == unchanged.id }) {
                tasks[index] = tasks[index].with(updated: .some(unchanged.updated))
            }
        }
    }

    // MARK: What Google had before a create

    /// Ids Google gave the tasks and lists this device created in this
    /// session: never the result of another create whose reply was lost.
    @ObservationIgnored private var idsCreatedHere: Set<String> = []

    private func noteCreatedHere(_ id: String) {
        idsCreatedHere.insert(id)
        pendingEdits.addKnownID(id)
    }

    /// `ids` plus those this device created since (`PendingEdit.knownIDs`).
    private func knownIDs(_ ids: [String]) -> [String] {
        Array(Set(ids).union(idsCreatedHere))
    }

    /// The tasks Google has in `listID`; nil when the list was never fetched.
    private func knownTaskIDs(in listID: String) -> [String]? {
        guard taskCacheByListID[listID] != nil, !partiallyCachedListIDs.contains(listID) else { return nil }
        return knownIDs(tasks(in: listID).map(\.id))
    }

    /// Whether a new task has to wait for the list's first fetch, which the
    /// replay does before sending it: only then can a lost reply be told from
    /// an older task with the same title.
    private func shouldQueueCreate(in listID: String) -> Bool {
        isSignedIn && !isDemoMode && partiallyCachedListIDs.contains(listID)
    }

    /// The task a create without a reply made, when a fetch has shown it
    /// since: that one is it, and nothing is left to send.
    private func taskShownWithoutReply(
        title: String,
        due: String? = nil,
        parentId: String?,
        in listID: String,
        knownIDs: [String]?
    ) -> TaskItem? {
        guard let knownIDs else { return nil }
        let known = Set(self.knownIDs(knownIDs))
        guard let arrived = tasks(in: listID).first(where: { task in
            !known.contains(task.id) && !PendingEditQueue.isTemporaryID(task.id)
                && task.title == title && task.parent == parentId
                && task.notes?.isEmpty != false && task.due?.prefix(10) == due?.prefix(10)
        }) else { return nil }
        noteCreatedHere(arrived.id)
        return arrived
    }

    // MARK: Requests sent directly

    /// What a request sent straight to Google changes: tasks, and the lists
    /// a task moves between. `edits` are the same as queued edits, with those
    /// that follow it, for when the session ends before the answer.
    private struct UnansweredRequest {
        let taskIDs: Set<String>
        let listIDs: Set<String>
        let edits: [PendingEdit.Kind]
        let knownIDs: [String]?
    }

    /// The answer to a direct request came after its session ended: whatever
    /// it says, it must not touch the state of the next one.
    private struct SessionEndedError: Error {}

    /// Each request sent straight to Google that has no answer yet, by the
    /// order they were made in. Later changes to the same tasks are queued
    /// (`shouldQueueEdit(to:changing:)`), and the replay waits for the
    /// answers.
    @ObservationIgnored private var unansweredRequests: [Int: UnansweredRequest] = [:]
    @ObservationIgnored private var unansweredRequestWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var lastRequestOrder = 0
    /// Queued edits whose direct request failed, with that request's order.
    @ObservationIgnored private var failedRequestOrders: [UUID: Int] = [:]

    private func nextRequestOrder() -> Int {
        lastRequestOrder += 1
        return lastRequestOrder
    }

    /// Runs one request that skips the offline queue, noting which tasks it
    /// changes until it is answered.
    private func sendDirectly<Answer: Sendable>(
        _ order: Int,
        changing taskIDs: [String] = [],
        movingBetween listIDs: [String] = [],
        edits: [PendingEdit.Kind],
        knownIDs: [String]? = nil,
        _ request: @MainActor () async throws -> Answer
    ) async throws -> Answer {
        let generation = sessionGeneration
        unansweredRequests[order] = UnansweredRequest(
            taskIDs: Set(taskIDs),
            listIDs: Set(listIDs),
            edits: edits,
            knownIDs: knownIDs
        )
        defer {
            unansweredRequests[order] = nil
            if unansweredRequests.isEmpty { resumeUnansweredRequestWaiters() }
        }
        // No longer once the session, or only this account's, has ended.
        func isAwaited() -> Bool {
            generation == sessionGeneration && unansweredRequests[order] != nil
        }
        do {
            let answer = try await request()
            guard isAwaited() else { throw SessionEndedError() }
            return answer
        } catch {
            throw isAwaited() ? error : SessionEndedError()
        }
    }

    private func hasUnansweredChange(in listID: String) -> Bool {
        unansweredRequests.values.contains { request in
            request.listIDs.contains(listID) || request.edits.contains { $0.listID == listID }
        }
    }

    private func waitForUnansweredRequests() async {
        while !unansweredRequests.isEmpty {
            await withCheckedContinuation { unansweredRequestWaiters.append($0) }
        }
    }

    private func resumeUnansweredRequestWaiters() {
        let waiters = unansweredRequestWaiters
        unansweredRequestWaiters = []
        waiters.forEach { $0.resume() }
    }

    /// Google's copy of a task is now `task` (a direct request was answered,
    /// or refused and undone): changes queued meanwhile start from it and
    /// stay on screen. False when there are none.
    @discardableResult
    private func rebaseQueuedUpdates(onto task: TaskItem, in listID: String) -> Bool {
        guard pendingEdits.edits.contains(where: { $0.updatesTask(task.id) }) else {
            if pendingEdits.edits.contains(where: { $0.taskID == task.id }) {
                // A delete or move queued meanwhile was made on this copy.
                pendingEdits.rebase(taskID: task.id, updated: task.updated)
                savePendingEdits()
            }
            return false
        }
        pendingEdits.rebaseUpdates(of: task.id, onto: task)
        pendingEdits.rebase(taskID: task.id, updated: task.updated)
        savePendingEdits()
        defer { finishSignOutIfNothingWaits() }
        let shown = pendingEdits.lastUpdate(of: task.id) ?? task
        commitTaskChange(to: listID) { tasks in
            if let index = tasks.firstIndex(where: { $0.id == task.id }) {
                tasks[index] = tasks[index].withFields(of: shown).with(updated: .some(task.updated))
            }
        }
        return true
    }

    /// Shows the fields `taskID` has once its queued updates are sent, in
    /// whichever list it is in now.
    private func showQueuedUpdates(of taskID: String) {
        guard let last = pendingEdits.lastUpdate(of: taskID) else { return }
        for listID in taskLists.map(\.id) where tasks(in: listID).contains(where: { $0.id == taskID }) {
            commitTaskChange(to: listID) { tasks in
                if let index = tasks.firstIndex(where: { $0.id == taskID }) {
                    tasks[index] = tasks[index].withFields(of: last)
                }
            }
        }
    }

    /// A request failed with a network error: show the app as offline until
    /// the path changes or a later request gets through. The strip shows the
    /// queue's own message, so the generic network error is cleared.
    private func markRequestFailedOffline() {
        lastRequestFailedOffline = true
        errorMessage = nil
    }

    private func networkPathChanged(isSatisfied: Bool) {
        isSystemPathSatisfied = isSatisfied
        let wasSatisfied = isNetworkPathSatisfied
        isNetworkPathSatisfied = isSatisfied && !isPathForcedDown
        guard isNetworkPathSatisfied else { return }
        if !wasSatisfied { staleListIDs.formUnion(taskCacheByListID.keys) }
        // A new path is worth a try even if the last request failed.
        lastRequestFailedOffline = false
        startPendingEditSync()
        settingsSync.syncSoon()
        if isSignedIn, !keptEdits.isEmpty, pendingEdits.isEmpty {
            // Edits whose account is not confirmed yet: the lists tell.
            Task { [weak self] in await self?.loadTaskLists() }
        }
    }

    private func savePendingEdits() {
        guard isSignedIn, !isDemoMode else { return }
        noteAccountsOfEdits()
        let settled = takenWidgetCompletions.filter { !awaitsCompletion($0.value) }
        for id in settled.keys { takenWidgetCompletions[id] = nil }
        // After the queue is saved: quitting in between leaves an entry too
        // many, never a completion too few.
        defer { showInWidgetAgain(settled) }
        if pendingEdits.isEmpty, pendingEditConflicts.isEmpty, keptEdits.isEmpty {
            pendingEditStore.clearQueue()
            return
        }
        // The file is one account's, with the others' beside it, so each
        // account finds its own again whichever is signed in by then.
        var own = PendingEditSnapshot(
            accountEmail: accountSessions.count > 1 ? shownAccountSession.email : googleAccountProfile?.email,
            queue: pendingEdits,
            conflicts: pendingEditConflicts,
            widgetCompletionIDs: Array(takenWidgetCompletions.keys)
        )
        var others: [PendingEditSnapshot] = []
        for session in accountSessions where session !== shownAccountSession {
            let part = own.extract(accountID: session.account?.id, email: session.email)
            if !part.isEmpty { others.append(part) }
        }
        own.kept = others.isEmpty && keptEdits.isEmpty ? nil : others + keptEdits
        pendingEditStore.save(own)
    }

    /// Reloads the queue and conflicts saved by the previous launch, if they
    /// are this account's (`claimKeptEdits()`). The saved task cache already
    /// shows those edits, so nothing is re-applied.
    private func restorePendingEdits() {
        guard !isDemoMode, let saved = pendingEditStore.load() else { return }
        var own = saved
        own.kept = nil
        keptEdits = (saved.kept ?? []) + [own].filter { !$0.isEmpty }
        claimKeptEdits()
    }

    // MARK: - Widget completions made offline

    /// A widget completed a task in some list, so none counts as recently
    /// fetched: coming back to the iOS app asks for all of them.
    func widgetDidChangeTasks() {
        guard isSignedIn, !isDemoMode else { return }
        staleListIDs.formUnion(taskCacheByListID.keys)
    }

    /// Takes completions the widget saved while offline into the queue, and
    /// shows them as completed. A task this app has loaded is queued as an
    /// ordinary update (merging with any edit already queued for it). One it
    /// has not, or that the widget saw in another version, is queued as a
    /// status-only completion: the widget never has a task's notes, and the
    /// app's own copy must not be sent over a change made elsewhere. Called
    /// at launch and sign-in, once the lists are known, when the widget
    /// signals a change, and before "Sync and Sign Out". Returns whether
    /// there is something new to send.
    @discardableResult
    func importWidgetCompletions() -> Bool {
        guard isSignedIn, !isDemoMode, !isDisconnecting else { return false }
        defer { noteOtherAccountEdits() }
        // Those in `keptEdits` come back with them, once their account is known.
        let keptIDs = Set(keptEdits.flatMap { $0.widgetCompletionIDs ?? [] })
        let waiting = widgetPendingCompletions.read().filter {
            takenWidgetCompletions[$0.id] == nil && !keptIDs.contains($0.id)
        }
        guard !waiting.isEmpty else { return false }
        let modifiedAt = currentDate()
        var completedIDs: [String: [String]] = [:]
        for completion in waiting {
            guard isFromThisAccount(completion) == true else { continue }
            let listID = adoptedListIDs[completion.listID] ?? completion.listID
            let taskID = currentTaskID(completion.task.id)
            // Settled at once by the save below when nothing gets queued.
            takenWidgetCompletions[completion.id] = taskID
            let shown = visiblePanes.first(where: { $0.selectedListId == listID })?.tasks
                ?? taskCacheByListID[listID]
            if let original = shown?.first(where: { $0.id == taskID }) {
                // Already completed here, unless the widget saw it open in a
                // newer version: reopened elsewhere since.
                if original.isCompleted {
                    guard !awaitsCompletion(taskID),
                          let seenAt = completion.task.updated, let shownAt = original.updated, seenAt > shownAt
                    else { continue }
                }
                queueWidgetCompletion(completion.task, of: original, in: listID, at: modifiedAt)
            } else if PendingEditQueue.isTemporaryID(taskID) || PendingEditQueue.isTemporaryID(listID) {
                // Created offline and gone since: nothing to complete.
                continue
            } else {
                enqueueAfterOthers(.complete(listID: listID, task: completion.task.taskItem(id: taskID)))
            }
            completedIDs[listID, default: []].append(taskID)
        }
        savePendingEdits()
        guard !completedIDs.isEmpty else { return false }
        scheduleTaskCacheSave()
        updateReminders(afterCompleting: completedIDs)
        return !pendingEdits.isEmpty
    }

    /// Shows `original` completed and queues that. When the widget saw another
    /// version, only the status is sent, checked against the newer of the two
    /// copies.
    private func queueWidgetCompletion(
        _ seen: TaskWidgetTaskSnapshot,
        of original: TaskItem,
        in listID: String,
        at modifiedAt: Date
    ) {
        var isAnotherVersion = false
        var newest = original
        if let seenAt = seen.updated, let shownAt = original.updated, seenAt != shownAt,
           original.isCompleted || !pendingEdits.edits.contains(where: { $0.taskID == original.id }) {
            isAnotherVersion = true
            // Both are Google's stamps, in one format that sorts by time.
            if seenAt > shownAt { newest = seen.taskItem(id: original.id) }
        }
        var completed = isAnotherVersion ? original : original.stampedAsModified(at: modifiedAt)
        completed.isCompleted = true
        commitTaskChange(to: listID) { tasks in
            if let index = tasks.firstIndex(where: { $0.id == completed.id }) {
                tasks[index] = completed
            }
        }
        enqueueAfterOthers(isAnotherVersion
            ? .complete(listID: listID, task: newest)
            : .update(listID: listID, before: original, after: completed))
    }

    /// Whether the widget saved `completion` for the account signed in now:
    /// by the account key, or, where one is unknown, by the list, whose id
    /// belongs to one account. Nil when neither tells.
    private func isFromThisAccount(_ completion: TaskWidgetPendingCompletion) -> Bool? {
        let emails = signedInEmails
        if let key = completion.accountKey {
            if emails.contains(where: { TaskWidgetAccountKey.make(email: $0) == key }) { return true }
            // It waits until that account has signed in again.
            if emailsToSignInAgain.contains(where: { TaskWidgetAccountKey.make(email: $0) == key }) { return nil }
            if !emails.contains(nil) { return false }
        }
        let listID = adoptedListIDs[completion.listID] ?? completion.listID
        return taskLists.contains { $0.id == listID } ? true : nil
    }

    /// Fills in the tasks of completions taken by an earlier launch or
    /// session, known by their ids only.
    private func noteTakenWidgetCompletions() {
        guard !takenWidgetCompletions.isEmpty else { return }
        let waiting = widgetPendingCompletions.read()
        takenWidgetCompletions = takenWidgetCompletions.reduce(into: [:]) { taken, entry in
            guard let completion = waiting.first(where: { $0.id == entry.key }) else { return }
            taken[entry.key] = completion.task.id
        }
    }

    /// Whether Google still has to get the completion of `taskID`: it is
    /// queued or waits for review, and the task was not reopened since.
    private func awaitsCompletion(_ taskID: String) -> Bool {
        let id = currentTaskID(taskID)
        if pendingEditConflicts.contains(where: { $0.edit.taskID == id }) { return true }
        for edit in pendingEdits.edits.reversed() where edit.taskID == id {
            switch edit.kind {
            case let .createTask(_, task): return task.isCompleted
            case let .update(_, _, after): return after.isCompleted
            case .complete, .delete: return true
            case .move, .createList: continue
            }
        }
        return false
    }

    /// Stops hiding the tasks of `settled` completions in the widget, and
    /// publishes their lists again: a task reopened here was left out.
    private func showInWidgetAgain(_ settled: [UUID: String]) {
        guard !settled.isEmpty else { return }
        widgetPendingCompletions.remove(ids: Set(settled.keys))
        let taskIDs = Set(settled.values.map(currentTaskID))
        for listID in taskLists.map(\.id) where !partiallyCachedListIDs.contains(listID) {
            let shown = tasks(in: listID)
            if shown.contains(where: { taskIDs.contains($0.id) && !$0.isCompleted }) {
                publishListToWidget(listID, tasks: shown)
            }
        }
    }

    /// Completed tasks need no reminder. Removed by id as well, for lists
    /// not loaded, which a sync leaves alone.
    private func updateReminders(afterCompleting taskIDsByListID: [String: [String]]) {
        let service = dueDateNotificationService
        enqueueNotificationWork { [weak self] in
            for (listID, taskIDs) in taskIDsByListID {
                await service.removeNotifications(forTaskIDs: taskIDs, inListID: listID)
                await self?.performDueDateNotificationSync(forListID: listID)
            }
        }
    }

    // MARK: - Pending markers

    /// Whether a queued edit still has to reach Google for this task: the
    /// row shows "Waiting to sync" until Google confirms it. Follows the
    /// temporary-to-real id swap, since it reads the queue.
    func isPending(taskID: String) -> Bool {
        guard !isDemoMode else { return false }
        return pendingEdits.edits.contains { edit in
            switch edit.kind {
            case let .createTask(_, task): task.id == taskID
            case let .update(_, _, after): after.id == taskID
            case let .move(_, task, _, _, _): task.id == taskID
            case let .complete(_, task): task.id == taskID
            // A deleted task has no row; a list creation has no task.
            case .delete, .createList: false
            }
        }
    }

    /// Whether this list was created offline and Google has not created it yet.
    func isPending(listID: String) -> Bool {
        guard !isDemoMode else { return false }
        return pendingEdits.edits.contains { edit in
            if case let .createList(pendingListID, _) = edit.kind { return pendingListID == listID }
            return false
        }
    }

    // MARK: - Sign-out with unsynced changes

    /// "Sync and Sign Out": sends the queue first and signs out (or
    /// disconnects) once it is empty, waiting for the connection if needed.
    /// Signs out at once when nothing is unsynced. Stops instead of signing
    /// out when conflicts remain, so they can be reviewed, and when Google
    /// can't save changes for now, since the sign-out would otherwise come
    /// as a surprise at some later sync.
    func signOutAfterSync(disconnecting: Bool = false) async {
        let kind: PendingSignOut = disconnecting ? .disconnect : .signOut
        // Completions the widget saved while offline are synced too.
        importWidgetCompletions()
        guard isSignedIn, !isDemoMode else {
            await performSignOut(kind)
            return
        }
        pendingSignOut = kind
        let generation = sessionGeneration
        // Requests in flight first: one that fails now joins the queue.
        repeat {
            await flushPendingMoves()
            await waitForUnansweredRequests()
            guard generation == sessionGeneration, pendingSignOut != nil else { return }
        } while moveSender != nil || !unansweredRequests.isEmpty
        guard !pendingEdits.isEmpty else {
            await finishPendingSignOut()
            return
        }
        // Try now even if the path looked unusable: the replay stops on a
        // network error and the sign-out waits for the next attempt.
        startPendingEditSync()
    }

    /// Abandons a pending "Sync and Sign Out"; the sync itself carries on.
    func cancelPendingSignOut() {
        pendingSignOut = nil
    }

    /// Called once nothing is left to send: signs out as asked, or
    /// stops when conflicts still need a decision.
    private func finishPendingSignOut() async {
        guard let kind = pendingSignOut else { return }
        pendingSignOut = nil
        guard pendingEditConflicts.isEmpty else {
            errorMessage = Self.signOutStoppedByConflictsMessage
            return
        }
        await performSignOut(kind)
    }

    /// Finishes a waiting sign-out when the last change it waited for went
    /// without a sync, such as a completion taken back: no replay comes to do
    /// it, and it must not catch the user at some later sync.
    private func finishSignOutIfNothingWaits() {
        guard pendingSignOut != nil, pendingEditSyncTask == nil, unsentChangeCount == 0 else { return }
        Task { [weak self] in
            guard let self, self.pendingEditSyncTask == nil, self.unsentChangeCount == 0 else { return }
            await self.finishPendingSignOut()
        }
    }

    // Each fits the one-line strip at the popover's normal width.
    static let signOutStoppedByConflictsMessage = "Not signed out: review conflicts first."
    static let signOutStoppedByErrorMessage = "Not signed out: Google can’t save changes now."

    private func performSignOut(_ kind: PendingSignOut) async {
        switch kind {
        case .signOut:
            signOut()
        case .disconnect:
            await disconnectGoogleAccount()
        }
    }

    /// Marks the session signed in after a successful sign-in and loads it.
    /// A queue on disk at that moment was kept by a sign-out the user did not
    /// ask for (their own deletes it). It is sent only for the account that
    /// made it. For another account the sign-in waits, with nothing changed,
    /// until the user answers `otherAccountEdits`.
    func completeSignIn(profile: GoogleAccountProfile?) async {
        if !isSignedIn { openAccountSessions() }
        if !isSignedIn, let profile {
            let saved = pendingEditStore.load()
            if let edits = unsentEdits(ofOthersThan: profile.email, in: (saved?.kept ?? []) + [saved].compactMap { $0 }) {
                heldSignIn = profile
                otherAccountEdits = edits
                return
            }
        }
        isSignedIn = true
        googleAccountProfile = profile
        restorePendingEdits()
        importWidgetCompletions()
        await loadTaskLists()
    }

    /// The unsent edits in `snapshots` and the widget's file that were made by
    /// another account than `email`; nil when there are none, or when that
    /// can't be told.
    private func unsentEdits(ofOthersThan email: String?, in snapshots: [PendingEditSnapshot]) -> OtherAccountEdits? {
        guard let email, let key = TaskWidgetAccountKey.make(email: email) else { return nil }
        // Nor those of the other accounts here: they are sent for them, at
        // the latest when they have signed in again.
        let listed = accountSessions.count > 1 ? accountSessions.compactMap(\.email) : []
        let ownEmails = [email] + listed
        let ownKeys = Set([key] + listed.compactMap { TaskWidgetAccountKey.make(email: $0) })
        let others = snapshots.filter { saved in
            !saved.isEmpty && saved.accountEmail.map { savedEmail in
                !ownEmails.contains { $0.caseInsensitiveCompare(savedEmail) == .orderedSame }
            } == true
        }
        // One already taken into a queue counts there.
        let taken = Set(others.flatMap { $0.widgetCompletionIDs ?? [] })
        let taps = widgetPendingCompletions.read().filter { tap in
            tap.accountKey.map { !ownKeys.contains($0) } == true && !taken.contains(tap.id)
        }
        let count = others.reduce(taps.count) { $0 + $1.queue.count + $1.conflicts.count }
        guard count > 0 else { return nil }
        // The widget's file names its account only by a hash.
        let owners = Dictionary(
            others.compactMap(\.accountEmail).map { (TaskWidgetAccountKey.make(email: $0), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let ownerKeys = Set(owners.keys).union(taps.map(\.accountKey))
        return OtherAccountEdits(
            count: count,
            ownerEmail: ownerKeys.count == 1 ? owners.values.first : nil,
            currentEmail: email
        )
    }

    /// Asks about another account's edits once the account signed in is known.
    private func noteOtherAccountEdits() {
        let edits = unsentEdits(ofOthersThan: googleAccountProfile?.email, in: keptEdits)
        if edits != otherAccountEdits { otherAccountEdits = edits }
    }

    /// The answer about `otherAccountEdits`: deletes them and finishes the
    /// sign-in, or signs out and keeps them for their account. The returned
    /// task is the load after a sign-in that waited.
    @discardableResult
    func resolveOtherAccountEdits(deleting: Bool) -> Task<Void, Never>? {
        guard otherAccountEdits != nil, !isDemoMode, !isDisconnecting else { return nil }
        let held = heldSignIn
        heldSignIn = nil
        guard deleting else {
            if held == nil {
                // Signed in already: its own unsent edits are kept as well.
                forceSignOut()
            } else {
                otherAccountEdits = nil
                authService.signOut()
            }
            return nil
        }
        if let held {
            isSignedIn = true
            googleAccountProfile = held
            restorePendingEdits()
        }
        deleteOtherAccountsEdits()
        otherAccountEdits = nil
        guard held != nil else { return nil }
        importWidgetCompletions()
        return Task { await loadTaskLists() }
    }

    private func deleteOtherAccountsEdits() {
        func isOthers(_ kept: PendingEditSnapshot) -> Bool {
            hasSameEmail(as: kept) == false && !emailsToSignInAgain.contains { email in
                kept.accountEmail.map { $0.caseInsensitiveCompare(email) == .orderedSame } == true
            }
        }
        let others = keptEdits.filter(isOthers)
        keptEdits.removeAll(where: isOthers)
        if !others.isEmpty {
            // Also what could not be read of the other account's.
            pendingEditStore.clear()
        }
        savePendingEdits()
        let taps = widgetPendingCompletions.read().filter { isFromThisAccount($0) == false }.map(\.id)
        widgetPendingCompletions.remove(ids: Set(others.flatMap { $0.widgetCompletionIDs ?? [] } + taps))
    }

    /// Whether `saved` was made by an account signed in now, going by the
    /// emails; nil when they can't tell.
    private func hasSameEmail(as saved: PendingEditSnapshot) -> Bool? {
        guard let savedEmail = saved.accountEmail else { return nil }
        let emails = signedInEmails
        if emails.contains(where: { $0?.caseInsensitiveCompare(savedEmail) == .orderedSame }) { return true }
        return emails.contains(nil) ? nil : false
    }

    /// Puts the `keptEdits` made by the account signed in now ahead of its
    /// own queue. Where an email is unknown (the profile request failed), a
    /// list the edits use tells: its id belongs to one account. Without an
    /// answer they stay as they are, and so do another account's, which only
    /// the user can delete (`otherAccountEdits`).
    /// Returns whether there is something new to send.
    @discardableResult
    private func claimKeptEdits() -> Bool {
        guard isSignedIn, !isDemoMode, !keptEdits.isEmpty else { return false }
        let listIDs = Set(taskLists.map(\.id))
        var claimed: [PendingEditSnapshot] = []
        var undecided: [PendingEditSnapshot] = []
        for kept in keptEdits {
            let usedListIDs = (kept.queue.edits + kept.conflicts.map(\.edit)).map(\.listID)
            if let isSame = hasSameEmail(as: kept) {
                if isSame { claimed.append(kept) } else { undecided.append(kept) }
            } else if usedListIDs.contains(where: { listIDs.contains($0) }) {
                claimed.append(kept)
            } else {
                undecided.append(kept)
            }
        }
        keptEdits = undecided
        for id in claimed.flatMap({ $0.widgetCompletionIDs ?? [] }) {
            takenWidgetCompletions[id] = ""
        }
        noteTakenWidgetCompletions()
        for index in claimed.indices {
            // Saved before edits named their account.
            guard accountSessions.count > 1, let email = claimed[index].accountEmail,
                  let session = accountSessions.first(where: { $0.email?.caseInsensitiveCompare(email) == .orderedSame })
            else { continue }
            claimed[index].queue.fillAccountIDs { _ in session.account?.id }
            for conflict in claimed[index].conflicts.indices where claimed[index].conflicts[conflict].edit.accountID == nil {
                claimed[index].conflicts[conflict].edit.accountID = session.account?.id
            }
        }
        let edits = claimed.flatMap(\.queue.edits)
        for (index, edit) in edits.enumerated() {
            pendingEdits.insert(edit, at: index)
        }
        pendingEditConflicts = claimed.flatMap(\.conflicts) + pendingEditConflicts
        savePendingEdits()
        return !edits.isEmpty
    }

    // MARK: - Offline edit replay

    /// Sends the queued edits to Google in order, checking each against
    /// Google's copy first. Returns when the queue is empty, the connection
    /// drops again, or the session ends.
    func syncPendingEdits() async {
        startPendingEditSync()
        await waitForPendingEditSync()
    }

    /// Awaits the replay in flight, if any (tests and the testing window).
    func waitForPendingEditSync() async {
        while let task = pendingEditSyncTask {
            await task.value
            if pendingEditSyncTask == task { pendingEditSyncTask = nil }
        }
    }

    /// Starts a replay unless one is running: a single replay at a time keeps
    /// the edits in order.
    private func startPendingEditSync() {
        guard pendingEditSyncTask == nil, isSignedIn, !isDemoMode, !isDisconnecting, !pendingEdits.isEmpty
        else { return }
        // Debug "Force Offline": nothing may reach Google until it is turned
        // off, which starts the sync.
        guard !isPathForcedDown else { return }
        pendingEditSyncTaskID += 1
        let taskID = pendingEditSyncTaskID
        let generation = sessionGeneration
        pendingEditSyncTask = Task { [weak self] in
            let isFinished = await self?.replayPendingEdits(generation: generation) ?? false
            guard let self, self.pendingEditSyncTaskID == taskID else { return }
            self.pendingEditSyncTask = nil
            // An edit queued during the final reload, or by the next session
            // while this replay was unwinding, found the slot taken. After
            // an error the next trigger retries instead.
            if isFinished || generation != self.sessionGeneration, !self.isOffline {
                self.startPendingEditSync()
            }
            // The queue emptied while a replay was stopping.
            self.finishSignOutIfNothingWaits()
        }
    }

    private enum ReplayOutcome {
        /// Google has the edit (or, for a delete, the task is already gone).
        case sent
        /// The edit was replaced in the queue by what is left of it.
        case continued
        case conflict(PendingEditConflict.Reason, serverTask: TaskItem?)
        case offline
        /// Google failed for now (usage limit, 5xx): stop, keep the edit and
        /// those after it, and try again at the next sync trigger.
        /// `serverError` describes a 5xx, which may be about this very edit.
        case retryLater(serverError: String?)
        /// The session ended (sign-out, expired token): stop without saving.
        case stopped
    }

    /// Google's copy of each list fetched by this replay, for the conflict
    /// check; tasks this replay wrote skip the check.
    private var replayServerTasks: [String: [TaskItem]] = [:]
    /// Temporary ids of tasks Google has created since, with their real ids.
    /// A copy taken before the swap (an open editor) still carries the
    /// temporary id; every task mutation maps it first (`currentTaskID`).
    private(set) var adoptedTaskIDs: [String: String] = [:]
    /// The same for lists.
    private(set) var adoptedListIDs: [String: String] = [:]

    /// The id Google knows `id` by: the real one once a task created offline
    /// has been sent.
    private func currentTaskID(_ id: String) -> String {
        adoptedTaskIDs[id] ?? id
    }

    /// `task` with its id and parent mapped through `currentTaskID`.
    private func withCurrentTaskIDs(_ task: TaskItem) -> TaskItem {
        task.with(id: currentTaskID(task.id), parent: .some(task.parent.map(currentTaskID)))
    }

    /// The queued edit whose request is in flight: edits made meanwhile are
    /// queued after it, never merged into it (`PendingEditQueue.enqueue`).
    private var pendingEditInFlightID: UUID?
    private var replayWrittenTaskIDs: Set<String> = []

    /// True when it sent or settled every edit and reloaded.
    private func replayPendingEdits(generation: Int) async -> Bool {
        // Requests sent directly before anything was queued are answered
        // first: one that fails now still has to go ahead of newer edits.
        // Changes made from now on join the queue.
        repeat {
            await flushPendingMoves()
            await waitForUnansweredRequests()
            guard generation == sessionGeneration else { return false }
        } while moveSender != nil || !unansweredRequests.isEmpty
        failedRequestOrders = [:]
        replayServerTasks = [:]
        replayWrittenTaskIDs = []
        var completed = 0
        var total = pendingEdits.count
        pendingEditSyncProgress = PendingEditSyncProgress(completed: 0, total: total)
        defer {
            if generation == sessionGeneration { pendingEditSyncProgress = nil }
        }

        while true {
            if pendingEdits.isEmpty {
                // A Move command made during the last request joins the queue.
                enqueuePendingMoveBurst()
            }
            guard let edit = pendingEdits.edits.first else { break }
            guard generation == sessionGeneration, !Task.isCancelled else { return false }
            pendingEditInFlightID = edit.id
            let outcome = await replay(edit, checkingConflicts: true)
            pendingEditInFlightID = nil
            guard generation == sessionGeneration else { return false }
            switch outcome {
            case .conflict, .retryLater:
                // Its account was removed meanwhile, and its edits with it.
                guard pendingEdits.edits.contains(where: { $0.id == edit.id }) else { continue }
            default:
                break
            }
            switch outcome {
            case .sent:
                pendingEdits.remove(id: edit.id)
                completed += 1
            case .continued:
                break
            case let .conflict(reason, serverTask):
                // The queue's copy: part of the edit may have been saved.
                let left = pendingEdits.edits.first { $0.id == edit.id } ?? edit
                pendingEdits.remove(id: edit.id)
                pendingEditConflicts.append(PendingEditConflict(edit: left, serverTask: serverTask, reason: reason))
                completed += 1
            case .offline:
                markRequestFailedOffline()
                savePendingEdits()
                return false
            case let .retryLater(serverError):
                guard let serverError, pendingEdits.noteServerError(id: edit.id, at: currentDate()) else {
                    // Lists are not fetched while edits wait: say why.
                    let stopsSignOut = pendingSignOut != nil
                    pendingSignOut = nil
                    errorMessage = stopsSignOut ? Self.signOutStoppedByErrorMessage : Self.syncDelayedMessage
                    savePendingEdits()
                    return false
                }
                // The queue's copy knows that the edit was sent, and Google
                // may have it.
                var failed = pendingEdits.edits.first { $0.id == edit.id } ?? edit
                failed.failedTries = nil
                failed.failingSince = nil
                pendingEdits.remove(id: edit.id)
                pendingEditConflicts.append(
                    PendingEditConflict(edit: failed, serverTask: nil, reason: .failed(message: serverError))
                )
                completed += 1
            case .stopped:
                return false
            }
            savePendingEdits()
            total = max(total, completed + pendingEdits.count)
            pendingEditSyncProgress = PendingEditSyncProgress(completed: completed, total: total)
        }

        lastRequestFailedOffline = false
        if errorMessage == Self.syncDelayedMessage || errorMessage == Self.signOutStoppedByErrorMessage {
            errorMessage = nil
        }
        pendingEditSyncProgress = nil
        replayServerTasks = [:]
        if pendingSignOut != nil {
            await finishPendingSignOut()
            // Stopped by a conflict: carry on and show Google's copy, so
            // Keep Google's leaves that on screen.
            guard generation == sessionGeneration else { return true }
        }
        // Google's copy now includes every edit; show it as Google has it.
        await loadTaskLists()
        return true
    }

    static let listAccountGoneMessage = "List not created: its account is signed out."

    /// Shown while a temporary error at Google holds the queue up.
    static let syncDelayedMessage = "Google can’t save changes now. Will retry."

    /// Whether `edit` still waits to be sent, in the queue or for review: it
    /// leaves both when its account is removed, during any fetch of a replay.
    private func isWaiting(_ edit: PendingEdit) -> Bool {
        pendingEdits.edits.contains { $0.id == edit.id } || pendingEditConflicts.contains { $0.id == edit.id }
    }

    /// Sends one queued edit. With `checkingConflicts`, an edit to a task
    /// that changed or vanished on Google since it was queued is not sent.
    private func replay(_ edit: PendingEdit, checkingConflicts: Bool) async -> ReplayOutcome {
        let generation = sessionGeneration
        // An id still temporary here means the create it depends on failed.
        if edit.dependsOnTemporaryID {
            return .conflict(.failed(message: "It depends on a change that could not be saved."), serverTask: nil)
        }

        if checkingConflicts, let base = edit.serverBase, !replayWrittenTaskIDs.contains(base.id) {
            let serverTasks: [TaskItem]
            do {
                serverTasks = try await replayServerCopy(of: edit.listID)
            } catch {
                return outcome(for: error)
            }
            if let serverTask = serverTasks.first(where: { $0.id == base.id }) {
                if case .move = edit.kind, serverTask.parent != base.parent,
                   !Self.hasApplied(edit, serverTask: serverTask, in: serverTasks) {
                    // Google does not restamp a task that is nested.
                    return .conflict(.changedElsewhere, serverTask: serverTask)
                }
                if case .delete = edit.kind, hasUnseenSubtasks(edit, in: serverTasks) {
                    return .conflict(.changedElsewhere, serverTask: serverTask)
                }
                if let baseUpdated = base.updated, let serverUpdated = serverTask.updated, serverUpdated != baseUpdated {
                    // Google may have applied this very edit before its
                    // reply was lost: then it is done, not a conflict.
                    if Self.hasApplied(edit, serverTask: serverTask, in: serverTasks) {
                        recordWrite(serverTask, by: edit)
                        return .sent
                    }
                    // A new stamp over the same fields is not a change this
                    // edit would overwrite: Google restamps a task and its
                    // subtasks when they move to another list.
                    if !Self.onlyStampChanged(for: edit, base: base, serverTask: serverTask) {
                        return .conflict(.changedElsewhere, serverTask: serverTask)
                    }
                }
            } else {
                if case let .move(listID, _, _, _, destinationListID?) = edit.kind {
                    // Already in the destination: the move reached Google.
                    do {
                        if let moved = try await replayServerCopy(of: destinationListID).first(where: { $0.id == base.id }) {
                            recordWrite(moved)
                            replayServerTasks[listID] = nil
                            replayServerTasks[destinationListID] = nil
                            return .sent
                        }
                    } catch {
                        return outcome(for: error)
                    }
                }
                do {
                    if let found = try await findInAnotherList(base.id, than: edit.listID) {
                        return await replay(edit, ofTaskMovedTo: found.listID, serverTask: found.task, base: base)
                    }
                } catch {
                    return outcome(for: error)
                }
                if case .delete = edit.kind { return .sent }
                return .conflict(.deletedElsewhere, serverTask: nil)
            }
        }

        if edit.sendAttempted != true {
            // What Google has before a create, so that the retry after a lost
            // reply cannot take an older task or list for the new one.
            var knownIDs: [String]?
            do {
                switch edit.kind {
                case .createList:
                    knownIDs = self.knownIDs(try await api.listTaskLists(accountID: accountID(of: edit)).map(\.id))
                case let .createTask(listID, _):
                    knownIDs = self.knownIDs(try await replayServerCopy(of: listID).map(\.id))
                default:
                    break
                }
            } catch {
                return outcome(for: error)
            }
            guard generation == sessionGeneration else { return .stopped }
            // Saved before sending: if no reply comes, even after a relaunch,
            // the retry knows that Google may have the edit.
            pendingEdits.markSendAttempted(id: edit.id, knownIDs: knownIDs)
            savePendingEdits()
        }
        // The other accounts' edits can still be sent.
        guard isWaiting(edit) else { return .continued }
        do {
            switch edit.kind {
            case let .createList(temporaryID, title):
                var existing: TaskList?
                if edit.sendAttempted == true {
                    // Sent before without a reply: Google may have it.
                    existing = try await api.listTaskLists(accountID: accountID(of: edit)).first { list in
                        list.title == title && !isKnownList(list.id, to: edit)
                    }
                    guard isWaiting(edit) else { return .continued }
                }
                let list: TaskList
                if let existing {
                    list = existing
                } else {
                    list = try await api.createTaskList(title: title, accountID: accountID(of: edit))
                }
                guard isSignedIn else { return .stopped }
                adoptCreatedList(temporaryID: temporaryID, list: list)
                return .sent

            case let .createTask(listID, task):
                var existing: TaskItem?
                if edit.sendAttempted == true {
                    existing = try await taskCreatedWithoutReply(task, in: listID, knownIDs: edit.knownIDs)
                    guard isWaiting(edit) else { return .continued }
                }
                let created: TaskItem
                if let existing {
                    created = existing
                } else {
                    created = try await api.createTask(
                        listId: listID,
                        title: task.title,
                        notes: task.notes,
                        due: task.due,
                        parentId: task.parent
                    )
                }
                guard isSignedIn else { return .stopped }
                adoptCreatedTask(temporaryID: task.id, created: created, in: listID)
                replayWrittenTaskIDs.insert(created.id)
                // Google creates tasks open and without a deadline; what was
                // set offline is still owed, as an update queued in the
                // create's place. One completed there since stays completed.
                var after = created
                if task.isCompleted { after.isCompleted = true }
                if created.deadlineDate == nil { after.deadline = task.deadline }
                if !PendingEditQueue.hasSameFields(created, after) {
                    pendingEdits.replace(id: edit.id, with: .update(listID: listID, before: created, after: after))
                    return .continued
                }
                return .sent

            case let .update(listID, before, after):
                var sent = after
                if !checkingConflicts, let latest = try await api.listTasks(
                    listId: listID,
                    showCompleted: true,
                    showHidden: true
                ).first(where: { $0.id == after.id }) {
                    // An update sends every field: keeping mine must not put
                    // back those only the other device changed.
                    sent = latest.applyingChanges(from: before, to: after)
                    guard generation == sessionGeneration else { return .stopped }
                }
                guard isWaiting(edit) else { return .continued }
                let changesDeadline = PendingEditQueue.changesDeadline(from: before, to: after)
                let result: TaskItem
                do {
                    result = try await api.updateTask(
                        listId: listID,
                        taskId: after.id,
                        task: sent,
                        changesDeadline: changesDeadline
                    )
                } catch APIError.serverError(400, let body) where changesDeadline && after.deadline != nil {
                    guard generation == sessionGeneration else { return .stopped }
                    guard isWaiting(edit) else { return .continued }
                    return await saveWithoutRefusedDeadline(edit, sent: sent, body: body)
                }
                guard isSignedIn else { return .stopped }
                recordWrite(result)
                return .sent

            case let .delete(listID, task):
                do {
                    try await api.deleteTask(listId: listID, taskId: task.id)
                } catch APIError.serverError(404, _) {
                    // Already gone: what the delete wanted.
                }
                guard isSignedIn else { return .stopped }
                return .sent

            case let .complete(listID, task):
                // Status only: the widget never had the task's notes.
                let result = try await api.setTaskCompleted(listId: listID, taskId: task.id)
                guard isSignedIn else { return .stopped }
                recordWrite(result, by: edit)
                return .sent

            case let .move(listID, task, parentID, previousID, destinationListID):
                let result = try await api.moveTask(
                    listId: listID,
                    taskId: task.id,
                    parentId: parentID,
                    previousTaskId: previousID,
                    destinationListId: destinationListID
                )
                guard isSignedIn else { return .stopped }
                recordWrite(result)
                if let destinationListID {
                    // The task and its subtasks changed lists: copies of
                    // either list fetched before the move no longer show it.
                    replayServerTasks[listID] = nil
                    replayServerTasks[destinationListID] = nil
                }
                return .sent
            }
        } catch {
            if Self.endsSession(error), edit.sendAttempted != true {
                // Refused, so Google does not have it. Before the sign-out
                // that follows saves the queue.
                pendingEdits.unmarkSendAttempted(id: edit.id)
            }
            if case APIError.serverError(404, _) = error,
               edit.updatesTask(edit.taskID ?? "") || edit.completesTask(edit.taskID ?? "") {
                return .conflict(.deletedElsewhere, serverTask: nil)
            }
            return outcome(for: error)
        }
    }

    /// Another device moved the task of `edit` to `listID`: the edit follows
    /// it there, unless the task was also changed.
    private func replay(
        _ edit: PendingEdit,
        ofTaskMovedTo listID: String,
        serverTask: TaskItem,
        base: TaskItem
    ) async -> ReplayOutcome {
        if case .move(_, _, _, _, nil) = edit.kind {
            return .conflict(.failed(message: "Another device moved the task to another list."), serverTask: nil)
        }
        pendingEdits.follow(taskID: base.id, from: edit.listID, to: listID)
        savePendingEdits()
        // The move itself gave the task a new parent and stamp.
        let sameFields = switch edit.kind {
        case .move: PendingEditQueue.hasSameFields(serverTask, base)
        default: Self.onlyStampChanged(for: edit, base: base, serverTask: serverTask)
        }
        var followed = edit
        followed.move(toList: listID)
        do {
            let serverTasks = try await replayServerCopy(of: listID)
            if Self.hasApplied(followed, serverTask: serverTask, in: serverTasks) {
                recordWrite(serverTask, by: followed)
                return .sent
            }
            if !sameFields || hasUnseenSubtasks(followed, in: serverTasks) {
                return .conflict(.changedElsewhere, serverTask: serverTask)
            }
        } catch {
            return outcome(for: error)
        }
        return await replay(followed, checkingConflicts: false)
    }

    /// Google's copy of a task missing from `listID`, if another list has it.
    private func findInAnotherList(_ taskID: String, than listID: String) async throws -> (listID: String, task: TaskItem)? {
        for list in taskLists where list.id != listID && !PendingEditQueue.isTemporaryID(list.id)
            && isSameAccount(list.accountID, accountID(ofList: listID)) {
            if let task = try await replayServerCopy(of: list.id).first(where: { $0.id == taskID }) {
                return (list.id, task)
            }
        }
        return nil
    }

    /// Whether Google would delete, with the task of `edit`, a subtask the
    /// user did not see, or saw before another device changed it.
    private func hasUnseenSubtasks(_ edit: PendingEdit, in serverTasks: [TaskItem]) -> Bool {
        guard case let .delete(_, task) = edit.kind, let seen = edit.knownSubtasks else { return false }
        let beneath = Set(taskIDsIncludingDescendants(of: task.id, in: serverTasks)).subtracting([task.id])
        return serverTasks.contains { subtask in
            guard beneath.contains(subtask.id), !replayWrittenTaskIDs.contains(subtask.id) else { return false }
            guard let known = seen.first(where: { $0.id == subtask.id }) else { return true }
            return known.updated != subtask.updated && !PendingEditQueue.hasSameFields(known, subtask)
        }
    }

    /// Google refused `edit`, an update that sets a deadline, as it does for
    /// one on a repeating task. Its other changes are sent without it, so that
    /// only the deadline is left for review.
    private func saveWithoutRefusedDeadline(
        _ edit: PendingEdit,
        sent: TaskItem,
        body: String?
    ) async -> ReplayOutcome {
        let refusal = PendingEditConflict.Reason.failed(message: Self.deadlineRefusalMessage(body))
        guard case let .update(listID, before, after) = edit.kind else { return .conflict(refusal, serverTask: nil) }
        var others = after
        others.deadline = before.deadline
        guard !PendingEditQueue.hasSameFields(before, others) else { return .conflict(refusal, serverTask: nil) }
        let generation = sessionGeneration
        var rest = sent
        rest.deadline = before.deadline
        do {
            let result = try await api.updateTask(listId: listID, taskId: after.id, task: rest, changesDeadline: false)
            guard generation == sessionGeneration else { return .stopped }
            recordWrite(result)
            var withDeadline = result
            withDeadline.deadline = after.deadline
            let left = PendingEdit.Kind.update(listID: listID, before: result, after: withDeadline)
            pendingEdits.replace(id: edit.id, with: left)
            if let index = pendingEditConflicts.firstIndex(where: { $0.id == edit.id }) {
                var leftEdit = PendingEdit(id: edit.id, kind: left)
                leftEdit.accountID = edit.accountID
                pendingEditConflicts[index] = PendingEditConflict(
                    edit: leftEdit,
                    serverTask: nil,
                    reason: refusal
                )
                savePendingEdits()
            }
            return .conflict(refusal, serverTask: nil)
        } catch {
            guard generation == sessionGeneration else { return .stopped }
            return outcome(for: error)
        }
    }

    /// Google's copy of `listID` for this replay: fetched once, then reused
    /// until a move to another list changes it. A missing list has no tasks.
    private func replayServerCopy(of listID: String) async throws -> [TaskItem] {
        if let fetched = replayServerTasks[listID] { return fetched }
        do {
            let tasks = try await api.listTasks(listId: listID, showCompleted: true, showHidden: true)
            replayServerTasks[listID] = tasks
            return tasks
        } catch APIError.serverError(404, _) {
            replayServerTasks[listID] = []
            return []
        }
    }

    /// Whether `listID` is one Google had before `edit`, a list creation, was
    /// first sent, or that this device knows otherwise.
    private func isKnownList(_ listID: String, to edit: PendingEdit) -> Bool {
        guard let knownIDs = edit.knownIDs else { return taskLists.contains { $0.id == listID } }
        return self.knownIDs(knownIDs).contains(listID)
    }

    /// A task on Google that a create sent before, whose reply never came,
    /// made: same title, notes, due date and parent, and not one Google had
    /// before that request (`knownIDs`) or this device created or changed
    /// otherwise. Where it is not known what Google had, only an open task
    /// counts: that is how Google creates them.
    private func taskCreatedWithoutReply(
        _ task: TaskItem,
        in listID: String,
        knownIDs: [String]?
    ) async throws -> TaskItem? {
        let known = Set(self.knownIDs(knownIDs ?? (taskCacheByListID[listID] ?? []).map(\.id)))
            .union(adoptedTaskIDs.values)
            .union(replayWrittenTaskIDs)
        func normalizedNotes(_ notes: String?) -> String? { notes?.isEmpty == true ? nil : notes }
        return try await replayServerCopy(of: listID).first { candidate in
            !known.contains(candidate.id)
                && (knownIDs != nil || !candidate.isCompleted)
                && candidate.title == task.title
                && normalizedNotes(candidate.notes) == normalizedNotes(task.notes)
                && candidate.due?.prefix(10) == task.due?.prefix(10)
                && candidate.parent == task.parent
        }
    }

    /// Whether Google's copy already shows what `edit` asks for: the same
    /// fields for an update, the same place for a move within a list.
    private static func hasApplied(_ edit: PendingEdit, serverTask: TaskItem, in serverTasks: [TaskItem]) -> Bool {
        switch edit.kind {
        case let .update(_, before, after):
            // Whatever else changed there, every field this edit changes
            // already has its new value.
            return PendingEditQueue.hasSameFields(serverTask, serverTask.applyingChanges(from: before, to: after))
        case .complete:
            return serverTask.isCompleted
        case let .move(_, _, parentID, previousID, nil):
            guard serverTask.parent == parentID else { return false }
            let siblings = serverTasks
                .filter { $0.parent == parentID }
                .sorted { ($0.position ?? "") < ($1.position ?? "") }
            guard let index = siblings.firstIndex(where: { $0.id == serverTask.id }) else { return false }
            return (index > 0 ? siblings[index - 1].id : nil) == previousID
        default:
            return false
        }
    }

    /// Whether Google's copy differs from the one an edit was made on only by
    /// its `updated` stamp: the same title, notes, status and dates, and for
    /// a move also the same parent. Google restamps the subtasks of a task
    /// that moves to another list.
    private static func onlyStampChanged(for edit: PendingEdit, base: TaskItem, serverTask: TaskItem) -> Bool {
        switch edit.kind {
        case .update, .delete:
            return PendingEditQueue.hasSameFields(serverTask, base)
        case .complete:
            // The widget never has the notes and the deadline, and the
            // completion leaves them.
            var seen = base
            seen.notes = serverTask.notes
            seen.deadline = serverTask.deadline
            return PendingEditQueue.hasSameFields(serverTask, seen)
        case .move:
            return serverTask.parent == base.parent && PendingEditQueue.hasSameFields(serverTask, base)
        case .createList, .createTask:
            return false
        }
    }

    /// What a failed request means for the replay: offline stops it and
    /// keeps the edit, and so does a temporary error at Google (a timeout,
    /// a usage limit, a 5xx), without marking the app offline; the next
    /// sync trigger (a refresh, opening the menu, a new edit, a network
    /// change) tries again. An expired session goes through the usual
    /// sign-out; anything else is reported for review and the replay moves on.
    private func outcome(for error: Error) -> ReplayOutcome {
        if Self.isNetworkError(error) { return .offline }
        if let signInError = error as? AccountSignInError {
            let generation = sessionGeneration
            handleError(error)
            let isStillWorking = accountSessions.contains {
                $0.account?.id == signInError.accountID && !$0.needsSignIn
            }
            // Otherwise the edit left the queue with its account, and the
            // other accounts' can still be sent.
            return generation != sessionGeneration || isDisconnecting || isStillWorking ? .stopped : .continued
        }
        if case let APIError.serverError(status, body) = error {
            if status >= 500 {
                return .retryLater(serverError: "Google could not save this change (error \(status)).")
            }
            if status == 408 || status == 429 || GoogleTasksErrorResponse.isUsageLimit(status: status, body: body) {
                return .retryLater(serverError: nil)
            }
        }
        if let apiError = error as? APIError {
            switch apiError {
            case .unauthorized, .insufficientScope:
                handleError(error)
                return .stopped
            default:
                break
            }
        }
        let message = if case let APIError.serverError(status, body) = error {
            status == 404
                ? "The task, its parent or its list no longer exists."
                : GoogleErrorText.message(in: body) ?? "Error \(status)."
        } else {
            (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        return .conflict(.failed(message: message), serverTask: nil)
    }

    /// Notes Google's new stamp for a task this device just wrote, for the
    /// rest of this replay and for edits a later replay sends.
    private func recordWrite(_ result: TaskItem) {
        replayWrittenTaskIDs.insert(result.id)
        pendingEdits.rebase(taskID: result.id, updated: result.updated)
    }

    /// As `recordWrite(_:)`, for `edit`, unless that would hide another
    /// device's change from an edit queued after it. A widget completion may
    /// have been made on a newer copy than the app's, and an edit that Google
    /// already had may have come with other changes.
    private func recordWrite(_ result: TaskItem, by edit: PendingEdit) {
        if case let .complete(listID, seen) = edit.kind,
           pendingEdits.edits.contains(where: { later in
               later.id != edit.id && later.taskID == result.id
                   && later.serverBase.map { $0.updated != seen.updated } == true
           }) {
            // Fetched before the completion.
            replayServerTasks[listID] = nil
            return
        }
        if case let .update(_, _, after) = edit.kind, !PendingEditQueue.hasSameFields(result, after) { return }
        recordWrite(result)
    }

    /// Swaps a list's temporary id for Google's everywhere it is used.
    private func adoptCreatedList(temporaryID: String, list: TaskList) {
        adoptedListIDs[temporaryID] = list.id
        replaceIDInReminders(temporaryID, with: list.id)
        noteCreatedHere(list.id)
        pendingEdits.replaceListID(temporaryID, with: list.id)
        for index in pendingEditConflicts.indices {
            pendingEditConflicts[index].edit.replaceListID(temporaryID, with: list.id)
        }
        let accountID = accountIDByTemporaryListID.removeValue(forKey: temporaryID)
        if let index = taskLists.firstIndex(where: { $0.id == temporaryID }) {
            var list = list
            list.accountID = taskLists[index].accountID ?? accountID
            taskLists[index] = list
            // Fetched before the reply was known to be lost: not twice.
            taskLists = taskLists.enumerated().filter { $0.offset == index || $0.element.id != list.id }.map(\.element)
        }
        if let cached = taskCacheByListID.removeValue(forKey: temporaryID) {
            taskCacheByListID[list.id] = cached
        }
        for pane in [primaryPane, secondaryPane] where pane.selectedListId == temporaryID {
            setSelectedList(list.id, in: pane)
        }
        if newTaskListID == temporaryID { setNewTaskList(list.id) }
        publishCatalogToWidget()
        scheduleTaskCacheSave()
    }

    /// Swaps a task's temporary id for Google's, in the queue, the list, and
    /// its subtasks' parent links.
    private func adoptCreatedTask(temporaryID: String, created: TaskItem, in listID: String) {
        adoptedTaskIDs[temporaryID] = created.id
        replaceIDInReminders(temporaryID, with: created.id)
        noteCreatedHere(created.id)
        pendingEdits.replaceTaskID(temporaryID, with: created.id)
        for index in pendingEditConflicts.indices {
            pendingEditConflicts[index].edit.replaceTaskID(temporaryID, with: created.id)
        }
        pendingEdits.rebase(taskID: created.id, updated: created.updated)
        // A queued move may have it on screen in another list already.
        let holdingListIDs = taskCacheByListID.filter { id, tasks in
            id != listID && tasks.contains { $0.id == temporaryID || $0.parent == temporaryID }
        }.keys
        for listID in [listID] + holdingListIDs {
            commitTaskChange(to: listID) { tasks in
                // Google's copy may be on screen already: not twice.
                if tasks.contains(where: { $0.id == temporaryID }) {
                    tasks.removeAll { $0.id == created.id }
                }
                tasks = tasks.map { task in
                    if task.id == temporaryID {
                        return task.with(id: created.id, updated: .some(created.updated))
                    }
                    if task.parent == temporaryID {
                        return task.with(parent: .some(created.id))
                    }
                    return task
                }
            }
        }
    }

    /// Settles a conflict: `keepingMine` sends the queued edit without the
    /// conflict check, an update as Google's copy with only the fields it
    /// changed; otherwise it is discarded and Google's copy stays.
    /// A task or list to create goes back through the queue instead, which
    /// knows how to follow it with a completion and how to retry it without
    /// creating it twice when the reply is lost.
    func resolveConflict(_ id: UUID, keepingMine: Bool) async {
        guard !isDisconnecting else { return }
        guard let index = pendingEditConflicts.firstIndex(where: { $0.id == id }) else { return }
        let conflict = pendingEditConflicts[index]
        guard keepingMine else {
            pendingEditConflicts.remove(at: index)
            savePendingEdits()
            return
        }

        if let create = createEdit(for: conflict) {
            let generation = sessionGeneration
            let placed = await placedWhereItCanBeCreated(create)
            guard generation == sessionGeneration,
                  let index = pendingEditConflicts.firstIndex(where: { $0.id == id })
            else { return }
            pendingEditConflicts.remove(at: index)
            await createAgain(placed)
            return
        }

        let generation = sessionGeneration
        replayWrittenTaskIDs = []
        let outcome: ReplayOutcome
        if conflict.reason == .deletedElsewhere {
            // A move or delete of a task Google no longer has: nothing to send.
            outcome = .sent
        } else {
            outcome = await replay(conflict.edit, checkingConflicts: false)
        }
        guard generation == sessionGeneration else { return }

        switch outcome {
        case .sent, .continued:
            pendingEditConflicts.removeAll { $0.id == id }
            savePendingEdits()
            await syncPendingEdits()
            await loadTaskLists()
        case .offline:
            markRequestFailedOffline()
            handleError(APIError.networkError(URLError(.notConnectedToInternet)))
        case .retryLater:
            // The conflict stays in the list for another try.
            errorMessage = "Google couldn't save this change right now. Try again in a moment."
        case .conflict(let reason, _):
            if case let .failed(message) = reason {
                errorMessage = message
            } else if let index = pendingEditConflicts.firstIndex(where: { $0.id == id }) {
                // Deleted there since: the next Review says so.
                pendingEditConflicts[index] = PendingEditConflict(edit: conflict.edit, serverTask: nil, reason: reason)
                savePendingEdits()
            }
        case .stopped:
            return
        }
    }

    /// The create that keeping mine in `conflict` comes down to, if any: one
    /// that failed, or a new copy, as edited, of a task Google no longer has.
    private func createEdit(for conflict: PendingEditConflict) -> PendingEdit? {
        switch conflict.edit.kind {
        case .createList, .createTask:
            return conflict.edit
        case let .update(listID, _, after) where conflict.reason == .deletedElsewhere:
            let copy = after.with(id: PendingEditQueue.makeTemporaryID(), parent: .some(nil))
            var create = PendingEdit(kind: .createTask(listID: listID, task: copy))
            create.accountID = conflict.edit.accountID
            return create
        default:
            return nil
        }
    }

    /// `edit`, a create, out from under a parent that is gone, and in the
    /// first list when its own is gone: Google would refuse it for good. One
    /// whose parent or list is itself waiting to be created stays as it is.
    private func placedWhereItCanBeCreated(_ edit: PendingEdit) async -> PendingEdit {
        guard case let .createTask(listID, task) = edit.kind else { return edit }
        let waiting = pendingEdits.edits + pendingEditConflicts.map(\.edit)
        var placedListID = listID
        var parentID = task.parent
        if !waiting.contains(where: { if case .createList(listID, _) = $0.kind { true } else { false } }) {
            guard let lists = try? await api.listTaskLists(accountID: accountID(of: edit)), let first = lists.first else { return edit }
            if !lists.contains(where: { $0.id == listID }) {
                placedListID = first.id
                parentID = nil
            }
        }
        if let id = parentID, !waiting.contains(where: { $0.createsTask(id) }) {
            guard let tasks = try? await api.listTasks(listId: placedListID, showCompleted: true, showHidden: true)
            else { return edit }
            if !tasks.contains(where: { $0.id == id }) { parentID = nil }
        }
        guard placedListID != listID || parentID != task.parent else { return edit }
        var placed = PendingEdit(kind: .createTask(listID: placedListID, task: task.with(parent: .some(parentID))))
        placed.accountID = edit.accountID
        return placed
    }

    /// Queues `edit`, a create the reload after the replay took off the
    /// screen, shows what it creates again, and sends it.
    private func createAgain(_ edit: PendingEdit) async {
        pendingEdits.insert(edit, at: pendingEdits.count)
        savePendingEdits()
        switch edit.kind {
        case let .createList(listID, title) where !taskLists.contains { $0.id == listID }:
            taskLists.append(TaskList(
                id: listID, title: title, selfLink: nil, updated: nil, accountID: edit.accountID
            ))
            sortTaskListsByAccount()
            taskCacheByListID[listID] = []
        case let .createTask(listID, task) where taskLists.contains { $0.id == listID }:
            commitTaskChange(to: listID) { tasks in
                if !tasks.contains(where: { $0.id == task.id }) { tasks.insert(task, at: 0) }
            }
        default:
            break
        }
        scheduleTaskCacheSave()
        await syncPendingEdits()
    }

    // MARK: - Widget snapshot publishing

    /// Publishes the current list catalog (titles, membership, default list,
    /// sign-in state) to the shared widget snapshot. Called after
    /// `loadTaskLists()` replaces `taskLists` — which covers sign-in/
    /// bootstrap once lists are known, an explicit refresh, and the
    /// missing-list 404 recovery's re-fetch — and after `createTaskList`
    /// appends a new list. Demo mode never reaches the publisher, so sample
    /// lists cannot leak into a production widget snapshot.
    private func publishCatalogToWidget() {
        guard !isDemoMode else { return }
        // While the pane shows a view, the list it showed before.
        let showsView = primaryPane.selectedViewID != nil
        var defaultListID = showsView
            ? userDefaults.string(forKey: Constants.UserDefaults.widgetListIdKey)
            : primaryPane.selectedListId
        if showsView, !ordinaryLists.contains(where: { $0.id == defaultListID }) {
            defaultListID = ordinaryLists.first?.id
        }
        widgetSnapshotPublisher.setAccountKey(widgetAccountKey)
        widgetSnapshotPublisher.publishCatalog(
            authentication: isSignedIn ? .signedIn : .signedOut,
            lists: ordinaryLists,
            defaultListID: widgetDefaultListID(defaultListID)
        )
    }

    /// Publishes one list's current open-task content: every accepted
    /// `cacheFetchedTasks` result (a foreground load or the account-wide/
    /// menu-bar sweep) and every `commitTaskChange` result (a local
    /// mutation, including a rollback). `requestStartedAt` defaults to now,
    /// which is correct for a local commit; a network fetch passes the
    /// wall-clock time its request began so
    /// `TaskWidgetSnapshotStore.replaceList`'s stale-write protection can
    /// reject an older in-flight response that completes later. No-ops in
    /// demo mode, or when `listId` is not (yet) known in `taskLists` (its
    /// title is unavailable — this can only happen for a
    /// `moveTask(_:toList:)` destination cache seed before the account's
    /// lists have ever loaded, which is not a state a signed-in session can
    /// reach).
    private func publishListToWidget(_ listId: String, tasks: [TaskItem], requestStartedAt: Date = Date()) {
        guard !isDemoMode, let title = ordinaryLists.first(where: { $0.id == listId })?.title
        else { return }
        widgetSnapshotPublisher.publishList(id: listId, title: title, tasks: tasks, requestStartedAt: requestStartedAt)
    }

    /// Publishes a primary-pane selection change as the widget's default
    /// list. Secondary-pane selection changes never call this — only the
    /// primary pane's list stands in for "the" list the widget's default
    /// configuration falls back to.
    private func publishDefaultListIDToWidget(_ listId: String?) {
        guard !isDemoMode else { return }
        widgetSnapshotPublisher.setDefaultListID(widgetDefaultListID(listId))
    }

    /// The last ordinary list handed to the widget as its default.
    @ObservationIgnored private var lastWidgetDefaultListID: String?

    /// `listID`; for a settings list, which no widget shows, the one before.
    private func widgetDefaultListID(_ listID: String?) -> String? {
        guard let listID, settingsSync.isSettingsList(listID) else {
            lastWidgetDefaultListID = listID
            return listID
        }
        let lists = ordinaryLists
        return (lists.first { $0.id == lastWidgetDefaultListID } ?? lists.first)?.id
    }

    /// The default account. New tasks in a view go to it.
    private var defaultSession: GoogleAccountSession? {
        guard accountSessions.count > 1 else { return accountSessions.first }
        return accountSessions.first { $0.account?.id == defaultAccountID } ?? accountSessions.first
    }

    private var widgetAccountKey: String? {
        let email = accountSessions.count > 1 ? defaultSession?.email : googleAccountProfile?.email
        return TaskWidgetAccountKey.make(email: email)
    }
}

// MARK: - Settings sync

extension AppState: SettingsSyncHost {
    var currentAppSettings: AppSettings {
        var settings = AppSettings(
            notesPreviewEnabled: notesPreviewEnabled,
            markdownNotesEnabled: markdownNotesEnabled,
            menuBarCounter: menuBarCounterMode,
            reduceTransparency: reduceTransparency,
            textScale: taskTextScale,
            views: savedViews
        )
        #if DIRECT_DOWNLOAD_BUILD
        settings.automaticUpdateChecks = SoftwareUpdateService.shared.automaticallyChecksForUpdates
        #endif
        return settings
    }

    var untouchedSettings: Set<String> {
        let keys = [
            "notesPreviewEnabled": Constants.UserDefaults.notesPreviewEnabledKey,
            "markdownNotesEnabled": Constants.UserDefaults.markdownNotesEnabledKey,
            "menuBarCounter": Constants.UserDefaults.menuBarCounterModeKey,
            "reduceTransparency": Constants.UserDefaults.reduceTransparencyKey,
            "textScale": Constants.UserDefaults.taskTextScaleKey
        ]
        var untouched = Set(keys.filter { userDefaults.object(forKey: $0.value) == nil }.keys)
        #if DIRECT_DOWNLOAD_BUILD
        // Sparkle's own key.
        if UserDefaults.standard.object(forKey: "SUEnableAutomaticChecks") == nil { untouched.insert("automaticUpdateChecks") }
        #endif
        return untouched
    }

    func applyAppSettings(_ settings: AppSettings) {
        if let value = settings.notesPreviewEnabled { notesPreviewEnabled = value }
        if let value = settings.markdownNotesEnabled { markdownNotesEnabled = value }
        if let value = settings.menuBarCounter { menuBarCounterMode = value }
        if let value = settings.reduceTransparency { reduceTransparency = value }
        if let value = settings.textScale { setTextSize(value) }
        #if DIRECT_DOWNLOAD_BUILD
        if let value = settings.automaticUpdateChecks {
            SoftwareUpdateService.shared.automaticallyChecksForUpdates = value
        }
        #endif
        for view in settings.views ?? [] { saveView(view) }
    }

    var settingsNames: SettingsNames {
        SettingsNames(
            listTitles: Dictionary(ordinaryLists.map { ($0.id, $0.title) }) { $1 },
            listAccounts: Dictionary(ordinaryLists.compactMap { list in list.accountID.map { (list.id, $0) } }) { $1 }
        )
    }

    var canReachGoogleForSettings: Bool {
        isSignedIn && !isDemoMode && !isDisconnecting && isNetworkPathSatisfied
    }

    func settingsSyncAPI(forAccountID accountID: String) -> (any TasksAPIProtocol)? {
        guard !isDemoMode else { return nil }
        return accountSessions.first { $0.account?.id == accountID && !$0.needsSignIn }?.api
    }

    /// Shows or hides the settings lists beside the lists already here, whose
    /// own fetch brings them otherwise. Panes on one that goes move to
    /// another list. What is still being typed or sent there is not lost:
    /// `accountID(ofList:)` knows a hidden one's account, and its tasks stay
    /// in the cache for an editor still open on one.
    func settingsListsChanged() {
        guard isSignedIn, !isDemoMode, !taskLists.isEmpty else { return }
        var shown: [TaskList] = []
        for session in accountSessions where settingsSync.showsList && !session.needsSignIn {
            guard let accountID = session.account?.id, taskLists.contains(where: { isSameAccount($0.accountID, accountID) })
            else { continue }
            shown += (settingsSync.foundLists[accountID] ?? []).map { list in
                var list = list
                list.accountID = accountID
                return list
            }
        }
        let gone = taskLists.filter { list in
            (settingsSync.isSettingsList(list.id) || SettingsSync.isReserved(title: list.title))
                && !isDefaultTaskList(list.id) && !shown.contains { $0.id == list.id }
        }.map(\.id)
        let new = shown.filter { list in !taskLists.contains { $0.id == list.id } }
        if !new.isEmpty {
            taskLists += new
            sortTaskListsByAccount()
            scheduleTaskCacheSave()
        }
        guard !gone.isEmpty else { return }
        let stillOnGoogle = taskCacheByListID.filter { listID, _ in
            gone.contains(listID) && settingsSync.isSettingsList(listID) && !partiallyCachedListIDs.contains(listID)
        }
        hideTaskLists(Set(gone))
        taskCacheByListID.merge(stillOnGoogle) { $1 }
    }

    /// The open list follows what the sync just wrote in it.
    func settingsListSaved(_ listID: String) {
        guard settingsSync.showsList, visiblePanes.contains(where: { $0.selectedListId == listID }) else { return }
        Task { [weak self] in await self?.refreshShownQuietly() }
    }

    var settingsSyncAccountIDs: [String] {
        let usable = accounts.filter { !$0.needsSignIn }
        return (usable.filter(\.isDefault) + usable.filter { !$0.isDefault }).map(\.id)
    }

    /// The accounts that can hold the settings list. The one that already
    /// has it comes first, else the default account.
    var settingsSyncAccounts: [SignedInAccount] {
        let usable = accounts.filter { !$0.needsSignIn }
        let preferred = usable.first { settingsSync.foundLists[$0.id]?.isEmpty == false } ?? usable.first(where: \.isDefault)
        return (preferred.map { [$0] } ?? []) + usable.filter { $0.id != preferred?.id }
    }
}
