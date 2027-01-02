import AppKit

@MainActor
private enum TaskListRowLayout {
    static let leadingInset: CGFloat = 4
    static let disclosureSlotSize: CGFloat = 18
    static let disclosureSpacing: CGFloat = 4
    /// Between a task row's circle, title and dates.
    static let columnSpacing: CGFloat = 9
    static let toggleWidth: CGFloat = 26
    static let taskTrailingInset: CGFloat = 14
    static let completedSubtasksDisclosureLeadingOffset: CGFloat = 6
    static let completedGroupRowHeight: CGFloat = 32
    static let completedSubtasksGroupRowHeight: CGFloat = 26
    static let subtaskComposerRowHeight: CGFloat = 32
    static let headingRowHeight: CGFloat = 28
}

@MainActor
final class TaskListContentView: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    var onOpenTask: ((TaskItem) -> Void)?

    /// For tests: whether clicking a row opens its editor.
    var canOpenTasks: Bool { onOpenTask != nil }
    /// For tests: each visible row's completion circle, enabled or not.
    var completionTogglesEnabled: [Bool] {
        (0..<outlineView.numberOfRows).compactMap { row in
            (outlineView.view(atColumn: 0, row: row, makeIfNecessary: true) as? TaskOutlineTaskCellView)?.isToggleEnabled
        }
    }
    /// A click on a task's circle: (task, whether it should be completed now).
    /// Says which way rather than "toggle", because the circle can be ahead of
    /// the task (see `clickCompletion`).
    var onSetCompleted: ((TaskItem, Bool) -> Void)?
    /// The same for several tasks at once.
    var onSetSeveralCompleted: (([TaskItem], Bool) -> Void)?
    /// Delete or Forward Delete on the selected tasks.
    var onDeleteSelected: (([TaskItem]) -> Void)?
    /// The selected tasks, in row order, when they or what they hold changed.
    var onSelectionChange: (([TaskItem]) -> Void)?
    /// The right-click menu of a row that is one of several selected.
    var selectionMenu: (([TaskItem]) -> NSMenu?)?
    var onDeleteTask: ((TaskItem) -> Void)?
    /// Right-click "Move to <list>": (task, destination list ID).
    var onMoveTaskToList: ((TaskItem, String) -> Void)?
    var onToggleCollapsed: ((String) -> Void)?
    var onToggleCompletedSection: (() -> Void)?
    var onToggleCompletedSubtasks: ((String) -> Void)?
    /// (moved task, new parent task ID or nil for top level, previous sibling task ID or nil for first).
    var onMoveTask: ((TaskItem, String?, String?) -> Void)?
    /// A Move command from the row menu or its shortcut: (task, command).
    var onMoveTaskCommand: ((TaskItem, TaskMoveCommand) -> Void)?
    /// Right-click "Add Subtask": asks for the inline subtask field under this task.
    var onBeginAddSubtask: ((TaskItem) -> Void)?
    /// (subtask title, parent task ID) committed from the inline subtask field.
    var onAddSubtask: ((String, String) -> Void)?
    var onCancelAddSubtask: (() -> Void)?
    /// Asks before something typed is dropped; unset, it is dropped at once.
    var confirmDiscard: AlertService.ConfirmDiscard = { _, discard in discard() }
    /// Subtask titles still being typed, by their parent: the field comes and
    /// goes with the rows, which a refresh, a sort or a search draws anew.
    private var typedSubtasks: [String: String] = [:]
    /// Opens a link clicked in a task title (or chosen from a row's VoiceOver
    /// actions), asking first for an app link, and finds the app links in
    /// titles. Tests inject one that records instead of opening.
    var linkOpener: TaskLinkOpener = .system()

    private static let taskDragType = NSPasteboard.PasteboardType("dev.crazytan.TaskMenu.task-drag")

    private let scrollView = NSScrollView()
    private let outlineView = TaskListOutlineView()
    /// The view that takes keyboard focus for the rows (arrow keys, Return),
    /// or nil while the empty state replaces them.
    var rowsFocusView: NSView? { scrollView.isHidden ? nil : outlineView }
    private let emptyStateContainer = NSView()
    private var nodes: [TaskOutlineNode] = []
    private var nodeByKey: [String: TaskOutlineNode] = [:]
    private var nodeByTaskID: [String: TaskOutlineNode] = [:]
    private var completedGroupNode: TaskOutlineNode?
    private var collapsedTaskIDs: Set<String> = []
    private var expandedCompletedSubtaskParentIDs: Set<String> = []
    /// Task currently showing the inline "add subtask" field, if any.
    private var addingSubtaskParentID: String?
    private var isSearching = false
    /// The lists a task can move to, for the context menu.
    private var moveDestinationLists: (TaskItem) -> [TaskList] = { _ in [] }
    /// False while this pane's sort order shows something other than Google
    /// positions, since drop indices would not map back to positions.
    private var canReorder = true
    /// False in a view that shows subtasks as rows of their own, where a new
    /// one would not appear under its parent. The editor still adds them.
    private var allowsAddingSubtasks = true
    /// Whether this pane shows My order bottom to top: drops and Move commands
    /// on top-level rows then map through `taskMovePreviousTaskID`.
    private var rootsReversed = false
    /// The pane's tasks at render time, so the row menu can tell which Move
    /// commands apply without reaching back into `AppState`.
    private var moveCommandTasks: [TaskItem] = []
    /// The tasks of the list a task is in.
    private var siblingTasks: (TaskItem) -> [TaskItem] = { _ in [] }
    /// Set by a Move command: the row that should stay selected once the list
    /// re-renders in its new order.
    private var taskIDToKeepSelected: String?
    /// Where `taskIDToKeepSelected` was before the move, until the render that
    /// shows it elsewhere has scrolled it into view.
    private var placementBeforeMove: TaskMoveDestination?
    /// True inside `render`, whose row changes move the selection by themselves.
    private var isRenderingRows = false
    /// Set by Space and Delete: what to select once their task has left its row.
    private var selectionAfterLeaving: SelectionAfterLeaving?
    private var lastReportedSelection: [TaskItem] = []
    /// The list and filter last rendered: the selection goes with them.
    private var lastSelectionContext: [String] = []
    private var pendingFlashTaskIDs: Set<String> = []
    private var flashingTaskIDs: Set<String> = []
    private var suppressExpansionCallbacks = false
    private var hasRenderedOnce = false
    /// Whether notes show under task titles at all (the setting).
    private var showsNotesPreviews = true
    /// Notes ready to measure, by task ID, so dragging the popover's edge
    /// or typing in the filter doesn't format every note again. Emptied when
    /// the text size or the Markdown setting changes.
    private var notesPreviewMeasures: [String: NotesPreviewMeasure] = [:]
    /// The list and row widths the previews' lines were last fitted to.
    private var fittedPreviewWidths: [CGFloat] = []
    /// Whether previews drop Markdown markers (#42).
    private var formatsMarkdownPreviews = true
    /// The rows' text size, `AppState.taskTextScale` at render time.
    private var textScale: CGFloat = 1
    /// What was typed in the inline subtask field, from a change of text size
    /// until its row is built again. The row can be out of view by then, so
    /// this may wait through several renders; it goes when the field closes.
    private var subtaskDraft: SubtaskComposerDraft?
    /// Identifies the list/search/sort context of the last render; a context
    /// switch (different list, search keystroke, sort or reverse change)
    /// re-renders without row animations.
    private var lastRenderDay: Date?
    /// How many tasks Completed draws; more after each "Show Older".
    private var completedRowsShown = TaskListContentView.completedRowLimit
    private var lastCompletedRowsShown = TaskListContentView.completedRowLimit
    /// The view and filter `completedRowsShown` is for.
    private var lastCompletedContext: [String] = []
    private var drawAgain: (() -> Void)?
    private var lastRenderContextKey = ""

    /// How long a clicked task stays where it is, showing its new circle,
    /// before the list moves it. The change itself is sent at once.
    var settleDelay: TimeInterval = 0.5
    /// Circles shown ahead of the last render, by task ID, while rows settle.
    private var shownCompletion: [String: Bool] = [:]
    /// The open subtasks a click on their parent ticked with it.
    private var childrenTickedWithParent: [String: [TaskItem]] = [:]
    /// Ends the hold; nil when nothing settles.
    private var settleWork: DispatchWorkItem?
    /// The latest render asked for while rows settle.
    private var heldRender: (() -> Void)?
    /// What the last render showed; only the same view is held back.
    private var lastHoldKey: [String] = []
    /// Whether the last `render` took the keyed animated-diff path rather than
    /// a plain reload. Read by tests; rendering never consults it.
    private(set) var lastRenderWasAnimated = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var scrollOffset: NSPoint {
        scrollView.contentView.bounds.origin
    }

    func restoreScrollOffset(_ offset: NSPoint) {
        scrollView.contentView.scroll(to: offset)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    func flashTask(taskID: String) {
        if nodeByTaskID[taskID] != nil {
            applyFlash(taskID: taskID)
        } else {
            pendingFlashTaskIDs.insert(taskID)
        }
    }

    /// Renders `pane`'s tasks (the primary pane when nil) with the app-wide
    /// sort and list set from `appState`.
    func render(
        appState: AppState,
        pane: TaskListPane? = nil,
        showCompleted: Bool,
        expandedCompletedSubtaskParentIDs: Set<String>,
        addingSubtaskParentID: String? = nil
    ) {
        let pane = pane ?? appState.primaryPane
        let completedContext = [pane.selectionID ?? "", pane.searchText]
        if completedContext != lastCompletedContext {
            lastCompletedContext = completedContext
            completedRowsShown = Self.completedRowLimit
        }
        drawAgain = { [weak self, weak appState, weak pane] in
            guard let self, let appState, let pane else { return }
            render(
                appState: appState,
                pane: pane,
                showCompleted: showCompleted,
                expandedCompletedSubtaskParentIDs: expandedCompletedSubtaskParentIDs,
                addingSubtaskParentID: addingSubtaskParentID
            )
        }
        let holdKey = [
            pane.selectionID ?? "",
            pane.searchText,
            pane.sortOrder.rawValue,
            String(pane.isSortReversed),
            pane.collapsedTaskIDs.sorted().joined(separator: ","),
            String(showCompleted),
            expandedCompletedSubtaskParentIDs.sorted().joined(separator: ","),
            addingSubtaskParentID ?? "",
            String(completedRowsShown)
        ]
        // Another list, search, sort or open group shows at once.
        if settleWork != nil, holdKey == lastHoldKey {
            heldRender = drawAgain
            return
        }
        lastHoldKey = holdKey
        let releasedTaskIDs = stopSettling()
        defer { releasedTaskIDs.forEach(reloadRow(forTaskID:)) }

        isRenderingRows = true
        defer { isRenderingRows = false }
        isSearching = pane.isSearching
        canReorder = appState.canReorderTasks(in: pane)
        allowsAddingSubtasks = appState.savedView(in: pane)?.show.isFlat != true
        rootsReversed = pane.isSortReversed
        moveCommandTasks = pane.tasks
        siblingTasks = { [weak appState, weak pane] task in
            guard let appState, let pane else { return [] }
            return appState.siblingTasks(ofTaskID: task.id, in: pane)
        }
        // Collapse state is ignored while searching so matching subtasks stay visible.
        let newCollapsedTaskIDs = isSearching ? [] : pane.collapsedTaskIDs
        self.expandedCompletedSubtaskParentIDs = expandedCompletedSubtaskParentIDs
        self.addingSubtaskParentID = addingSubtaskParentID
        if subtaskDraft?.parentID != addingSubtaskParentID {
            subtaskDraft = nil
        }
        moveDestinationLists = { [weak appState, weak pane] task in
            guard let appState, let pane else { return [] }
            return appState.moveDestinationLists(for: task, in: pane)
        }
        showsNotesPreviews = appState.notesPreviewEnabled
        let newTextScale = CGFloat(appState.taskTextScale)
        if newTextScale != textScale || appState.markdownNotesEnabled != formatsMarkdownPreviews {
            notesPreviewMeasures = [:]
        }
        formatsMarkdownPreviews = appState.markdownNotesEnabled
        let changesTextSize = hasRenderedOnce && newTextScale != textScale
        // Rows say "Today": a popover pinned open can see midnight pass.
        let day = pane.viewDay ?? Calendar.current.startOfDay(for: Date())
        // None of these is something the user did in the list.
        let keepsPlace = changesTextSize || completedRowsShown > lastCompletedRowsShown
            || (hasRenderedOnce && lastRenderDay != nil && lastRenderDay != day)
        lastRenderDay = day
        lastCompletedRowsShown = completedRowsShown
        textScale = newTextScale

        // The previews setting is in the key so turning previews on or off
        // reloads every row (and its height) instead of diffing; so is the
        // text size, and the reverse flag, which reorders every root like a
        // sort change does. The day too: every row may name its date
        // differently. And the older tasks of Completed, 200 at a time.
        let contextKey = [
            pane.selectionID ?? "",
            String(day.timeIntervalSinceReferenceDate),
            pane.searchText,
            String(completedRowsShown),
            pane.sortOrder.rawValue,
            String(pane.isSortReversed),
            String(showsNotesPreviews),
            String(formatsMarkdownPreviews),
            String(appState.taskTextScale)
        ].joined(separator: "|")
        let animated = hasRenderedOnce
            && contextKey == lastRenderContextKey
            && window != nil
            && !emptyStateWillChangeVisibility(appState: appState, pane: pane)
        lastRenderContextKey = contextKey
        lastRenderWasAnimated = animated
        // Rows that are reloaded or change place lose their selection, so it
        // is put back by task, unless this is another list or filter.
        let selectionContext = [pane.selectionID ?? "", pane.searchText]
        let selectedIDs = selectionContext == lastSelectionContext ? selectedTasks.map(\.id) : []
        lastSelectionContext = selectionContext

        if animated {
            applyAnimatedRender(
                appState: appState,
                pane: pane,
                showCompleted: showCompleted,
                newCollapsedTaskIDs: newCollapsedTaskIDs
            )
        } else {
            // The shortcuts work mid-typing, so a new text size keeps the text.
            // With the field's row out of view, an earlier draft still stands.
            if keepsPlace, let draft = subtaskComposerCell?.draft, draft.parentID == addingSubtaskParentID {
                subtaskDraft = draft
            }
            collapsedTaskIDs = newCollapsedTaskIDs
            if !notesPreviewMeasures.isEmpty {
                let taskIDs = Set(pane.tasks.map(\.id))
                notesPreviewMeasures = notesPreviewMeasures.filter { taskIDs.contains($0.key) }
            }
            rebuildNodes(appState: appState, pane: pane, showCompleted: showCompleted)
            outlineView.reloadData()
            restoreExpansionState()
            if keepsPlace {
                scrollSubtaskComposerToVisible()
            }
        }
        selectTasks(withIDs: selectedIDs)
        updateEmptyState(appState: appState, pane: pane)
        applyPendingFlashes()
        reselectMovedTask()
        advanceSelection()
        reportSelection()
        hasRenderedOnce = true
    }

    // MARK: - Settling After A Click

    /// A click on a circle changes it at once, and the row moves after
    /// `settleDelay`. A second click before that undoes the first, with the
    /// subtasks it ticked.
    private func clickCompletion(of task: TaskItem) {
        setCompletion(of: [task], completed: completionTarget(for: [task]))
    }

    /// Space, or the selection's buttons: as a click on each circle. What the
    /// second press within `settleDelay` undoes is what the first one changed,
    /// not the tasks that were already that way.
    func changeCompletion(of tasks: [TaskItem], selectsNeighbor: Bool) {
        let completed = completionTarget(for: tasks)
        var changed = tasks.filter { isShownCompleted($0) != completed }
        // The rows still hold the tasks as they were before the pause.
        let undone = changed.filter { isShownCompleted($0) != $0.isCompleted }
        if !undone.isEmpty { changed = undone }
        guard !changed.isEmpty else { return }
        if undone.isEmpty {
            updateSelection(afterLeaving: tasks, selectsNeighbor: selectsNeighbor)
        } else {
            // They stay where they are, selected.
            selectionAfterLeaving = nil
        }
        setCompletion(of: changed, completed: completed)
        onSelectionChange?(selectedTasks)
    }

    /// Whether `tasks` are to be marked done, or, when all of them are shown
    /// as done already, not done.
    func completionTarget(for tasks: [TaskItem]) -> Bool {
        !tasks.allSatisfy(isShownCompleted)
    }

    private func isShownCompleted(_ task: TaskItem) -> Bool {
        shownCompletion[task.id] ?? task.isCompleted
    }

    private func setCompletion(of tasks: [TaskItem], completed: Bool) {
        var changed = tasks
        for task in tasks {
            let tickedChildren = childrenTickedWithParent.removeValue(forKey: task.id) ?? []
            guard !completed else { continue }
            // One the user has opened again meanwhile is open already.
            changed += tickedChildren.filter { child in
                shownCompletion[child.id] == true && !changed.contains { $0.id == child.id }
            }
        }
        settle(changed, completed: completed)
        if tasks.count == 1 {
            changed.forEach { onSetCompleted?($0, completed) }
        } else {
            onSetSeveralCompleted?(changed, completed)
        }
    }

    /// Shows `tasks` (and, when completing, their open subtasks) with their new
    /// circles, and holds the rows still for `settleDelay` from the last click.
    /// Outside a window nothing is seen, so nothing waits.
    private func settle(_ tasks: [TaskItem], completed: Bool) {
        guard window != nil else { return }
        settleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.finishSettling() }
        settleWork = work
        for task in tasks {
            var changed = [task]
            if completed {
                // `AppState.toggleTask` completes these with their parent.
                // A view may not show them.
                let children = siblingTasks(task).filter {
                    $0.parent == task.id && !(shownCompletion[$0.id] ?? $0.isCompleted)
                }
                childrenTickedWithParent[task.id] = children
                changed += children
            }
            for task in changed {
                shownCompletion[task.id] = completed
                reloadRow(forTaskID: task.id)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + settleDelay, execute: work)
    }

    private func finishSettling() {
        let held = heldRender
        let settledTaskIDs = stopSettling()
        held?()
        // A refused or undone change leaves the tasks as they were, so no
        // render reloads those rows.
        settledTaskIDs.forEach(reloadRow(forTaskID:))
        onSelectionChange?(selectedTasks)
    }

    /// Ends the hold and returns the tasks whose circles follow the model again.
    private func stopSettling() -> [String] {
        settleWork?.cancel()
        settleWork = nil
        heldRender = nil
        childrenTickedWithParent = [:]
        defer { shownCompletion = [:] }
        return Array(shownCompletion.keys)
    }

    /// `entry` with the circle it shows for now.
    private func shownEntry(_ entry: TaskListTaskEntry) -> TaskListTaskEntry {
        guard let completed = shownCompletion[entry.task.id] else { return entry }
        var shown = entry
        shown.task.isCompleted = completed
        return shown
    }

    /// The selected tasks, in row order.
    var selectedTasks: [TaskItem] {
        outlineView.selectedRowIndexes.compactMap { task(atRow: $0) }
    }

    /// Selects those of these tasks that have a row, and nothing else.
    func selectTasks(withIDs ids: [String]) {
        var rows = IndexSet()
        for id in ids {
            guard let node = nodeByTaskID[id] else { continue }
            let row = outlineView.row(forItem: node)
            if row >= 0 { rows.insert(row) }
        }
        guard rows != outlineView.selectedRowIndexes else { return }
        outlineView.selectRowIndexes(rows, byExtendingSelection: false)
    }

    private func reportSelection() {
        let tasks = selectedTasks
        guard tasks != lastReportedSelection else { return }
        lastReportedSelection = tasks
        onSelectionChange?(tasks)
    }

    func task(atRow row: Int) -> TaskItem? {
        (outlineView.item(atRow: row) as? TaskOutlineNode)?.task
    }

    /// The inline subtask field's row, while it is on screen.
    private var subtaskComposerCell: SubtaskComposerCellView? {
        for row in 0..<outlineView.numberOfRows {
            if let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? SubtaskComposerCellView {
                return cell
            }
        }
        return nil
    }

    /// Taller rows above the inline subtask field push it down, out of view
    /// when it was near the bottom.
    private func scrollSubtaskComposerToVisible() {
        for row in 0..<outlineView.numberOfRows {
            if case .subtaskComposer? = (outlineView.item(atRow: row) as? TaskOutlineNode)?.kind {
                outlineView.scrollRowToVisible(row)
                return
            }
        }
    }

    /// After a Move command, re-selects the moved row at its new place, and
    /// scrolls to it in the one render that shows the move. Later renders
    /// (a refresh, a completed task) leave the scroll position alone.
    private func reselectMovedTask() {
        guard let taskID = taskIDToKeepSelected else { return }
        var showsMove = false
        if let placementBeforeMove, taskCurrentPlacement(of: taskID, in: moveCommandTasks) != placementBeforeMove {
            self.placementBeforeMove = nil
            showsMove = true
        }
        guard let node = nodeByTaskID[taskID] else { return }
        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return }
        if outlineView.selectedRow != row {
            outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        if showsMove {
            outlineView.scrollRowToVisible(row)
        }
    }

    /// Tasks about to be completed, reopened, deleted or moved, and the rows
    /// to select once that shows, best first.
    private struct SelectionAfterLeaving {
        /// Whether each was completed, by task ID.
        let wasCompleted: [String: Bool]
        let candidates: [TaskItem]
    }

    /// Call just before changing `tasks`: once they have left their rows, the
    /// next task of the same kind (open or completed) is selected, or else the
    /// one above them, or with `selectsNeighbor` false, nothing. A selection
    /// the user makes first is left alone.
    func updateSelection(afterLeaving tasks: [TaskItem], selectsNeighbor: Bool) {
        let ids = Set(tasks.map(\.id))
        let rows = (0..<outlineView.numberOfRows).filter { task(atRow: $0).map { ids.contains($0.id) } ?? false }
        guard let last = rows.last, let lastTask = task(atRow: last) else { return }
        // Their subtasks go with them.
        let neighbors = (Array((last + 1)..<max(last + 1, outlineView.numberOfRows)) + (0..<last).reversed())
            .compactMap { task(atRow: $0) }
            .filter { other in
                other.isCompleted == lastTask.isCompleted
                    && !ids.contains(other.id)
                    && !(other.parent.map(ids.contains) ?? false)
            }
        selectionAfterLeaving = SelectionAfterLeaving(
            wasCompleted: Dictionary(tasks.map { ($0.id, $0.isCompleted) }, uniquingKeysWith: { first, _ in first }),
            candidates: selectsNeighbor ? neighbors : []
        )
    }

    /// Waits through renders that don't show the change yet: a delete stays on
    /// screen until Google answers.
    private func advanceSelection() {
        guard let leaving = selectionAfterLeaving else { return }
        // Tasks that were already done stay as they are when others are
        // completed, so one that changed is enough: the change shows at once.
        let isUnchanged = leaving.wasCompleted.allSatisfy { id, wasCompleted in
            moveCommandTasks.contains { $0.id == id && $0.isCompleted == wasCompleted }
        }
        guard !isUnchanged else { return }
        selectionAfterLeaving = nil
        for candidate in leaving.candidates {
            guard let node = nodeByTaskID[candidate.id], node.task?.isCompleted == candidate.isCompleted else { continue }
            let row = outlineView.row(forItem: node)
            guard row >= 0 else { continue }
            outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            outlineView.scrollRowToVisible(row)
            return
        }
        outlineView.deselectAll(nil)
    }

    /// Row animations look wrong when the whole list swaps with the empty
    /// state, so those renders fall back to a plain reload.
    private func emptyStateWillChangeVisibility(appState: AppState, pane: TaskListPane) -> Bool {
        let showsNoResults = !pane.tasks.isEmpty
            && pane.isSearching
            && appState.searchFilteredTasks(in: pane).isEmpty
        let willShowEmpty = pane.tasks.isEmpty || showsNoResults
        return willShowEmpty != scrollView.isHidden
    }

    // MARK: - Animated Diff Rendering

    /// Reconciles the outline against the new app state with row animations:
    /// per-parent keyed index diffs inside a begin/endUpdates batch, animated
    /// expand/collapse for disclosure changes, and cell reloads for rows whose
    /// content changed. Falls back to fades when Reduce Motion is on.
    private func applyAnimatedRender(
        appState: AppState,
        pane: TaskListPane,
        showCompleted: Bool,
        newCollapsedTaskIDs: Set<String>
    ) {
        let previousNodeByKey = nodeByKey
        let previousCollapsedTaskIDs = collapsedTaskIDs
        collapsedTaskIDs = newCollapsedTaskIDs

        let previousTopNodes = nodes
        let previousSignatures = previousNodeByKey.mapValues { $0.signature }
        let previousChildren = previousNodeByKey.mapValues { $0.children }

        rebuildNodes(appState: appState, pane: pane, showCompleted: showCompleted, reusingNodesFrom: previousNodeByKey)

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let removeAnimation: NSTableView.AnimationOptions = reduceMotion ? .effectFade : [.slideUp, .effectFade]
        let insertAnimation: NSTableView.AnimationOptions = reduceMotion ? .effectFade : [.slideDown, .effectFade]

        var keptNodes: [TaskOutlineNode] = []
        var insertedNodes: [TaskOutlineNode] = []

        outlineView.beginUpdates()
        applyChildDiffs(
            parent: nil,
            oldChildren: previousTopNodes,
            previousChildrenByKey: previousChildren,
            removeAnimation: removeAnimation,
            insertAnimation: insertAnimation,
            keptNodes: &keptNodes,
            insertedNodes: &insertedNodes
        )
        outlineView.endUpdates()

        // Newly inserted parents start collapsed; expand them to match state
        // without animating (their row just slid in).
        suppressExpansionCallbacks = true
        for node in insertedNodes where !node.children.isEmpty {
            if let task = node.task, collapsedTaskIDs.contains(task.id) {
                outlineView.collapseItem(node)
            } else {
                outlineView.expandItem(node)
            }
        }
        suppressExpansionCallbacks = false

        // Kept parents whose disclosure state changed animate open/closed.
        for node in keptNodes {
            guard let task = node.task, !node.children.isEmpty else { continue }
            let wasCollapsed = previousCollapsedTaskIDs.contains(task.id)
            let isCollapsed = collapsedTaskIDs.contains(task.id)
            guard wasCollapsed != isCollapsed else {
                // A parent that just gained its first child — a first subtask,
                // or the inline subtask composer — is still closed as far as
                // the outline knows, so its new row would stay hidden.
                if !isCollapsed, !outlineView.isItemExpanded(node) {
                    suppressExpansionCallbacks = true
                    outlineView.expandItem(node)
                    suppressExpansionCallbacks = false
                }
                continue
            }
            suppressExpansionCallbacks = true
            NSAnimationContext.runAnimationGroup { context in
                context.duration = reduceMotion ? 0 : 0.22
                if isCollapsed {
                    outlineView.animator().collapseItem(node)
                } else {
                    outlineView.animator().expandItem(node)
                }
            }
            suppressExpansionCallbacks = false
        }

        // Refresh rows whose content changed (titles, notes, counts,
        // chevrons, ...). A notes edit can add or remove the preview line, so
        // their heights are re-read too.
        var changedRows = IndexSet()
        for node in keptNodes where previousSignatures[node.key] != node.signature {
            let row = outlineView.row(forItem: node)
            if row >= 0 {
                changedRows.insert(row)
                outlineView.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
            }
        }
        if !changedRows.isEmpty {
            outlineView.noteHeightOfRows(withIndexesChanged: changedRows)
        }
    }

    /// Emits animated remove/insert batches for one parent's children and
    /// recurses into kept nodes. Removed subtrees vanish with their root row,
    /// and inserted subtrees arrive with theirs, so neither recurses.
    private func applyChildDiffs(
        parent: TaskOutlineNode?,
        oldChildren: [TaskOutlineNode],
        previousChildrenByKey: [String: [TaskOutlineNode]],
        removeAnimation: NSTableView.AnimationOptions,
        insertAnimation: NSTableView.AnimationOptions,
        keptNodes: inout [TaskOutlineNode],
        insertedNodes: inout [TaskOutlineNode]
    ) {
        let newChildren = parent?.children ?? nodes
        let difference = newChildren.map { $0.key }.difference(from: oldChildren.map { $0.key })

        var removedOffsets = IndexSet()
        var insertedKeys = Set<String>()
        var insertedOffsets = IndexSet()
        for change in difference {
            switch change {
            case .remove(let offset, _, _):
                removedOffsets.insert(offset)
            case .insert(let offset, let key, _):
                insertedOffsets.insert(offset)
                insertedKeys.insert(key)
            }
        }
        if !removedOffsets.isEmpty {
            outlineView.removeItems(at: removedOffsets, inParent: parent, withAnimation: removeAnimation)
        }
        if !insertedOffsets.isEmpty {
            outlineView.insertItems(at: insertedOffsets, inParent: parent, withAnimation: insertAnimation)
        }

        for child in newChildren {
            if insertedKeys.contains(child.key) {
                insertedNodes.append(child)
                collectInsertedDescendants(of: child, into: &insertedNodes)
            } else {
                keptNodes.append(child)
                applyChildDiffs(
                    parent: child,
                    oldChildren: previousChildrenByKey[child.key] ?? [],
                    previousChildrenByKey: previousChildrenByKey,
                    removeAnimation: removeAnimation,
                    insertAnimation: insertAnimation,
                    keptNodes: &keptNodes,
                    insertedNodes: &insertedNodes
                )
            }
        }
    }

    private func collectInsertedDescendants(of node: TaskOutlineNode, into insertedNodes: inout [TaskOutlineNode]) {
        for child in node.children {
            insertedNodes.append(child)
            collectInsertedDescendants(of: child, into: &insertedNodes)
        }
    }

    private func setup() {
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.defaultLow, for: .vertical)
        setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        TaskMenuAppKit.configureTaskListScrollIndicators(scrollView)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("task"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.rowSizeStyle = .custom
        outlineView.rowHeight = 34
        outlineView.intercellSpacing = NSSize(width: 0, height: 0)
        outlineView.backgroundColor = .clear
        outlineView.selectionHighlightStyle = .regular
        outlineView.indentationPerLevel = 0
        outlineView.allowsEmptySelection = true
        outlineView.allowsMultipleSelection = true
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.action = #selector(outlineViewClicked)
        outlineView.menuForRow = { [weak self] row in
            self?.contextMenu(forRow: row)
        }
        outlineView.onActivateSelectedRow = { [weak self] in
            // Return opens one task; with several selected it does nothing.
            guard let self, outlineView.numberOfSelectedRows == 1 else { return }
            openTask(atRow: outlineView.selectedRow)
        }
        outlineView.onSelectionCommand = { [weak self] command in
            self?.performSelectionCommand(command) ?? false
        }
        outlineView.onOpenLink = { [weak self] url in
            self?.linkOpener.open(url)
        }
        // A scroll bar can take width from the rows without resizing the list.
        outlineView.onWidthChange = { [weak self] in
            self?.needsLayout = true
        }
        outlineView.onMoveCommand = { [weak self] command in
            self?.performMoveCommand(command)
        }
        outlineView.registerForDraggedTypes([Self.taskDragType])
        outlineView.setDraggingSourceOperationMask(.move, forLocal: true)
        outlineView.setDraggingSourceOperationMask([], forLocal: false)

        scrollView.documentView = outlineView
        addSubview(scrollView)
        TaskMenuAppKit.pin(scrollView, to: self)

        emptyStateContainer.translatesAutoresizingMaskIntoConstraints = false
        emptyStateContainer.isHidden = true
        addSubview(emptyStateContainer)
        TaskMenuAppKit.pin(emptyStateContainer, to: self)
    }

    @objc private func outlineViewClicked() {
        let press = outlineView.takePress()
        let row = outlineView.clickedRow
        guard row >= 0,
              let node = outlineView.item(atRow: row) as? TaskOutlineNode
        else {
            return
        }
        if node.isCompletedGroup {
            onToggleCompletedSection?()
        } else if let parentID = node.completedSubtasksParentID {
            onToggleCompletedSubtasks?(parentID)
        } else if node.task != nil, TaskSelectionRules.opensOnClick(
            modifiers: press.modifiers,
            selectedCount: press.selectedCount
        ) {
            openTask(atRow: row)
        }
    }

    /// Deselects the row before opening so returning from the detail screen
    /// shows no lingering highlight. Arrow keys move the selection without
    /// opening; only clicks and Return-key activation navigate.
    private func openTask(atRow row: Int) {
        guard let node = outlineView.item(atRow: row) as? TaskOutlineNode,
              let task = node.task
        else {
            return
        }
        outlineView.deselectRow(row)
        onOpenTask?(task)
    }

    /// Row context menu. "Add Subtask" is offered only where a subtask can
    /// actually go: an open top-level task, matching Google Tasks' single level
    /// of subtasks and the drag-and-drop nesting rule. "Move to" lists the
    /// other task lists for top-level rows (open or completed); a subtask has
    /// no such item because it cannot leave its parent on its own.
    /// On one of several selected rows, the menu is about all of them.
    func contextMenu(forRow row: Int) -> NSMenu? {
        if hasSeveralSelected, outlineView.isRowSelected(row) {
            return selectionMenu?(selectedTasks)
        }
        guard let node = outlineView.item(atRow: row) as? TaskOutlineNode,
              let entry = node.taskEntry
        else {
            return nil
        }
        let task = entry.task
        let menu = NSMenu()
        menu.autoenablesItems = false
        // `task.parent` as well: a view can show a subtask as a row of its own.
        if entry.section == .active, entry.indentLevel == 0, task.parent == nil, allowsAddingSubtasks {
            menu.addItem(ClosureMenuItem(title: "Add Subtask", symbolName: "plus") { [weak self] in
                self?.onBeginAddSubtask?(task)
            })
        }
        // `task.parent` rather than the indent level, so an orphaned completed
        // subtask (rendered indented under a missing parent) is excluded too.
        let destinations = task.parent == nil ? moveDestinationLists(task) : []
        if !destinations.isEmpty {
            let moveItem = NSMenuItem(title: "Move to", action: nil, keyEquivalent: "")
            moveItem.image = TaskMenuAppKit.symbol("arrow.turn.up.right", pointSize: 13)
            let submenu = NSMenu()
            submenu.autoenablesItems = false
            for list in destinations {
                submenu.addItem(ClosureMenuItem(title: list.title) { [weak self] in
                    self?.onMoveTaskToList?(task, list.id)
                })
            }
            moveItem.submenu = submenu
            menu.addItem(moveItem)
        }
        let moveItems = moveCommandMenuItems(for: entry)
        if !moveItems.isEmpty {
            if !menu.items.isEmpty {
                menu.addItem(.separator())
            }
            moveItems.forEach(menu.addItem)
        }
        if !menu.items.isEmpty {
            menu.addItem(.separator())
        }
        menu.addItem(ClosureMenuItem(title: "Delete", symbolName: "trash") { [weak self] in
            self?.onDeleteTask?(task)
        })
        return menu
    }

    /// The Move group for an open row in My order: Up, Down, Top, Bottom,
    /// then Make Subtask on a top-level row or Move Out of Parent on a
    /// subtask, each dimmed when it cannot apply. Empty when none applies, or
    /// while searching or adding a subtask (hidden rows and the composer make
    /// "the next task" ambiguous, as for dragging).
    private func moveCommandMenuItems(for entry: TaskListTaskEntry) -> [NSMenuItem] {
        guard isMoveCommandAllowed, entry.section == .active else { return [] }
        let task = entry.task
        let nesting: TaskMoveCommand = task.parent == nil ? .makeSubtask : .moveOutOfParent
        let commands: [TaskMoveCommand] = [.up, .down, .top, .bottom, nesting]
        let available = commands.map { canPerform($0, on: task) }
        guard available.contains(true) else { return [] }
        return zip(commands, available).map { command, isAvailable in
            let item = ClosureMenuItem(title: command.title) { [weak self] in
                self?.requestMove(task, command)
            }
            item.keyEquivalent = command.keyEquivalent
            item.keyEquivalentModifierMask = command.keyEquivalentModifierMask
            item.isEnabled = isAvailable
            return item
        }
    }

    private var isMoveCommandAllowed: Bool {
        isDragReorderingAllowed && addingSubtaskParentID == nil
    }

    private var hasSeveralSelected: Bool { outlineView.numberOfSelectedRows > 1 }

    private func canPerform(_ command: TaskMoveCommand, on task: TaskItem) -> Bool {
        taskMoveDestination(for: command, taskID: task.id, in: moveCommandTasks, rootsReversed: rootsReversed) != nil
    }

    private func requestMove(_ task: TaskItem, _ command: TaskMoveCommand) {
        taskIDToKeepSelected = task.id
        placementBeforeMove = taskCurrentPlacement(of: task.id, in: moveCommandTasks)
        onMoveTaskCommand?(task, command)
    }

    /// Applies a Move command's shortcut to the selected row. Returns false,
    /// having done nothing, when no open task row is selected or the command
    /// cannot apply to it.
    @discardableResult
    func performMoveCommand(_ command: TaskMoveCommand) -> Bool {
        guard isMoveCommandAllowed,
              outlineView.numberOfSelectedRows == 1,
              let node = outlineView.item(atRow: outlineView.selectedRow) as? TaskOutlineNode,
              let entry = node.taskEntry,
              entry.section == .active,
              canPerform(command, on: entry.task)
        else {
            return false
        }
        requestMove(entry.task, command)
        return true
    }

    /// Space, Delete and Escape on the selected tasks; false when there is
    /// nothing for the key to do.
    private func performSelectionCommand(_ command: TaskListKeyboardCommands.SelectionCommand) -> Bool {
        let tasks = selectedTasks
        guard !tasks.isEmpty else { return false }
        switch command {
        case .toggleCompletion: changeCompletion(of: tasks, selectsNeighbor: true)
        case .delete: onDeleteSelected?(tasks)
        case .clear:
            // With one task, Escape closes the popover as before.
            guard hasSeveralSelected else { return false }
            outlineView.deselectAll(nil)
        }
        return true
    }

    private func rebuildNodes(
        appState: AppState,
        pane: TaskListPane,
        showCompleted: Bool,
        reusingNodesFrom previousNodeByKey: [String: TaskOutlineNode] = [:]
    ) {
        nodeByKey = [:]
        nodeByTaskID = [:]
        completedGroupNode = nil

        let builder = NodeBuilder(previousNodeByKey: previousNodeByKey)

        if let view = appState.viewWithHeadings(in: pane) {
            nodes = viewNodes(of: view, appState: appState, pane: pane, builder: builder)
            registerNodes(nodes)
            return
        }

        let activeRoots = TaskListPresentation.incompleteRootTasks(from: appState, pane: pane)
        let activeNodes = activeRoots.map {
            makeActiveNode(for: $0, appState: appState, pane: pane, level: 0, builder: builder, parentKey: nil)
        }

        let completedTasks = completedTasksForFinalSection(
            TaskListPresentation.completedSectionSourceTasks(from: appState, pane: pane)
        )
        if completedTasks.isEmpty {
            nodes = activeNodes
            registerNodes(nodes)
            return
        }

        let completedNodes = completedTasks.map { task in
            builder.node(
                kind: .task(TaskListTaskEntry(
                    task: task,
                    indentLevel: task.parent == nil ? 0 : 1,
                    section: .completed,
                    isPending: appState.isPending(taskID: task.id)
                )),
                parentKey: nil
            )
        }
        // The completed section is auto-expanded while searching.
        let isExpanded = showCompleted || isSearching
        let completedGroup = builder.node(
            kind: .completedGroup(
                count: completedTasks.count,
                isExpanded: isExpanded,
                followsOpenTasks: !activeNodes.isEmpty
            ),
            parentKey: nil
        )
        completedGroupNode = completedGroup
        nodes = activeNodes + [completedGroup] + (isExpanded ? completedNodes : [])
        registerNodes(nodes)
    }

    /// A view's rows under their headings: days, or lists. Completed has none.
    private func viewNodes(
        of view: FixedView,
        appState: AppState,
        pane: TaskListPane,
        builder: NodeBuilder
    ) -> [TaskOutlineNode] {
        let now = appState.now
        let allRoots = TaskListPresentation.displayRootTasks(from: appState, pane: pane)
        // Finished tasks add up over the years, and every row takes time.
        let roots = view == .completed ? Array(allRoots.prefix(completedRowsShown)) : allRoots
        let sections = FixedViewHeading.sections(roots) {
            FixedViewHeading.of($0, listID: pane.viewListIDByTaskID[$0.id], in: view, now: now)
        }
        let rows = sections.flatMap { section in
            let title: String? = if case let .list(listID) = section.heading {
                appState.listHeading(forListID: listID)
            } else {
                section.heading?.title(now: now)
            }
            let heading = title.map { builder.node(
                kind: .heading(id: headingID(section.heading), title: $0),
                parentKey: nil
            ) }
            return [heading].compactMap { $0 } + section.items.map {
                makeActiveNode(for: $0, appState: appState, pane: pane, level: 0, builder: builder, parentKey: nil)
            }
        }
        guard roots.count < allRoots.count else { return rows }
        return rows + [builder.node(kind: .showOlder, parentKey: nil)]
    }

    private func showOlder() {
        completedRowsShown += Self.completedRowLimit
        drawAgain?()
    }

    /// The popover closed: Completed starts with the latest again.
    func forgetOlderCompleted() {
        guard completedRowsShown > Self.completedRowLimit else { return }
        completedRowsShown = Self.completedRowLimit
        drawAgain?()
    }

    static let completedRowLimit = 200

    /// Two lists can have the same name, but not the same row.
    private func headingID(_ heading: FixedViewHeading?) -> String {
        switch heading {
        case .list(let listID): "list-\(listID)"
        case .day(let date): "day-\(date.timeIntervalSinceReferenceDate)"
        case .overdue: "overdue"
        case .today: "today"
        case .tomorrow: "tomorrow"
        case nil: "none"
        }
    }

    private func registerNodes(_ topNodes: [TaskOutlineNode]) {
        func register(_ node: TaskOutlineNode) {
            nodeByKey[node.key] = node
            if let task = node.task {
                nodeByTaskID[task.id] = node
            }
            node.children.forEach(register)
        }
        topNodes.forEach(register)
    }

    private func makeActiveNode(
        for task: TaskItem,
        appState: AppState,
        pane: TaskListPane,
        level: Int,
        builder: NodeBuilder,
        parentKey: String?
    ) -> TaskOutlineNode {
        let entry = TaskListTaskEntry(
            task: task,
            indentLevel: level,
            section: task.isCompleted ? .completed : .active,
            isPending: appState.isPending(taskID: task.id),
            listTag: appState.namesListInRow(of: task, in: pane) ? appState.listTag(for: task, in: pane) : nil
        )
        let nodeKey = TaskOutlineNode.key(forTaskID: task.id)
        // While searching, matching completed subtasks render inline instead of
        // behind the completed-subtasks disclosure.
        var children = TaskListPresentation.displaySubtasks(of: task.id, from: appState, pane: pane)
            .filter { isSearching || !$0.isCompleted }
            .map {
                makeActiveNode(for: $0, appState: appState, pane: pane, level: level + 1, builder: builder, parentKey: nodeKey)
            }
        // The composer sits directly under the parent row, which is where a
        // newly created subtask lands: the Tasks API makes it the first child.
        if addingSubtaskParentID == task.id {
            children.insert(
                builder.node(
                    kind: .subtaskComposer(parentID: task.id, indentLevel: level + 1),
                    parentKey: nodeKey
                ),
                at: 0
            )
        }
        let completedSubtasks = isSearching
            ? []
            : completedSubtasksForOpenParent(task.id, tasks: pane.tasks)
        if !completedSubtasks.isEmpty {
            let isExpanded = expandedCompletedSubtaskParentIDs.contains(task.id)
            children.append(builder.node(
                kind: .completedSubtasksGroup(
                    parentID: task.id,
                    count: completedSubtasks.count,
                    isExpanded: isExpanded,
                    indentLevel: level + 1
                ),
                parentKey: nodeKey
            ))
            if isExpanded {
                children.append(contentsOf: completedSubtasks.map { child in
                    builder.node(
                        kind: .task(TaskListTaskEntry(
                            task: child,
                            indentLevel: level + 1,
                            section: .completed,
                            isPending: appState.isPending(taskID: child.id)
                        )),
                        parentKey: nodeKey
                    )
                })
            }
        }
        let node = builder.node(kind: .task(entry), parentKey: parentKey)
        node.children = children
        node.isCollapsed = collapsedTaskIDs.contains(task.id)
        return node
    }

    private func updateEmptyState(appState: AppState, pane: TaskListPane) {
        emptyStateContainer.subviews.forEach { $0.removeFromSuperview() }

        let showsNoResults = !pane.tasks.isEmpty
            && pane.isSearching
            && appState.searchFilteredTasks(in: pane).isEmpty
        let shouldShowEmpty = pane.tasks.isEmpty || showsNoResults
        let wasShowingEmpty = !emptyStateContainer.isHidden
        emptyStateContainer.isHidden = !shouldShowEmpty
        scrollView.isHidden = shouldShowEmpty

        // Crossfade when the list and the empty state swap places.
        if shouldShowEmpty != wasShowingEmpty, hasRenderedOnce, window != nil {
            let incoming: NSView = shouldShowEmpty ? emptyStateContainer : scrollView
            incoming.alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                incoming.animator().alphaValue = 1
            }
        }
        guard shouldShowEmpty else { return }

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        emptyStateContainer.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: emptyStateContainer.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: emptyStateContainer.centerYAnchor)
        ])

        if showsNoResults {
            let image = NSImageView(image: TaskMenuAppKit.symbol("magnifyingglass", pointSize: 28, weight: .thin) ?? NSImage())
            image.contentTintColor = .tertiaryLabelColor
            stack.addArrangedSubview(image)
            stack.addArrangedSubview(TaskMenuAppKit.label(
                "No results",
                font: .systemFont(ofSize: 13 * textScale),
                color: .secondaryLabelColor
            ))
        } else if pane.isLoading {
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.setAccessibilityLabel("Loading tasks")
            spinner.startAnimation(nil)
            stack.addArrangedSubview(spinner)
        } else {
            let image = NSImageView(image: TaskMenuAppKit.symbol("checklist.unchecked", pointSize: 30, weight: .thin) ?? NSImage())
            image.contentTintColor = .tertiaryLabelColor
            stack.addArrangedSubview(image)
            stack.addArrangedSubview(TaskMenuAppKit.label(
                emptyMessage(for: appState.savedView(in: pane)?.show),
                font: .systemFont(ofSize: 13 * textScale),
                color: .secondaryLabelColor
            ))
        }
    }

    private func emptyMessage(for filter: SavedViewFilter?) -> String {
        switch filter {
        case .dueToday: "Nothing scheduled for today"
        case .scheduled: "No scheduled tasks"
        case .completed: "No completed tasks"
        case .all, .open, nil: "No open tasks"
        }
    }

    private func restoreExpansionState() {
        suppressExpansionCallbacks = true
        defer { suppressExpansionCallbacks = false }

        for node in nodeByTaskID.values where !node.children.isEmpty {
            if let task = node.task, collapsedTaskIDs.contains(task.id) {
                outlineView.collapseItem(node)
            } else {
                outlineView.expandItem(node)
            }
        }

        if let completedGroupNode {
            outlineView.reloadItem(completedGroupNode)
        }
    }

    private func applyPendingFlashes() {
        guard !pendingFlashTaskIDs.isEmpty else { return }
        for taskID in pendingFlashTaskIDs where nodeByTaskID[taskID] != nil {
            pendingFlashTaskIDs.remove(taskID)
            applyFlash(taskID: taskID)
        }
    }

    private func applyFlash(taskID: String) {
        flashingTaskIDs.insert(taskID)
        reloadRow(forTaskID: taskID)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self else { return }
            self.flashingTaskIDs.remove(taskID)
            self.reloadRow(forTaskID: taskID)
        }
    }

    private func reloadRow(forTaskID taskID: String) {
        guard let node = nodeByTaskID[taskID] else { return }
        let row = outlineView.row(forItem: node)
        if row >= 0 {
            outlineView.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
        }
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if let node = item as? TaskOutlineNode {
            return node.children.count
        }
        return nodes.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if let node = item as? TaskOutlineNode {
            return node.children[index]
        }
        return nodes[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? TaskOutlineNode else { return false }
        return !node.children.isEmpty
    }

    // MARK: - Notes Preview Lines

    /// Most preview lines a row may take: more in a wider list, none with the
    /// setting off.
    private var notesPreviewMaxLines: Int {
        showsNotesPreviews ? TaskRowNotesPreviewLayout.maxLines(listWidth: bounds.width) : 0
    }

    private var notesPreviewCharacterLimit: Int {
        notesPreviewMaxLines > 1 ? taskNotesWrappedPreviewCharacterLimit : taskNotesPreviewCharacterLimit
    }

    /// Preview lines of one row: what its notes need, up to the maximum. A
    /// list's name starts them, and takes a line of its own without notes.
    private func notesPreviewLines(for entry: TaskListTaskEntry) -> Int {
        let maxLines = notesPreviewMaxLines
        let lines = TaskRowNotesPreviewLayout.lineCount(for: entry.task, maxLines: maxLines)
        guard lines > 1, let measure = notesPreviewMeasure(for: entry) else {
            return entry.listTag == nil ? min(lines, 1) : 1
        }
        return TaskRowNotesPreviewLayout.wrappedLineCount(
            measure.text,
            singleLineWidth: measure.singleLineWidth,
            width: outlineView.bounds.width
                - TaskOutlineTaskCellView.titleLeading(indentLevel: entry.indentLevel, textScale: textScale)
                - TaskListRowLayout.taskTrailingInset
                - TaskRowNotesPreviewLayout.labelPadding,
            maxLines: maxLines
        )
    }

    private func notesPreviewMeasure(for entry: TaskListTaskEntry) -> NotesPreviewMeasure? {
        let task = entry.task
        if let measure = notesPreviewMeasures[task.id], measure.notes == task.notes, measure.listTag == entry.listTag {
            return measure
        }
        guard let text = TaskOutlineTaskCellView.notesPreviewText(
            for: task,
            listTag: entry.listTag,
            formatsMarkdown: formatsMarkdownPreviews,
            textScale: textScale,
            characterLimit: taskNotesWrappedPreviewCharacterLimit
        ) else { return nil }
        let measure = NotesPreviewMeasure(
            notes: task.notes, listTag: entry.listTag, text: text, singleLineWidth: text.size().width
        )
        notesPreviewMeasures[task.id] = measure
        return measure
    }

    override func layout() {
        super.layout()
        fitNotesPreviewsToWidth()
    }

    /// Gives each row the lines its notes need at the new width. Only rows
    /// whose lines change are touched, so an open subtask field keeps its text.
    private func fitNotesPreviewsToWidth() {
        let widths = [bounds.width, outlineView.bounds.width]
        guard hasRenderedOnce, showsNotesPreviews, widths != fittedPreviewWidths else { return }
        fittedPreviewWidths = widths

        var resizedRows = IndexSet()
        var staleRows = IndexSet()
        for row in 0..<outlineView.numberOfRows {
            guard let node = outlineView.item(atRow: row) as? TaskOutlineNode,
                  case .task(let entry) = node.kind,
                  taskHasNotesPreview(entry.task)
            else { continue }
            let lines = notesPreviewLines(for: entry)
            let height = TaskRowNotesPreviewLayout.rowHeight(previewLines: lines, scale: textScale)
            if abs(outlineView.rect(ofRow: row).height - height) > 0.5 {
                resizedRows.insert(row)
            }
            if let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? TaskOutlineTaskCellView,
               cell.notesPreviewLines != lines || cell.notesPreviewCharacterLimit != notesPreviewCharacterLimit {
                staleRows.insert(row)
            }
        }
        if !staleRows.isEmpty {
            outlineView.reloadData(forRowIndexes: staleRows, columnIndexes: IndexSet(integer: 0))
        }
        guard !resizedRows.isEmpty else { return }

        // In a scrolled list, the row at the top stays there while the rows
        // above it change height. Near the end, shorter rows may no longer
        // fill the view below it, so the list stops at its end instead.
        let visible = outlineView.visibleRect
        let topRow = outlineView.rows(in: visible).location
        let topOffset = visible.minY - outlineView.rect(ofRow: topRow).minY
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            outlineView.noteHeightOfRows(withIndexesChanged: resizedRows)
        }
        if visible.minY > 0 {
            // Brings the list's own height up to date with its rows.
            outlineView.tile()
            let clipView = scrollView.contentView
            var target = clipView.bounds
            target.origin = NSPoint(x: visible.minX, y: outlineView.rect(ofRow: topRow).minY + topOffset)
            restoreScrollOffset(clipView.constrainBoundsRect(target).origin)
        }
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        guard let node = item as? TaskOutlineNode else { return 34 }
        switch node.kind {
        case .completedGroup:
            return (TaskListRowLayout.completedGroupRowHeight * textScale).rounded()
        case .completedSubtasksGroup:
            return (TaskListRowLayout.completedSubtasksGroupRowHeight * textScale).rounded()
        case .subtaskComposer:
            return (TaskListRowLayout.subtaskComposerRowHeight * textScale).rounded()
        case .heading, .showOlder:
            return (TaskListRowLayout.headingRowHeight * textScale).rounded()
        case .task(let entry):
            return TaskRowNotesPreviewLayout.rowHeight(
                previewLines: notesPreviewLines(for: entry),
                scale: textScale
            )
        }
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        guard let node = item as? TaskOutlineNode else { return false }
        return node.task != nil
    }

    func outlineViewItemWillExpand(_ notification: Notification) {
        guard !suppressExpansionCallbacks,
              let node = notification.userInfo?["NSObject"] as? TaskOutlineNode
        else {
            return
        }
        if node.isCompletedGroup {
            onToggleCompletedSection?()
        } else if let task = node.task, !isSearching {
            onToggleCollapsed?(task.id)
        }
    }

    func outlineViewItemWillCollapse(_ notification: Notification) {
        guard !suppressExpansionCallbacks,
              let node = notification.userInfo?["NSObject"] as? TaskOutlineNode
        else {
            return
        }
        if node.isCompletedGroup {
            onToggleCompletedSection?()
        } else if let task = node.task, !isSearching {
            onToggleCollapsed?(task.id)
        }
    }

    /// A selection the user makes ends the "keep the moved row selected" rule,
    /// and stands instead of the neighbor Space or Delete would select.
    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isRenderingRows else { return }
        selectionAfterLeaving = nil
        reportSelection()
        guard let taskID = taskIDToKeepSelected else { return }
        if selectedTasks.map(\.id) != [taskID] {
            taskIDToKeepSelected = nil
            placementBeforeMove = nil
        }
    }

    // MARK: - Drag And Drop

    /// Search hides rows (drop indices skip them) and non-position sorts show
    /// an order that has nothing to do with positions, so neither can reorder.
    private var isDragReorderingAllowed: Bool {
        !isSearching && canReorder
    }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        // The composer row sits among a parent's children without being one of
        // its task siblings, so drop indices would be off by one under it.
        // Reordering during a half-typed subtask is not worth that math.
        guard isDragReorderingAllowed,
              addingSubtaskParentID == nil,
              let node = item as? TaskOutlineNode,
              let entry = node.taskEntry,
              entry.section == .active,
              // One task at a time: several could not all land in one place.
              !(hasSeveralSelected && outlineView.isRowSelected(outlineView.row(forItem: node)))
        else {
            return nil
        }
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(entry.task.id, forType: Self.taskDragType)
        return pasteboardItem
    }

    func outlineView(
        _ outlineView: NSOutlineView,
        validateDrop info: NSDraggingInfo,
        proposedItem item: Any?,
        proposedChildIndex index: Int
    ) -> NSDragOperation {
        guard let draggedNode = draggedNode(from: info) else { return [] }
        // Keep the row-highlight feedback for drop-on-row nesting.
        if index == NSOutlineViewDropOnItemIndex,
           let node = item as? TaskOutlineNode,
           isDragReorderingAllowed,
           draggedNode.taskEntry?.section == .active,
           canDrop(draggedNode, under: node) {
            return .move
        }
        guard let target = resolveDropTarget(
            item: item,
            childIndex: index,
            draggedNode: draggedNode,
            location: outlineView.convert(info.draggingLocation, from: nil)
        ) else {
            return []
        }
        outlineView.setDropItem(target.parentNode, dropChildIndex: target.childIndex)
        return .move
    }

    func outlineView(
        _ outlineView: NSOutlineView,
        acceptDrop info: NSDraggingInfo,
        item: Any?,
        childIndex index: Int
    ) -> Bool {
        guard let draggedNode = draggedNode(from: info),
              let draggedTask = draggedNode.task,
              let target = resolveDropTarget(
                item: item,
                childIndex: index,
                draggedNode: draggedNode,
                location: outlineView.convert(info.draggingLocation, from: nil)
              )
        else {
            return false
        }

        // The dragged row is still in the sibling list at this point, so a drop
        // directly below itself resolves to previous == itself: a no-op.
        // Reversed My order shows top-level rows bottom to top, so the
        // Google-order previous sibling is the row below the gap there.
        let siblingIDs = activeSiblingNodes(under: target.parentNode).compactMap { $0.task?.id }
        let previousTaskID = taskMovePreviousTaskID(
            visibleSiblingIDs: siblingIDs,
            insertionIndex: target.childIndex,
            reversed: rootsReversed && target.parentNode == nil
        )
        guard previousTaskID != draggedTask.id else { return false }

        onMoveTask?(draggedTask, target.parentNode?.task?.id, previousTaskID)
        return true
    }

    private struct TaskDropTarget {
        /// Destination parent node; nil is the top level.
        let parentNode: TaskOutlineNode?
        /// Insertion index within the destination's active sibling nodes.
        let childIndex: Int
    }

    private func draggedNode(from info: NSDraggingInfo) -> TaskOutlineNode? {
        guard let taskID = info.draggingPasteboard.string(forType: Self.taskDragType) else { return nil }
        return nodeByTaskID[taskID]
    }

    /// Incomplete task nodes under the given parent (or the top level), i.e.
    /// the sibling group a drag can reorder. Completed rows and the completed
    /// disclosure groups always render after them and are excluded.
    private func activeSiblingNodes(under parentNode: TaskOutlineNode?) -> [TaskOutlineNode] {
        let candidates = parentNode?.children ?? nodes
        return Array(candidates.prefix(while: { $0.taskEntry?.section == .active }))
    }

    private func resolveDropTarget(
        item: Any?,
        childIndex: Int,
        draggedNode: TaskOutlineNode,
        location: NSPoint
    ) -> TaskDropTarget? {
        guard isDragReorderingAllowed, draggedNode.taskEntry?.section == .active else { return nil }

        if let node = item as? TaskOutlineNode {
            guard canDrop(draggedNode, under: node) else { return nil }
            let siblingCount = activeSiblingNodes(under: node).count
            // Dropping on the row itself nests the task as the last subtask.
            let resolvedIndex = childIndex == NSOutlineViewDropOnItemIndex
                ? siblingCount
                : min(childIndex, siblingCount)
            return TaskDropTarget(parentNode: node, childIndex: resolvedIndex)
        }

        guard item == nil else { return nil }
        let rootSiblings = activeSiblingNodes(under: nil)
        // Drops on empty space or below the completed section land at the end
        // of the top-level active tasks.
        let resolvedIndex = childIndex == NSOutlineViewDropOnItemIndex
            ? rootSiblings.count
            : min(childIndex, rootSiblings.count)

        // With outline indentation disabled, the gap between an expanded
        // parent row and its first child is proposed as a root drop even
        // though the insertion line shows the first-subtask position; treat it
        // as one. Root placement after the parent stays reachable through the
        // gap below the parent's last visible child.
        if resolvedIndex > 0 {
            let parentCandidate = rootSiblings[resolvedIndex - 1]
            if !parentCandidate.children.isEmpty,
               outlineView.isItemExpanded(parentCandidate),
               isLocation(location, directlyBelowRowOf: parentCandidate),
               canDrop(draggedNode, under: parentCandidate) {
                return TaskDropTarget(parentNode: parentCandidate, childIndex: 0)
            }
        }

        return TaskDropTarget(parentNode: nil, childIndex: resolvedIndex)
    }

    private func isLocation(_ location: NSPoint, directlyBelowRowOf node: TaskOutlineNode) -> Bool {
        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return false }
        let rowRect = outlineView.rect(ofRow: row)
        return location.y <= rowRect.maxY + rowRect.height / 2
    }

    /// Whether the dragged task may become a child of `parentNode`. Reordering
    /// under the current parent is always allowed; re-parenting is limited to
    /// leaf tasks nesting under top-level tasks, matching Google Tasks' single
    /// level of subtasks.
    private func canDrop(_ draggedNode: TaskOutlineNode, under parentNode: TaskOutlineNode) -> Bool {
        guard let parentEntry = parentNode.taskEntry,
              parentEntry.section == .active,
              parentNode !== draggedNode,
              !isNode(parentNode, inSubtreeOf: draggedNode)
        else {
            return false
        }
        if draggedNode.task?.parent == parentEntry.task.id {
            return true
        }
        return parentEntry.indentLevel == 0 && draggedNode.children.isEmpty
    }

    private func isNode(_ node: TaskOutlineNode, inSubtreeOf ancestor: TaskOutlineNode) -> Bool {
        ancestor.children.contains { child in
            child === node || isNode(node, inSubtreeOf: child)
        }
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? TaskOutlineNode else { return nil }

        switch node.kind {
        case .completedGroup(let count, let isExpanded, let followsOpenTasks):
            let row = CompletedGroupCellView(
                count: count,
                isExpanded: isExpanded,
                showsSeparator: followsOpenTasks,
                centerYOffset: followsOpenTasks ? 3 : 0,
                textScale: textScale
            )
            row.onToggle = { [weak self] in
                self?.onToggleCompletedSection?()
            }
            return row
        case .completedSubtasksGroup(let parentID, let count, let isExpanded, let indentLevel):
            let row = CompletedGroupCellView(
                count: count,
                isExpanded: isExpanded,
                indentLevel: indentLevel,
                showsSeparator: false,
                leadingOffset: TaskListRowLayout.completedSubtasksDisclosureLeadingOffset,
                centerYOffset: 0,
                expandedDescription: "Hide completed subtasks",
                collapsedDescription: "Show completed subtasks",
                textScale: textScale
            )
            row.onToggle = { [weak self] in
                self?.onToggleCompletedSubtasks?(parentID)
            }
            return row
        case .subtaskComposer(let parentID, let indentLevel):
            let draft = subtaskDraft?.parentID == parentID ? subtaskDraft : typedSubtasks[parentID].map {
                // Opened again: the caret goes after what was typed.
                SubtaskComposerDraft(
                    parentID: parentID, text: $0, selection: NSRange(location: ($0 as NSString).length, length: 0)
                )
            }
            subtaskDraft = nil
            let row = SubtaskComposerCellView(
                parentID: parentID,
                indentLevel: indentLevel,
                draft: draft,
                textScale: textScale
            )
            let takesFocus = draft.map { $0.selection != nil } ?? true
            row.onChange = { [weak self] text in
                self?.typedSubtasks[parentID] = text.isEmpty ? nil : text
            }
            row.confirmDiscard = { [weak self] question, discard in
                self?.confirmDiscard(question, discard)
            }
            row.onCommit = { [weak self] title in
                self?.onAddSubtask?(title, parentID)
            }
            row.onCancel = { [weak self] in
                self?.onCancelAddSubtask?()
            }
            if takesFocus {
                row.focusField()
            }
            return row
        case .heading(_, let title):
            return TaskHeadingCellView(title: title, textScale: textScale)
        case .showOlder:
            return ShowOlderCellView(textScale: textScale) { [weak self] in self?.showOlder() }
        case .task(let entry):
            let row = TaskOutlineTaskCellView(
                entry: shownEntry(entry),
                isFlashing: entry.section == .active && flashingTaskIDs.contains(entry.task.id),
                hasChildren: !node.children.isEmpty,
                isCollapsed: collapsedTaskIDs.contains(entry.task.id),
                notesPreviewLines: notesPreviewLines(for: entry),
                notesPreviewCharacterLimit: notesPreviewCharacterLimit,
                showsNotes: showsNotesPreviews,
                formatsMarkdown: formatsMarkdownPreviews,
                textScale: textScale,
                appLinkResolver: linkOpener.appResolver
            )
            row.onToggle = { [weak self] in
                self?.clickCompletion(of: entry.task)
            }
            row.onToggleCollapse = { [weak self] in
                guard let self, !self.isSearching else { return }
                self.onToggleCollapsed?(entry.task.id)
            }
            row.onOpenLink = { [weak self] url in
                self?.linkOpener.open(url)
            }
            return row
        }
    }
}

/// A task's notes as its row shows them, with their width on one line.
private struct NotesPreviewMeasure {
    let notes: String?
    let listTag: String?
    let text: NSAttributedString
    let singleLineWidth: CGFloat
}

/// Creates outline nodes for a render pass, reusing the previous render's
/// instances for unchanged keys so `NSOutlineView` keeps item identity across
/// animated diffs. A node is only reused under its previous parent; a task
/// that moved to a different parent gets a fresh instance so one batch never
/// removes and reinserts the same object.
@MainActor
private final class NodeBuilder {
    private let previousNodeByKey: [String: TaskOutlineNode]

    init(previousNodeByKey: [String: TaskOutlineNode]) {
        self.previousNodeByKey = previousNodeByKey
    }

    func node(kind: TaskOutlineNode.Kind, parentKey: String?) -> TaskOutlineNode {
        let key = TaskOutlineNode.key(for: kind)
        if let existing = previousNodeByKey[key], existing.parentKey == parentKey {
            existing.kind = kind
            existing.children = []
            existing.isCollapsed = false
            return existing
        }
        return TaskOutlineNode(kind: kind, parentKey: parentKey)
    }
}

@MainActor
private final class TaskOutlineNode: NSObject {
    enum Kind {
        /// `followsOpenTasks` is false when the group is the list's first row,
        /// which then draws no separator: the line above the list is right there.
        case completedGroup(count: Int, isExpanded: Bool, followsOpenTasks: Bool)
        case completedSubtasksGroup(parentID: String, count: Int, isExpanded: Bool, indentLevel: Int)
        case subtaskComposer(parentID: String, indentLevel: Int)
        /// The day or list over the rows that follow, in a view.
        case heading(id: String, title: String)
        /// The button after the last task Completed draws.
        case showOlder
        case task(TaskListTaskEntry)
    }

    var kind: Kind
    var children: [TaskOutlineNode]
    var isCollapsed = false
    let parentKey: String?

    init(kind: Kind, children: [TaskOutlineNode] = [], parentKey: String? = nil) {
        self.kind = kind
        self.children = children
        self.parentKey = parentKey
    }

    static func key(forTaskID taskID: String) -> String {
        "task:\(taskID)"
    }

    static func key(for kind: Kind) -> String {
        switch kind {
        case .completedGroup:
            return "completed-group"
        case .completedSubtasksGroup(let parentID, _, _, _):
            return "completed-subtasks:\(parentID)"
        case .subtaskComposer(let parentID, _):
            return "subtask-composer:\(parentID)"
        case .heading(let id, _):
            return "heading:\(id)"
        case .showOlder:
            return "showOlder"
        case .task(let entry):
            return key(forTaskID: entry.task.id)
        }
    }

    var key: String {
        Self.key(for: kind)
    }

    /// Cheap description of everything the row's cell renders; kept rows
    /// reload when it changes between renders.
    var signature: String {
        switch kind {
        case .completedGroup(let count, let isExpanded, let followsOpenTasks):
            return "group|\(count)|\(isExpanded)|\(followsOpenTasks)"
        case .completedSubtasksGroup(let parentID, let count, let isExpanded, let indentLevel):
            return "subgroup|\(parentID)|\(count)|\(isExpanded)|\(indentLevel)"
        case .subtaskComposer(let parentID, let indentLevel):
            // Deliberately free of task state: reloading this row would rebuild
            // the field and drop whatever the user has typed.
            return "composer|\(parentID)|\(indentLevel)"
        case .heading(_, let title):
            return "heading|\(title)"
        case .showOlder:
            return "showOlder"
        case .task(let entry):
            let due = entry.task.due ?? ""
            let deadline = entry.task.deadlineDate.map { "\($0.timeIntervalSinceReferenceDate)" } ?? ""
            // The raw notes, not the collapsed preview: the preview's tooltip
            // shows them with their line breaks, so an edit that only moves
            // line breaks still has to reload the row.
            let notes = entry.task.notes ?? ""
            return "task|\(entry.task.title)|\(notes)|\(entry.task.isCompleted)|\(due)|\(deadline)|\(entry.indentLevel)|\(entry.section)|\(children.isEmpty)|\(isCollapsed)|\(entry.isPending)|\(entry.listTag ?? "")"
        }
    }

    var task: TaskItem? {
        taskEntry?.task
    }

    var taskEntry: TaskListTaskEntry? {
        if case .task(let entry) = kind {
            return entry
        }
        return nil
    }

    var isCompletedGroup: Bool {
        if case .completedGroup = kind {
            return true
        }
        return false
    }

    var completedSubtasksParentID: String? {
        if case .completedSubtasksGroup(let parentID, _, _, _) = kind {
            return parentID
        }
        return nil
    }
}

@MainActor
private final class CompletedGroupCellView: NSTableCellView {
    var onToggle: (() -> Void)?

    init(
        count: Int,
        isExpanded: Bool,
        indentLevel: Int = 0,
        showsSeparator: Bool = true,
        leadingOffset: CGFloat = 0,
        centerYOffset: CGFloat = 3,
        expandedDescription: String = "Hide completed tasks",
        collapsedDescription: String = "Show completed tasks",
        textScale: CGFloat = 1
    ) {
        super.init(frame: .zero)
        setup(
            count: count,
            isExpanded: isExpanded,
            indentLevel: indentLevel,
            showsSeparator: showsSeparator,
            leadingOffset: leadingOffset,
            centerYOffset: centerYOffset,
            expandedDescription: expandedDescription,
            collapsedDescription: collapsedDescription,
            textScale: textScale
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup(
        count: Int,
        isExpanded: Bool,
        indentLevel: Int,
        showsSeparator: Bool,
        leadingOffset: CGFloat,
        centerYOffset: CGFloat,
        expandedDescription: String,
        collapsedDescription: String,
        textScale: CGFloat
    ) {
        wantsLayer = true
        layer?.borderWidth = 0
        let leading = TaskListRowLayout.leadingInset + CGFloat(indentLevel) * TaskMenuMetrics.taskIndentWidth + leadingOffset

        let headerStack = NSStackView()
        headerStack.orientation = .horizontal
        headerStack.alignment = .centerY
        headerStack.spacing = TaskListRowLayout.disclosureSpacing
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(headerStack)

        let chevron = TaskMenuActionButton(
            symbolName: isExpanded ? "chevron.down" : "chevron.right",
            pointSize: 9,
            weight: .semibold,
            accessibilityDescription: isExpanded ? expandedDescription : collapsedDescription
        ) { [weak self] in
            self?.onToggle?()
        }
        NSLayoutConstraint.activate([
            chevron.widthAnchor.constraint(equalToConstant: TaskListRowLayout.disclosureSlotSize),
            chevron.heightAnchor.constraint(equalToConstant: TaskListRowLayout.disclosureSlotSize)
        ])
        headerStack.addArrangedSubview(chevron)

        let label = TaskMenuAppKit.label(
            "Completed · \(count)",
            font: .systemFont(ofSize: 12 * textScale),
            color: .secondaryLabelColor
        )
        headerStack.addArrangedSubview(label)

        var constraints = [
            headerStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: leading),
            headerStack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: centerYOffset)
        ]

        if showsSeparator {
            let separator = NSBox()
            separator.boxType = .separator
            separator.translatesAutoresizingMaskIntoConstraints = false
            addSubview(separator)
            constraints.append(contentsOf: [
                separator.leadingAnchor.constraint(equalTo: leadingAnchor, constant: leading),
                separator.trailingAnchor.constraint(equalTo: trailingAnchor),
                separator.topAnchor.constraint(equalTo: topAnchor, constant: 2)
            ])
        }

        NSLayoutConstraint.activate(constraints)
    }
}

/// A day or a list over the tasks that follow it in a view.
@MainActor
private final class TaskHeadingCellView: NSTableCellView {
    init(title: String, textScale: CGFloat = 1) {
        super.init(frame: .zero)
        let label = TaskMenuAppKit.label(
            title,
            font: .systemFont(ofSize: 11 * textScale, weight: .semibold),
            color: .secondaryLabelColor
        )
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = title
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4 * textScale)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// "Show Older" under the finished tasks Completed draws.
@MainActor
private final class ShowOlderCellView: NSTableCellView {
    private let onPress: () -> Void

    init(textScale: CGFloat, onPress: @escaping () -> Void) {
        self.onPress = onPress
        super.init(frame: .zero)
        let button = NSButton(title: "Show Older", target: self, action: #selector(press))
        button.isBordered = false
        button.font = .systemFont(ofSize: 12 * textScale)
        button.contentTintColor = .controlAccentColor
        button.setAccessibilityLabel("Show older tasks")
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: centerXAnchor),
            button.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func press() { onPress() }
}

/// What the inline subtask field holds while its row is reloaded at another
/// text size. No selection means it did not have focus.
private struct SubtaskComposerDraft {
    /// The task the subtask is for: the text must not show under another one.
    let parentID: String
    let text: String
    let selection: NSRange?
}

/// Inline "add subtask" row shown under a parent task. Enter creates the
/// subtask and keeps the field open for the next one; an empty Enter or Escape
/// closes it, Escape after asking when something is typed.
@MainActor
private final class SubtaskComposerCellView: NSTableCellView {
    var onChange: ((String) -> Void)?
    var confirmDiscard: AlertService.ConfirmDiscard = { _, discard in discard() }
    var onCommit: ((String) -> Void)?
    var onCancel: (() -> Void)?

    private let field = TaskMenuTextField(placeholder: "Add subtask")

    private let parentID: String
    private let textScale: CGFloat

    /// The selection to restore the first time the field takes focus.
    private var pendingSelection: NSRange?

    /// What has been typed so far, and the caret while the field has focus or
    /// is about to get it back.
    var draft: SubtaskComposerDraft {
        let editor = field.currentEditor()
        return SubtaskComposerDraft(
            parentID: parentID,
            text: editor?.string ?? field.stringValue,
            selection: editor?.selectedRange ?? pendingSelection
        )
    }

    init(parentID: String, indentLevel: Int, draft: SubtaskComposerDraft? = nil, textScale: CGFloat = 1) {
        self.parentID = parentID
        pendingSelection = draft?.selection
        self.textScale = textScale
        super.init(frame: .zero)
        setup(indentLevel: indentLevel)
        field.stringValue = draft?.text ?? ""
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Deferred so the row is in the window before it claims first responder.
    /// Re-entering an active editing session would select the existing text.
    func focusField() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            if let editor = self.field.currentEditor(), window.firstResponder === editor {
                return
            }
            window.makeFirstResponder(self.field)
            // Focusing selects a kept draft; the next key must not replace it.
            if let selection = self.pendingSelection {
                self.pendingSelection = nil
                self.field.currentEditor()?.selectedRange = selection
            }
        }
    }

    /// Mirrors `TaskOutlineTaskCellView`'s leading columns so the plus lines up
    /// with the subtask circles and the field with the subtask titles.
    private func setup(indentLevel: Int) {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 9
        addSubview(stack)
        TaskMenuAppKit.pin(
            stack,
            to: self,
            insets: NSEdgeInsets(
                top: 4,
                left: TaskListRowLayout.leadingInset + CGFloat(indentLevel) * TaskMenuMetrics.taskIndentWidth,
                bottom: 4,
                right: 14
            )
        )

        let disclosureSlot = NSView()
        disclosureSlot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            disclosureSlot.widthAnchor.constraint(equalToConstant: TaskListRowLayout.disclosureSlotSize)
        ])
        stack.addArrangedSubview(disclosureSlot)
        stack.setCustomSpacing(TaskListRowLayout.disclosureSpacing, after: disclosureSlot)

        let plus = NSImageView(image: TaskMenuAppKit.symbol("plus", pointSize: 12 * textScale, weight: .medium) ?? NSImage())
        plus.contentTintColor = .tertiaryLabelColor
        plus.setAccessibilityElement(false)
        plus.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([plus.widthAnchor.constraint(equalToConstant: 26 * textScale)])
        stack.addArrangedSubview(plus)

        field.font = .systemFont(ofSize: 12.5 * textScale)
        field.setAccessibilityLabel("Add subtask")
        field.onCommit = { [weak self] _ in
            self?.commit()
        }
        field.onChange = { [weak self] text in
            self?.onChange?(text)
        }
        field.onEscape = { [weak self] in
            self?.cancel()
        }
        stack.addArrangedSubview(field)
    }

    private func cancel() {
        guard !field.stringValue.allSatisfy(\.isWhitespace) else {
            onCancel?()
            return
        }
        confirmDiscard(.discardSubtask) { [weak self] in
            self?.onChange?("")
            self?.onCancel?()
        }
    }

    private func commit() {
        let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            onCancel?()
            return
        }
        field.stringValue = ""
        onChange?("")
        onCommit?(title)
        // Return ends the field's editing session, so first responder has to be
        // taken back or the next Return reaches the outline view and opens a row.
        focusField()
    }
}

@MainActor
private final class TaskOutlineTaskCellView: NSTableCellView {
    var onToggle: (() -> Void)?
    var onToggleCollapse: (() -> Void)?
    var onOpenLink: ((URL) -> Void)?

    private let entry: TaskListTaskEntry
    private weak var checkButton: NSButton?
    var isToggleEnabled: Bool { checkButton?.isEnabled ?? false }
    private let isFlashing: Bool
    private let hasChildren: Bool
    private let isCollapsed: Bool
    let notesPreviewLines: Int
    let notesPreviewCharacterLimit: Int
    /// Off, the line under the title only names the list.
    private let showsNotes: Bool
    private let formatsMarkdown: Bool
    private let textScale: CGFloat
    private let appLinkResolver: TaskAppLinkResolver

    /// What keeps a color of its own, with that color: on the blue of a
    /// selected row it takes the selected text's instead.
    private var coloredParts: [(color: NSColor, apply: (NSColor) -> Void)] = []
    /// Titles with links and notes, whose colors AppKit leaves alone there.
    private var linkedLabels: [(label: NSTextField, text: NSAttributedString)] = []

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            guard backgroundStyle != oldValue else { return }
            let isOnSelection = backgroundStyle == .emphasized
            for part in coloredParts {
                part.apply(isOnSelection ? .alternateSelectedControlTextColor : part.color)
            }
            for (label, text) in linkedLabels {
                label.attributedStringValue = isOnSelection ? TaskLinkText.onSelection(text) : text
            }
        }
    }

    private func setColor(_ color: NSColor, _ apply: @escaping (NSColor) -> Void) {
        apply(color)
        coloredParts.append((color, apply))
    }

    init(
        entry: TaskListTaskEntry,
        isFlashing: Bool,
        hasChildren: Bool,
        isCollapsed: Bool,
        notesPreviewLines: Int = 0,
        notesPreviewCharacterLimit: Int = taskNotesPreviewCharacterLimit,
        showsNotes: Bool = true,
        formatsMarkdown: Bool = false,
        textScale: CGFloat = 1,
        appLinkResolver: TaskAppLinkResolver = .system
    ) {
        self.textScale = textScale
        self.formatsMarkdown = formatsMarkdown
        self.appLinkResolver = appLinkResolver
        self.entry = entry
        self.isFlashing = isFlashing
        self.hasChildren = hasChildren
        self.isCollapsed = isCollapsed
        self.notesPreviewLines = notesPreviewLines
        self.notesPreviewCharacterLimit = notesPreviewCharacterLimit
        self.showsNotes = showsNotes
        super.init(frame: .zero)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        wantsLayer = true
        layer?.backgroundColor = isFlashing
            ? NSColor.controlAccentColor.withAlphaComponent(0.11).cgColor
            : NSColor.clear.cgColor

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = TaskListRowLayout.columnSpacing
        addSubview(stack)
        let insets = NSEdgeInsets(
            top: 5 * textScale,
            left: TaskListRowLayout.leadingInset + CGFloat(entry.indentLevel) * TaskMenuMetrics.taskIndentWidth,
            bottom: 5 * textScale,
            right: TaskListRowLayout.taskTrailingInset
        )
        let preview = notesPreviewLines > 0
            ? Self.notesPreviewText(
                for: entry.task,
                listTag: entry.listTag,
                showsNotes: showsNotes,
                formatsMarkdown: formatsMarkdown,
                textScale: textScale,
                characterLimit: notesPreviewCharacterLimit
            )
            : nil
        if preview == nil {
            TaskMenuAppKit.pin(stack, to: self, insets: insets)
        } else {
            // The title line keeps the height it has without a preview; the
            // preview hangs below it.
            stack.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: insets.left),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -insets.right),
                stack.topAnchor.constraint(equalTo: topAnchor, constant: insets.top),
                stack.heightAnchor.constraint(
                    equalToConstant: TaskRowNotesPreviewLayout.rowHeight(previewLines: 0, scale: textScale)
                        - insets.top - insets.bottom
                )
            ])
        }

        let disclosureSlot = makeDisclosureSlot()
        stack.addArrangedSubview(disclosureSlot)
        stack.setCustomSpacing(TaskListRowLayout.disclosureSpacing, after: disclosureSlot)

        let checkButton = TaskMenuActionButton(
            symbolName: entry.task.isCompleted ? "checkmark.circle.fill" : "circle",
            pointSize: (entry.indentLevel > 0 ? 16 : 18) * textScale,
            weight: .regular,
            accessibilityDescription: entry.task.isCompleted
                ? "Mark \(entry.task.title) incomplete"
                : "Mark \(entry.task.title) complete"
        ) { [weak self] in
            self?.onToggle?()
        }
        setColor(entry.task.isCompleted ? .controlAccentColor : .secondaryLabelColor) { [weak checkButton] in
            checkButton?.contentTintColor = $0
        }
        self.checkButton = checkButton
        checkButton.refusesFirstResponder = true
        checkButton.usesPointingHandCursor = true
        NSLayoutConstraint.activate([
            checkButton.widthAnchor.constraint(equalToConstant: TaskListRowLayout.toggleWidth * textScale),
            checkButton.heightAnchor.constraint(lessThanOrEqualToConstant: 24 * textScale)
        ])
        stack.addArrangedSubview(checkButton)

        let titleFont = NSFont.systemFont(ofSize: (entry.indentLevel > 0 ? 12.5 : 13) * textScale)
        let titleColor: NSColor = entry.task.isCompleted ? .tertiaryLabelColor : .labelColor
        let title = TaskTitleLinkLabel(wrappingLabelWithString: entry.task.title)
        title.font = titleFont
        title.textColor = titleColor
        title.maximumNumberOfLines = 1
        title.lineBreakMode = .byTruncatingTail
        title.translatesAutoresizingMaskIntoConstraints = false
        title.attributedStringValue = TaskLinkText.attributedTitle(
            entry.task.title,
            font: titleFont,
            color: titleColor,
            isCompleted: entry.task.isCompleted,
            appResolver: appLinkResolver
        )
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // Truncated titles stay recoverable on hover.
        title.rowToolTip = entry.task.title
        stack.addArrangedSubview(title)
        // Links in the title open on click (see `TaskListOutlineView`); for
        // VoiceOver each one is also a custom action on the row.
        let links = taskTextLinks(in: entry.task.title, appResolver: appLinkResolver)
        if !links.isEmpty {
            linkedLabels.append((title, title.attributedStringValue))
            setAccessibilityCustomActions(links.map { link in
                NSAccessibilityCustomAction(name: "Open \(link.url.absoluteString)") { [weak self] in
                    self?.onOpenLink?(link.url)
                    return self != nil
                }
            })
        }
        stack.addArrangedSubview(TaskMenuAppKit.spacer())

        if let dates = TaskRowDateLabel(task: entry.task) {
            stack.addArrangedSubview(dateView(dates))
        }

        if entry.isPending {
            // A queued edit of this task has not reached Google yet.
            let marker = NSImageView(
                image: TaskMenuAppKit.symbol(PendingEditPresentation.pendingMarkerSymbol, pointSize: 11 * textScale) ?? NSImage()
            )
            setColor(.secondaryLabelColor) { [weak marker] in marker?.contentTintColor = $0 }
            marker.setAccessibilityLabel(PendingEditPresentation.pendingMarkerLabel)
            marker.toolTip = PendingEditPresentation.pendingMarkerLabel
            marker.setContentCompressionResistancePriority(.required, for: .horizontal)
            stack.addArrangedSubview(marker)
        }

        if let preview {
            addNotesPreview(preview, below: stack, alignedWith: title, trailingInset: insets.right)
        }
    }

    /// The text under the title: the list's name in a view that mixes lists,
    /// then the notes, Markdown-formatted when that setting is on (#42),
    /// otherwise with whitespace collapsed.
    static func notesPreviewText(
        for task: TaskItem,
        listTag: String? = nil,
        showsNotes: Bool = true,
        formatsMarkdown: Bool,
        textScale: CGFloat,
        characterLimit: Int
    ) -> NSAttributedString? {
        let color: NSColor = task.isCompleted ? .tertiaryLabelColor : .secondaryLabelColor
        let font = NSFont.systemFont(ofSize: TaskRowNotesPreviewLayout.fontSize * textScale)
        let notes = showsNotes
            ? notesText(for: task, formatsMarkdown: formatsMarkdown, font: font, color: color, characterLimit: characterLimit)
            : nil
        guard let listTag else { return notes }
        let text = NSMutableAttributedString(
            string: listTag, attributes: [.font: font, .foregroundColor: color]
        )
        if let notes {
            text.append(NSAttributedString(string: "  –  ", attributes: [.font: font, .foregroundColor: color]))
            text.append(notes)
        }
        return text
    }

    private static func notesText(
        for task: TaskItem,
        formatsMarkdown: Bool,
        font: NSFont,
        color: NSColor,
        characterLimit: Int
    ) -> NSAttributedString? {
        if formatsMarkdown, let notes = task.notes {
            return MarkdownNotesRenderer.preview(notes, font: font, color: color, limit: characterLimit)
        }
        return taskNotesPreview(for: task, limit: characterLimit).map {
            NSAttributedString(string: $0, attributes: [.font: font, .foregroundColor: color])
        }
    }

    /// Where the title and the notes under it start.
    static func titleLeading(indentLevel: Int, textScale: CGFloat) -> CGFloat {
        TaskListRowLayout.leadingInset
            + CGFloat(indentLevel) * TaskMenuMetrics.taskIndentWidth
            + TaskListRowLayout.disclosureSlotSize
            + TaskListRowLayout.disclosureSpacing
            + TaskListRowLayout.toggleWidth * textScale
            + TaskListRowLayout.columnSpacing
    }

    /// Grey notes under the title, dimmed further on completed tasks like
    /// their struck-through title. Hovering shows the notes in full.
    private func addNotesPreview(
        _ text: NSAttributedString,
        below titleLine: NSView,
        alignedWith title: NSView,
        trailingInset: CGFloat
    ) {
        let label = TaskMenuAppKit.label(
            text.string,
            font: .systemFont(ofSize: TaskRowNotesPreviewLayout.fontSize * textScale),
            color: entry.task.isCompleted ? .tertiaryLabelColor : .secondaryLabelColor,
            lines: notesPreviewLines
        )
        let styled = NSMutableAttributedString(attributedString: text)
        let paragraph = NSMutableParagraphStyle()
        // Truncating here would keep the text on one line; the cell ends the
        // last of several lines with "…".
        paragraph.lineBreakMode = notesPreviewLines > 1 ? .byWordWrapping : .byTruncatingTail
        label.cell?.truncatesLastVisibleLine = true
        styled.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: styled.length))
        label.attributedStringValue = styled
        linkedLabels.append((label, styled))
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let notes = showsNotes ? entry.task.notes?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        label.toolTip = [entry.listTag, notes].compactMap { $0 }.joined(separator: "\n")
        label.setAccessibilityLabel(entry.listTag == nil ? "Notes: \(text.string)" : "List: \(text.string)")
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(
                equalTo: titleLine.bottomAnchor,
                constant: -TaskRowNotesPreviewLayout.titleOverlap * textScale
            ),
            label.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -trailingInset)
        ])
        if notesPreviewLines > 1 {
            // Fixed, as the label can't tell its height before it has a width.
            // The extra keeps rounding from dropping the last line, and lies in
            // the row's bottom inset.
            label.heightAnchor.constraint(
                equalToConstant: (CGFloat(notesPreviewLines) * TaskRowNotesPreviewLayout.lineHeight + 3) * textScale
            ).isActive = true
        }
    }

    private func makeDisclosureSlot() -> NSView {
        let slot = NSView()
        slot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            slot.widthAnchor.constraint(equalToConstant: TaskListRowLayout.disclosureSlotSize),
            slot.heightAnchor.constraint(equalToConstant: TaskListRowLayout.disclosureSlotSize)
        ])
        guard hasChildren else { return slot }

        let chevron = TaskMenuActionButton(
            symbolName: isCollapsed ? "chevron.right" : "chevron.down",
            pointSize: 9,
            weight: .semibold,
            accessibilityDescription: isCollapsed
                ? "Expand subtasks of \(entry.task.title)"
                : "Collapse subtasks of \(entry.task.title)"
        ) { [weak self] in
            self?.onToggleCollapse?()
        }
        slot.addSubview(chevron)
        NSLayoutConstraint.activate([
            chevron.centerXAnchor.constraint(equalTo: slot.centerXAnchor),
            chevron.centerYAnchor.constraint(equalTo: slot.centerYAnchor),
            chevron.widthAnchor.constraint(equalToConstant: TaskListRowLayout.disclosureSlotSize),
            chevron.heightAnchor.constraint(equalToConstant: TaskListRowLayout.disclosureSlotSize)
        ])
        return slot
    }

    /// The row's date, after a flag when the task has a deadline.
    private func dateView(_ dates: TaskRowDateLabel) -> NSView {
        let label = TaskMenuAppKit.label(
            dates.text,
            font: .systemFont(ofSize: 11 * textScale),
            color: color(for: dates.tone)
        )
        label.identifier = NSUserInterfaceItemIdentifier("rowDate")
        setColor(color(for: dates.tone)) { [weak label] in label?.textColor = $0 }
        // A long title is cut off before the date is.
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        guard let flagTone = dates.flagTone else { return label }

        let flag = NSImageView()
        flag.image = NSImage(systemSymbolName: "flag.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9 * textScale, weight: .regular))
        flag.identifier = NSUserInterfaceItemIdentifier("deadlineFlag")
        setColor(color(for: flagTone)) { [weak flag] in flag?.contentTintColor = $0 }
        // The label speaks for both dates.
        flag.setAccessibilityElement(false)
        flag.toolTip = dates.fullDescription
        label.toolTip = dates.fullDescription
        label.setAccessibilityLabel(
            dates.fullDescription?.replacingOccurrences(of: "\n", with: ", ")
        )

        let stack = NSStackView(views: [flag, label])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 3
        stack.setHuggingPriority(.required, for: .horizontal)
        return stack
    }

    private func color(for tone: TaskRowDateLabel.Tone) -> NSColor {
        switch tone {
        case .normal: .secondaryLabelColor
        case .dueToday: .controlAccentColor
        case .deadlineSoon: Self.deadlineSoonColor
        case .overdue: .systemRed
        }
    }

    /// System orange is too pale for 11 pt text on a light background.
    private static let deadlineSoonColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? .systemOrange
            : NSColor(srgbRed: 0.72, green: 0.35, blue: 0, alpha: 1)
    }
}

/// What a press that started on title-link text turns into, decided one
/// tracking event at a time.
enum TaskTitleLinkPress: Equatable {
    case openLink
    case beginRowDrag
    case keepTracking

    /// How far (in points, either axis) the pointer may wander before a press
    /// on a link counts as a drag rather than a click.
    static let dragThreshold: CGFloat = 4

    static func outcome(
        of type: NSEvent.EventType,
        at location: NSPoint,
        pressedAt start: NSPoint
    ) -> TaskTitleLinkPress {
        let moved = abs(location.x - start.x) > dragThreshold
            || abs(location.y - start.y) > dragThreshold
        switch type {
        case .leftMouseDragged:
            return moved ? .beginRowDrag : .keepTracking
        case .leftMouseUp:
            return .openLink
        default:
            return .keepTracking
        }
    }
}

extension TaskMoveCommand {
    private static let upArrowKeyCode: UInt16 = 126
    private static let downArrowKeyCode: UInt16 = 125

    /// The command a key press asks for: ⌥⌘↑/↓ move one step, ⇧⌥⌘↑/↓ to the
    /// top or bottom, ⌘] nests and ⌘[ un-nests (as in Reminders). Nil for
    /// any other press, including plain arrows that move the selection.
    init?(keyCode: UInt16, characters: String, modifierFlags: NSEvent.ModifierFlags) {
        let flags = modifierFlags.intersection([.command, .option, .shift, .control])
        switch keyCode {
        case Self.upArrowKeyCode where flags == [.option, .command]: self = .up
        case Self.downArrowKeyCode where flags == [.option, .command]: self = .down
        case Self.upArrowKeyCode where flags == [.shift, .option, .command]: self = .top
        case Self.downArrowKeyCode where flags == [.shift, .option, .command]: self = .bottom
        default:
            guard flags == .command else { return nil }
            switch characters {
            case "]": self = .makeSubtask
            case "[": self = .moveOutOfParent
            default: return nil
            }
        }
    }

    /// Shown beside the context-menu item.
    var keyEquivalent: String {
        switch self {
        case .up, .top: String(Character(UnicodeScalar(NSUpArrowFunctionKey) ?? " "))
        case .down, .bottom: String(Character(UnicodeScalar(NSDownArrowFunctionKey) ?? " "))
        case .makeSubtask: "]"
        case .moveOutOfParent: "["
        }
    }

    var keyEquivalentModifierMask: NSEvent.ModifierFlags {
        switch self {
        case .up, .down: [.option, .command]
        case .top, .bottom: [.shift, .option, .command]
        case .makeSubtask, .moveOutOfParent: [.command]
        }
    }
}

/// Keys that act on the selected task rows.
enum TaskListKeyboardCommands {
    enum SelectionCommand: Equatable {
        /// Space: mark the task done, or not done.
        case toggleCompletion
        /// Delete or Forward Delete: delete the task, after asking.
        case delete
        /// Escape: select nothing.
        case clear
    }

    private static let spaceKeyCode: UInt16 = 49
    private static let deleteKeyCode: UInt16 = 51
    private static let forwardDeleteKeyCode: UInt16 = 117
    private static let escapeKeyCode: UInt16 = 53

    /// The plain keys only: with ⌘, ⌥, ⌃ or ⇧ they are something else's.
    static func selectionCommand(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) -> SelectionCommand? {
        guard modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]) else { return nil }
        return switch keyCode {
        case spaceKeyCode: .toggleCompletion
        case deleteKeyCode, forwardDeleteKeyCode: .delete
        case escapeKeyCode: .clear
        default: nil
        }
    }

    private static let returnKeyCode: UInt16 = 36
    private static let keypadEnterKeyCode: UInt16 = 76

    static func isActivationKeyCode(_ keyCode: UInt16) -> Bool {
        keyCode == returnKeyCode || keyCode == keypadEnterKeyCode
    }
}

/// Internal (not private) so tests can check how a press is routed.
@MainActor
final class TaskListOutlineView: NSOutlineView {
    var menuForRow: ((Int) -> NSMenu?)?
    var onActivateSelectedRow: (() -> Void)?
    /// Space, Delete or Escape; returns whether it did something.
    var onSelectionCommand: ((TaskListKeyboardCommands.SelectionCommand) -> Bool)?
    /// A Move shortcut was pressed. The key is used up whatever this does.
    var onMoveCommand: ((TaskMoveCommand) -> Void)?
    var onOpenLink: ((URL) -> Void)?
    var onWidthChange: (() -> Void)?
    /// The modifier keys, and how many rows were selected, as the mouse went
    /// down for the click being handled.
    private var pressModifiers: NSEvent.ModifierFlags = []
    private var selectedCountAtPress = 0

    /// The press behind the action being handled, which uses it up.
    func takePress() -> (modifiers: NSEvent.ModifierFlags, selectedCount: Int) {
        defer { clearPress() }
        return (pressModifiers, selectedCountAtPress)
    }

    private func clearPress() {
        pressModifiers = []
        selectedCountAtPress = 0
    }

    /// Test seam: where the link-press tracking loop reads its next mouse
    /// event. Nil in the app, which reads the window's event queue.
    var linkTrackingEventSource: (() -> NSEvent?)?
    /// Test seam: what happens when a press is handed to `NSOutlineView`
    /// (a click off a link, a modified click, or a link press that turned
    /// into a drag). Nil in the app, which calls `super.mouseDown`.
    var outlineMouseDownOverride: ((NSEvent) -> Void)?

    /// A plain press on a link in a task title is tracked here instead of in
    /// `super`: a release without movement opens the link (no selection, no
    /// row action), and moving past `TaskTitleLinkPress.dragThreshold` hands
    /// the press to `super` so the row drag (reorder) still starts. Later
    /// clicks of a double-click on the link are swallowed so the row action
    /// does not open the task editor. Modified clicks and clicks elsewhere on
    /// the row go straight to `super`.
    override func mouseDown(with event: NSEvent) {
        // Kept for the click's action: by the time it is sent, AppKit has
        // selected the clicked row alone.
        pressModifiers = event.modifierFlags
        selectedCountAtPress = numberOfSelectedRows
        defer {
            // A click on one of several selected rows is sent later, once it
            // can't become a double-click: `takePress` clears it then.
            if selectedCountAtPress <= 1 { clearPress() }
        }
        guard let url = linkURL(for: event) else {
            handToOutline(event)
            return
        }
        guard event.clickCount == 1 else { return }
        trackLinkPress(opening: url, mouseDown: event)
    }

    /// `NSOutlineView.mouseDown` runs its own tracking loop and only starts a
    /// row drag from inside it, so the decision has to be made before calling
    /// `super`. Once the press turns into a drag, the drag event that crossed
    /// the threshold is put back at the front of the queue and `super` is
    /// called with the original mouse-down: its loop then sees the same
    /// down/drag sequence it would have seen without this override, and
    /// starts the drag through the data source's `pasteboardWriterForItem`
    /// exactly as for any other press on the row.
    private func trackLinkPress(opening url: URL, mouseDown: NSEvent) {
        guard let window else { return }
        let nextEvent: () -> NSEvent? = linkTrackingEventSource ?? {
            window.nextEvent(
                matching: [.leftMouseUp, .leftMouseDragged],
                until: .distantFuture,
                inMode: .eventTracking,
                dequeue: true
            )
        }
        while let next = nextEvent() {
            switch TaskTitleLinkPress.outcome(
                of: next.type,
                at: next.locationInWindow,
                pressedAt: mouseDown.locationInWindow
            ) {
            case .openLink:
                onOpenLink?(url)
                return
            case .beginRowDrag:
                if let outlineMouseDownOverride {
                    outlineMouseDownOverride(mouseDown)
                } else {
                    window.postEvent(next, atStart: true)
                    super.mouseDown(with: mouseDown)
                }
                return
            case .keepTracking:
                continue
            }
        }
    }

    private func handToOutline(_ event: NSEvent) {
        if let outlineMouseDownOverride {
            outlineMouseDownOverride(event)
        } else {
            super.mouseDown(with: event)
        }
    }

    /// The link under a click without command, shift, option, or control, if
    /// any. The click count is not checked here; `mouseDown` decides what a
    /// repeated click does.
    func linkURL(for event: NSEvent) -> URL? {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard modifiers.isDisjoint(with: [.command, .shift, .option, .control]) else {
            return nil
        }
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        guard row >= 0,
              let cell = view(atColumn: 0, row: row, makeIfNecessary: false),
              let label = Self.titleLinkLabel(in: cell)
        else {
            return nil
        }
        return label.linkURL(at: label.convert(event.locationInWindow, from: nil))
    }

    private static func titleLinkLabel(in view: NSView) -> TaskTitleLinkLabel? {
        if let label = view as? TaskTitleLinkLabel {
            return label
        }
        for subview in view.subviews {
            if let label = titleLinkLabel(in: subview) {
                return label
            }
        }
        return nil
    }

    override func keyDown(with event: NSEvent) {
        if TaskListKeyboardCommands.isActivationKeyCode(event.keyCode), selectedRow >= 0 {
            onActivateSelectedRow?()
            return
        }
        if let command = TaskListKeyboardCommands.selectionCommand(
            keyCode: event.keyCode,
            modifierFlags: event.modifierFlags
        ) {
            // Held down, Space would go down the list completing everything,
            // and Escape would close the popover after clearing.
            if event.isARepeat || onSelectionCommand?(command) == true { return }
        }
        if handleMoveShortcut(event) { return }
        super.keyDown(with: event)
    }

    /// ⌘-shortcuts arrive here before `keyDown`; take the Move ones while the
    /// list has focus so no menu equivalent claims them first.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, handleMoveShortcut(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// Whether `event` is a Move shortcut. It is then used up even when the
    /// command does nothing (last row, another sort, no selection): passed on,
    /// `NSOutlineView` reads ⌥⌘↓ as a plain arrow key and selects another
    /// row, which the next press would move.
    private func handleMoveShortcut(_ event: NSEvent) -> Bool {
        guard let command = TaskMoveCommand(
            keyCode: event.keyCode,
            characters: event.charactersIgnoringModifiers ?? "",
            modifierFlags: event.modifierFlags
        ) else { return false }
        onMoveCommand?(command)
        return true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        guard row >= 0 else { return nil }
        return menuForRow?(row)
    }

    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        let frame = super.frameOfCell(atColumn: column, row: row)
        return NSRect(x: 0, y: frame.origin.y, width: bounds.width, height: frame.height)
    }

    /// The cells may have been placed before the outline got its new width, and
    /// would keep the old one: in a narrower list, their dates would be cut off.
    override func setFrameSize(_ newSize: NSSize) {
        let oldWidth = frame.width
        super.setFrameSize(newSize)
        guard frame.width != oldWidth else { return }
        enumerateAvailableRowViews { rowView, _ in
            (rowView.view(atColumn: 0) as? NSView)?.frame.size.width = self.bounds.width
        }
        onWidthChange?()
    }

    /// Rows draw their own disclosure chevron, so the built-in outline cell is
    /// hidden by giving it an empty frame. Suppressing it through
    /// `outlineView(_:shouldShowOutlineCellForItem:)` instead would also make
    /// `NSOutlineView` refuse `expandItem`/`collapseItem` for those items, which
    /// leaves the chevron unable to show or hide subtask rows.
    override func frameOfOutlineCell(atRow row: Int) -> NSRect {
        .zero
    }
}
