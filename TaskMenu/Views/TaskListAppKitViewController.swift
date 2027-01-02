import AppKit

/// One task-list pane: list picker, filter, quick add, task list, and the
/// pushed task editor. The popover instantiates one per visible pane, each
/// rendering its own `TaskListPane` and passing that pane to every `AppState`
/// mutation, so two panes never touch each other's list.
@MainActor
final class TaskListAppKitViewController: NSViewController {
    private let appState: AppState
    private let pane: TaskListPane
    private let onOpenSettings: () -> Void
    private let onOpenSupport: () -> Void
    /// The one-time thank-you card, while it is on screen.
    private var supportCardView: SupportCardView?
    private let onRequestClose: () -> Void
    private let appStateObserver = TaskMenuAppStateObserver()
    private var dayChangeObserver: (any NSObjectProtocol)?
    /// A task Google refused after this pane moved to another list: it goes
    /// back in the add field once its own list is shown again.
    private var refusedDraft: (selectionID: String?, draft: TaskQuickAddDraft)?

    private var showCompleted = false
    private var expandedCompletedSubtaskParentIDs: Set<String> = []
    /// Task whose inline "add subtask" field is open, from the row context menu.
    private var addingSubtaskParentID: String?
    /// Whether the header shows the inline new-list field instead of the picker.
    private var isComposingNewList = false
    /// The list the header's inline rename field was opened for, nil while
    /// there is none. The field closes when the pane stops showing that list.
    private var renamingListID: String?
    /// The delete question on screen: its alert, and the list it is about.
    private var deleteQuestion: (alertID: AlertService.ID, listID: String)?
    /// Set while the task count is fetched before asking, so a second
    /// request does not start another fetch; cleared to drop the request.
    private var deletionRequestID: UUID?

    private let containerView = NSView()
    private let listPageView = NSStackView()
    private let headerView = TaskListHeaderView()

    var paneID: TaskListPaneID { pane.id }

    // For tests: what the quick-add field, refresh button and rows offer.
    var quickAddPlaceholder: String { quickAddView.placeholder }
    var isQuickAddEnabled: Bool { quickAddView.isFieldEnabled }
    var isRefreshButtonEnabled: Bool { headerView.isRefreshEnabled }
    var completionTogglesEnabled: [Bool] { contentView.completionTogglesEnabled }
    func canOpenTasks() -> Bool { contentView.canOpenTasks }
    /// The header's pin, for tests.
    var isPinShownOn: Bool { headerView.isPinned }
    func pressPin() { headerView.pressPin() }
    /// Presses the header's Refresh button, as a click would.
    func pressRefreshButton() { headerView.pressRefresh() }
    /// The list picker's menu as it would pop up now.
    var listPickerMenu: NSMenu? { headerView.listPickerMenu }
    private let searchBarView = TaskSearchBarView()
    private let quickAddView = TaskQuickAddView()
    private let quickAddSeparator = TaskMenuAppKit.separator()
    var isQuickAddHidden: Bool { quickAddView.isHidden }
    /// Takes the add field's place while several tasks are selected.
    private let selectionBar = TaskSelectionBar()
    private let bottomSlot = NSView()
    /// Completed, or a view from the settings list with none of its lists
    /// here: no add field.
    private var takesNoTasks: Bool { pane.selectedViewID != nil && appState.addTargetList(in: pane) == nil }
    private let contentView = TaskListContentView()

    /// Internal (read-only) so tests can drive the editor push and pop.
    private(set) var detailController: TaskDetailAppKitViewController?
    /// A subtask's editor opened from `detailController`'s subtask section.
    /// It sits over the task editor, which stays alive (hidden) underneath so
    /// its unsaved edits survive the round trip.
    private(set) var subtaskDetailController: TaskDetailAppKitViewController?
    private var detailPageView: NSView?
    private var listLeadingConstraint: NSLayoutConstraint?
    private var detailLeadingConstraint: NSLayoutConstraint?
    private var detailContentLeadingConstraint: NSLayoutConstraint?
    private var subtaskPageView: NSView?
    private var subtaskLeadingConstraint: NSLayoutConstraint?
    /// Internal (read-only) so tests can see a slide in progress.
    private(set) var isTransitioningDetail = false
    /// Dismissals asked for while a slide ran, run in order once it ends.
    /// Each re-checks that its editor is still the open one, so one whose
    /// editor has gone meanwhile does nothing.
    private var pendingDismissals: [@MainActor () -> Void] = []
    /// Internal (read-only) so tests can tell how many dismissals wait.
    var pendingDismissalCount: Int { pendingDismissals.count }
    /// Whether to skip slide motion. Tests replace it; the app follows the
    /// Reduce Motion accessibility setting.
    var prefersReducedMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// Runs one navigation slide: applies `changes` over `duration` and calls
    /// `completion` when it ends. `changes(true)` goes through `animator()`
    /// proxies, which only move while the screen is drawing; `changes(false)`
    /// moves at once. Tests replace this to finish slides on demand, so they
    /// also pass with the screen locked.
    var runDetailSlide: @MainActor (
        _ duration: TimeInterval,
        _ changes: @escaping @MainActor (_ animated: Bool) -> Void,
        _ completion: @escaping @MainActor () -> Void
    ) -> Void = TaskListAppKitViewController.animateDetailSlide
    private var hasPresentedCaptureDetail = false
    /// What had focus on the list page when the editor was pushed, given
    /// focus back when the editor closes while focus is inside it.
    private weak var listFocusBeforeDetail: NSView?

    /// How far the list page parallax-slides behind an incoming detail page.
    private static let listParallaxFactor: CGFloat = 0.3
    private static let detailTransitionDuration: TimeInterval = 0.28

    init(
        appState: AppState,
        pane: TaskListPane,
        onOpenSettings: @escaping () -> Void,
        onOpenSupport: @escaping () -> Void = {},
        onRequestClose: @escaping () -> Void
    ) {
        self.appState = appState
        self.pane = pane
        self.onOpenSettings = onOpenSettings
        self.onOpenSupport = onOpenSupport
        self.onRequestClose = onRequestClose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        MainActor.assumeIsolated {
            appStateObserver.invalidate()
            if let dayChangeObserver {
                NotificationCenter.default.removeObserver(dayChangeObserver)
            }
        }
    }

    override func loadView() {
        containerView.translatesAutoresizingMaskIntoConstraints = false
        // The push/pop slide animates layer-backed frames; without an explicit
        // layer here the transition snaps instead of sliding.
        containerView.wantsLayer = true
        // Pages slide in from one width to the right and aside to the left.
        // With two panes, those overhangs would cover the other pane.
        containerView.clipsToBounds = true
        view = containerView
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        configureControls()
        buildListPage()
        renderListScreen()
        observeAppState()
        observeDayChanges()
    }

    /// Only the primary pane takes focus; otherwise the last pane to appear
    /// would steal it.
    override func viewDidAppear() {
        super.viewDidAppear()
        let lastFocus = focusWhenHidden
        focusWhenHidden = nil
        guard pane.id == .primary || lastFocus != nil else { return }
        guard lastFocus != nil || openEditor != nil else {
            focusAddField()
            return
        }
        // Queued like the add field's focus, so a second list that had it
        // takes it after the first.
        DispatchQueue.main.async { [weak self] in
            guard let self, lastFocus?.restore() != true else { return }
            if let openEditor {
                // Its root, as when it opens.
                view.window?.makeFirstResponder(openEditor.view)
            } else {
                focusAddField()
            }
        }
    }

    /// The editor on top, if one is open.
    var openEditor: TaskDetailAppKitViewController? { subtaskDetailController ?? detailController }

    /// Where the keyboard was in the editor or the add field as this list
    /// left the screen (the popover closed, or changed its layout).
    private var focusWhenHidden: RememberedFocus?

    override func viewWillDisappear() {
        super.viewWillDisappear()
        rememberFocus()
    }

    /// Also called before the popover changes its layout: taking a list out
    /// drops its focus before `viewWillDisappear`.
    func rememberFocus() {
        // On the list only the first one's add field gets it back.
        guard openEditor != nil || pane.id == .primary,
              let focus = RememberedFocus(in: openEditor?.view ?? quickAddView)
        else { return }
        focusWhenHidden = focus
    }

    /// A focused view, with the caret or selection when it is a field.
    @MainActor
    private struct RememberedFocus {
        private weak var view: NSView?
        private let selection: NSRange?

        /// nil when the focus is elsewhere.
        init?(in container: NSView) {
            guard let view = TaskListAppKitViewController.focusedView(in: container) else { return nil }
            self.view = view
            selection = (container.window?.firstResponder as? NSTextView)?.selectedRange()
        }

        /// False when the view is gone or covered.
        func restore() -> Bool {
            guard let view, let window = view.window, !view.isHiddenOrHasHiddenAncestor,
                  window.makeFirstResponder(view)
            else { return false }
            if let selection, let text = window.firstResponder as? NSTextView,
               NSMaxRange(selection) <= (text.string as NSString).length {
                text.setSelectedRange(selection)
            }
            return true
        }
    }

    /// A closed-and-reopened popover shows the picker again, and the
    /// quick-add focus in `viewDidAppear` never competes with the field.
    override func viewDidDisappear() {
        super.viewDidDisappear()
        contentView.forgetOlderCompleted()
        quickAddView.closeCalendar()
        // A name being typed is still there when the popover opens again.
        if !headerView.hasTypedName {
            closeNewListComposer()
            closeRenameField()
        }
        closeDeleteQuestion()
        // Or the question would wait for the next time the popover opens.
        deletionRequestID = nil
    }

    private func configureControls() {
        headerView.onSelectList = { [weak self] listID in
            self?.selectList(listID)
        }
        headerView.onSelectView = { [weak self] viewID in
            self?.selectView(viewID)
        }
        headerView.openTaskCountOfView = { [appState] viewID in
            appState.view(withID: viewID).flatMap(appState.openTaskCount(of:))
        }
        headerView.openTaskCountOfList = { [appState] in appState.openTaskCount(ofListID: $0) }
        headerView.onRefreshCounts = { [appState] in await appState.refreshPickerCounts() }
        headerView.onOpenSettings = onOpenSettings
        headerView.onOpenSupport = onOpenSupport
        headerView.onRefresh = { [appState, pane] in
            Task {
                await appState.refreshTasks(in: pane)
            }
        }
        headerView.onToggleSideBySide = { [appState] in
            appState.sideBySideListsEnabled.toggle()
        }
        headerView.onTogglePin = { [appState] in
            appState.togglePopoverPin()
        }
        let confirmDiscard: AlertService.ConfirmDiscard = { [appState] question, discard in
            appState.alerts.confirmDiscard(question, discard: discard)
        }
        headerView.confirmDiscard = confirmDiscard
        quickAddView.confirmDiscard = confirmDiscard
        contentView.confirmDiscard = confirmDiscard
        headerView.onBeginNewList = { [weak self] in
            self?.openNewListComposer()
        }
        headerView.onCommitNewList = { [weak self] title in
            self?.commitNewList(title: title)
        }
        headerView.onCancelNewList = { [weak self] in
            self?.closeNewListComposer()
            self?.focusAddField()
        }
        headerView.onBeginRenameList = { [weak self] in
            self?.openRenameField()
        }
        headerView.onCommitRenameList = { [weak self] title in
            self?.commitRename(title: title)
        }
        headerView.onCancelRenameList = { [weak self] in
            self?.closeRenameField()
            self?.focusAddField()
        }
        headerView.onRequestDeleteList = { [weak self] in
            self?.requestDeleteConfirmation()
        }
        headerView.onSelectSortOrder = { [weak self] order in
            guard let self, order != pane.sortOrder else { return }
            // Re-sorting rebuilds the rows, which would drop the inline subtask
            // field and whatever was typed in it (same rule as list switches
            // and filtering).
            closeAddSubtaskField()
            appState.setSortOrder(order, in: pane)
        }
        headerView.onToggleSortReversed = { [weak self] in
            guard let self else { return }
            closeAddSubtaskField()
            appState.setSortReversed(!pane.isSortReversed, in: pane)
        }

        quickAddView.calendarHost = { [weak self] in self?.listPageView }
        quickAddView.onCommit = { [weak self] draft in
            guard let self else { return }
            // Clear any active filter so the new task is visible and can flash.
            pane.searchText = ""
            let selectionID = pane.selectionID
            Task { [weak self] in
                guard let self else { return }
                guard let task = await appState.addTask(title: draft.title, dueDate: draft.dueDate, in: pane) else {
                    refusedDraft = (selectionID, draft)
                    restoreRefusedDraft()
                    return
                }
                contentView.flashTask(taskID: task.id)
            }
        }
        quickAddView.onEscapeWithEmptyField = { [weak self] in
            self?.onRequestClose()
        }

        searchBarView.onSearchTextChange = { [weak self] text in
            // Filtering rebuilds every row, which would discard the inline
            // subtask field along with anything typed into it.
            self?.closeAddSubtaskField()
            self?.pane.searchText = text
        }
        searchBarView.onEscapeWithEmptyField = { [weak self] in
            self?.onRequestClose()
        }
    }

    private func buildListPage() {
        configureContentView(contentView)
        configureSelectionBar()

        listPageView.orientation = .vertical
        listPageView.alignment = .width
        listPageView.spacing = 0
        listPageView.translatesAutoresizingMaskIntoConstraints = false

        listPageView.addArrangedSubview(headerView)
        listPageView.addArrangedSubview(TaskMenuAppKit.separator())
        listPageView.addArrangedSubview(searchBarView)
        listPageView.addArrangedSubview(TaskMenuAppKit.separator())
        listPageView.addArrangedSubview(contentView)
        listPageView.addArrangedSubview(quickAddSeparator)
        // One slot, so the list keeps its height when they swap.
        bottomSlot.translatesAutoresizingMaskIntoConstraints = false
        for view in [quickAddView, selectionBar] {
            bottomSlot.addSubview(view)
            TaskMenuAppKit.pin(view, to: bottomSlot)
        }
        selectionBar.isHidden = true
        listPageView.addArrangedSubview(bottomSlot)

        containerView.addSubview(listPageView)
        let leading = listPageView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor)
        listLeadingConstraint = leading
        NSLayoutConstraint.activate([
            leading,
            listPageView.topAnchor.constraint(equalTo: containerView.topAnchor),
            listPageView.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
            listPageView.widthAnchor.constraint(equalTo: containerView.widthAnchor),
            contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 1)
        ])
    }

    // MARK: - Main Menu Actions

    /// ⌘N (File > New Task). Reached from the main menu through the responder
    /// chain, so it works from any field on the list page.
    @objc func focusQuickAdd(_ sender: Any?) {
        guard isShowingListPage, !takesNoTasks else { return }
        // The add field is behind the bar while several tasks are selected.
        contentView.selectTasks(withIDs: [])
        quickAddView.closeCalendar()
        quickAddView.focusField()
    }

    /// ⌘F (Edit > Filter Tasks).
    @objc func focusFilterField(_ sender: Any?) {
        guard isShowingListPage else { return }
        quickAddView.closeCalendar()
        searchBarView.focusField()
    }

    /// The detail page is pushed over the list and stays non-nil for the
    /// duration of both slide transitions, so this is also false while animating.
    private var isShowingListPage: Bool { detailController == nil }

    // MARK: - Detail Navigation

    /// Pushes the edit screen over the list with a navigation slide; the list
    /// page parallax-slides behind it. Skips motion when the user prefers
    /// reduced motion.
    func presentTaskDetail(for task: TaskItem) {
        guard detailController == nil, !isTransitioningDetail else { return }

        // The detail screen has its own add-subtask field; leaving the list's
        // inline one open would put a stale field behind the pushed page.
        if addingSubtaskParentID != nil {
            closeAddSubtaskField()
            renderListContent()
        }
        // Same for the header's new-list and rename fields, and a pending
        // delete question.
        closeNewListComposer()
        closeRenameField()
        closeDeleteQuestion()
        appState.clearDeadlineRefusal(in: pane)
        listFocusBeforeDetail = Self.focusedView(in: listPageView)

        // Only the editor that is still on screen may close itself: a save
        // landing after a newer editor opened must leave that one alone.
        weak var openedDetail: TaskDetailAppKitViewController?
        let detail = TaskDetailAppKitViewController(appState: appState, pane: pane, task: task) { [weak self] in
            guard let self, let openedDetail, self.detailController === openedDetail else { return }
            self.dismissTaskDetail(openedDetail)
        }
        openedDetail = detail
        detail.onOpenSubtask = { [weak self] child in
            self?.presentSubtaskDetail(for: child)
        }
        addChild(detail)
        detailController = detail

        let (pageView, leading) = addPage(holding: detail.view, to: containerView)
        detailPageView = pageView
        detailLeadingConstraint = leading
        // The editor follows its own leading constraint so a subtask editor
        // can parallax it aside.
        detailContentLeadingConstraint = pin(detail.view, slidingIn: pageView)

        slide(push: true, front: leading, back: listLeadingConstraint) { [weak self] in
            self?.listPageView.isHidden = true
        }
        // Focus moves into the editor (its root, not a field), off the list
        // page it covers, so Escape reaches the editor and goes back.
        view.window?.makeFirstResponder(detail.view)
    }

    func shows(_ taskID: String, inList listID: String) -> Bool {
        pane.selectedListId == listID && pane.tasks.contains { $0.id == taskID }
    }

    func refresh() async { await appState.refreshTasks(in: pane) }

    /// Opens a loaded task from outside the list, as a click on its row does.
    func openTask(withID taskID: String) {
        guard let task = pane.tasks.first(where: { $0.id == taskID }) else { return }
        presentTaskDetail(for: task)
    }

    /// Before another task opens here from a clicked reminder: saves and
    /// closes the open editor. False when it could not.
    func leaveOpenEditor() async -> Bool {
        for _ in 0..<40 where isTransitioningDetail {
            try? await Task.sleep(for: .milliseconds(25))
        }
        guard let detail = detailController else { return true }
        guard !isTransitioningDetail else { return false }
        subtaskDetailController?.saveIfEdited()
        detail.saveIfEdited()
        listPageView.isHidden = false
        listLeadingConstraint?.constant = 0
        let hadFocus = detailPageView.map { Self.firstResponder(in: $0) } ?? false
        removeDetail(detail)
        if hadFocus {
            restoreListFocus()
        }
        return true
    }

    /// Pops the edit screen and slides the list page back into place. A
    /// save can land within a slide (demo mode, a fast response), so a pop
    /// asked for meanwhile waits for the slide instead of being dropped,
    /// which would leave the editor stuck in its closing state.
    private func dismissTaskDetail(_ detail: TaskDetailAppKitViewController) {
        guard detailController === detail else { return }
        guard !isTransitioningDetail else {
            pendingDismissals.append { [weak self, weak detail] in
                guard let self, let detail else { return }
                self.dismissTaskDetail(detail)
            }
            return
        }
        appState.clearDeadlineRefusal(in: pane)
        listPageView.isHidden = false
        slide(push: false, front: detailLeadingConstraint, back: listLeadingConstraint) { [weak self] in
            guard let self else { return }
            // Removing the focused editor would leave the window itself as
            // first responder, off the responder chain ⌘N/⌘F travel, so
            // focus goes back to the list. Judged once the slide ends, so
            // a click elsewhere meanwhile (the other pane, a field) stands.
            let hadFocus = detailPageView.map { Self.firstResponder(in: $0) } ?? false
            removeDetail(detail)
            if hadFocus {
                restoreListFocus()
            }
        }
    }

    /// Back on the list page: what had focus before the push if it is still
    /// there, else the rows (the quick-add field when the list is empty).
    private func restoreListFocus() {
        guard let window = view.window else { return }
        if let previous = listFocusBeforeDetail,
           previous.window === window,
           previous.isDescendant(of: listPageView),
           window.makeFirstResponder(previous) {
            return
        }
        if let rows = contentView.rowsFocusView, window.makeFirstResponder(rows) {
            return
        }
        focusAddField()
    }

    /// Shows a subtask's editor over its parent's editor (#15), with the
    /// same slide as list to editor. Back on it returns to the
    /// parent's editor, not the list.
    private func presentSubtaskDetail(for child: TaskItem) {
        guard let parentDetail = detailController,
              let pageView = detailPageView,
              subtaskDetailController == nil,
              !isTransitioningDetail,
              !parentDetail.isClosing
        else {
            return
        }

        appState.clearDeadlineRefusal(in: pane)
        weak var openedSubtask: TaskDetailAppKitViewController?
        let subtaskDetail = TaskDetailAppKitViewController(
            appState: appState,
            pane: pane,
            task: child,
            backTitle: parentDetail.titleField.stringValue.isEmpty
                ? nil
                : parentDetail.titleField.stringValue
        ) { [weak self] in
            // A late save or delete closes only its own editor, never a
            // subtask editor opened after it.
            guard let self, let openedSubtask, self.subtaskDetailController === openedSubtask else { return }
            self.dismissSubtaskDetail(openedSubtask)
        }
        openedSubtask = subtaskDetail
        addChild(subtaskDetail)
        subtaskDetailController = subtaskDetail

        let (subtaskPage, leading) = addPage(holding: subtaskDetail.view, to: pageView)
        TaskMenuAppKit.pin(subtaskDetail.view, to: subtaskPage)
        subtaskPageView = subtaskPage
        subtaskLeadingConstraint = leading

        let hadFocus = Self.firstResponder(in: parentDetail.view)
        slide(push: true, front: leading, back: detailContentLeadingConstraint) {
            parentDetail.view.isHidden = true
        }
        view.window?.makeFirstResponder(hadFocus ? subtaskDetail.titleField : subtaskDetail.view)
    }

    /// Waits for a running slide like `dismissTaskDetail(_:)`.
    private func dismissSubtaskDetail(_ subtaskDetail: TaskDetailAppKitViewController) {
        guard subtaskDetailController === subtaskDetail else { return }
        guard !isTransitioningDetail else {
            pendingDismissals.append { [weak self, weak subtaskDetail] in
                guard let self, let subtaskDetail else { return }
                self.dismissSubtaskDetail(subtaskDetail)
            }
            return
        }
        appState.clearDeadlineRefusal(in: pane)
        let hadFocus = Self.firstResponder(in: subtaskDetail.view)
        guard let parentDetail = detailController else {
            removeSubtaskDetail()
            return
        }
        parentDetail.view.isHidden = false
        // After Return saved the subtask, focus goes to the parent's editor
        // rather than its title, where a held Return would save it too.
        let focusesTitle = hadFocus && !subtaskDetail.isClosingFromReturn
        view.window?.makeFirstResponder(focusesTitle ? parentDetail.titleField : parentDetail.view)
        slide(push: false, front: subtaskLeadingConstraint, back: detailContentLeadingConstraint) { [weak self] in
            self?.removeSubtaskDetail()
        }
    }

    private func removeSubtaskDetail() {
        guard let subtaskDetail = subtaskDetailController else { return }
        subtaskDetail.view.removeFromSuperview()
        subtaskDetail.removeFromParent()
        subtaskPageView?.removeFromSuperview()
        subtaskPageView = nil
        subtaskLeadingConstraint = nil
        subtaskDetailController = nil
    }

    // MARK: Slides

    /// An opaque-ish page, matching the popover material, holding `content`
    /// and laid over `container` one width to the right (off screen) so a
    /// push can slide it in.
    private func addPage(holding content: NSView, to container: NSView) -> (NSView, NSLayoutConstraint) {
        let page = NSVisualEffectView()
        page.material = .popover
        page.blendingMode = .withinWindow
        page.state = .active
        page.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(content)
        container.addSubview(page)
        let leading = page.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: container.bounds.width)
        NSLayoutConstraint.activate([
            leading,
            page.topAnchor.constraint(equalTo: container.topAnchor),
            page.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            page.widthAnchor.constraint(equalTo: container.widthAnchor)
        ])
        return (page, leading)
    }

    /// Pins `content` to fill `page` through a leading constraint (rather
    /// than a trailing one) so it can be slid aside.
    private func pin(_ content: NSView, slidingIn page: NSView) -> NSLayoutConstraint {
        let leading = content.leadingAnchor.constraint(equalTo: page.leadingAnchor)
        NSLayoutConstraint.activate([
            leading,
            content.topAnchor.constraint(equalTo: page.topAnchor),
            content.bottomAnchor.constraint(equalTo: page.bottomAnchor),
            content.widthAnchor.constraint(equalTo: page.widthAnchor)
        ])
        return leading
    }

    /// The one navigation slide, for list to editor and editor to subtask
    /// editor alike. A push slides the `front` page in from the right while
    /// the page behind (`back`) parallax-slides left; a pop reverses it.
    /// Blocks other pushes and pops while it runs; with Reduce Motion (or
    /// no window to animate in) it jumps to the end at once.
    private func slide(
        push: Bool,
        front: NSLayoutConstraint?,
        back: NSLayoutConstraint?,
        completion: @escaping @MainActor () -> Void
    ) {
        let width = containerView.bounds.width
        guard shouldAnimateDetailTransition else {
            front?.constant = push ? 0 : width
            back?.constant = 0
            completion()
            return
        }

        containerView.layoutSubtreeIfNeeded()
        isTransitioningDetail = true
        let parallaxOffset = -width * Self.listParallaxFactor
        runDetailSlide(Self.detailTransitionDuration, { animated in
            (animated ? front?.animator() : front)?.constant = push ? 0 : width
            (animated ? back?.animator() : back)?.constant = push ? parallaxOffset : 0
        }, { [weak self] in
            completion()
            self?.isTransitioningDetail = false
            self?.runPendingDismissals()
        })
    }

    /// Runs the dismissals that waited for a slide. One that starts another
    /// slide sends the rest back to wait for that one.
    private func runPendingDismissals() {
        let pending = pendingDismissals
        pendingDismissals = []
        for dismiss in pending {
            dismiss()
        }
    }

    /// The real slide: an ease-out `NSAnimationContext` group whose
    /// completion hops back to the main actor.
    private static func animateDetailSlide(
        duration: TimeInterval,
        changes: @escaping @MainActor (_ animated: Bool) -> Void,
        completion: @escaping @MainActor () -> Void
    ) {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            changes(true)
        }, completionHandler: {
            Task { @MainActor in completion() }
        })
    }

    /// Whether keyboard focus is inside `container`, so Escape keeps reaching
    /// whichever editor is on screen after a subtask push or pop.
    private static func firstResponder(in container: NSView) -> Bool {
        focusedView(in: container) != nil
    }

    /// The view inside `container` with keyboard focus, if any; a field
    /// being edited stands for its field editor.
    private static func focusedView(in container: NSView) -> NSView? {
        guard let responder = container.window?.firstResponder else { return nil }
        let view: NSView?
        if let textView = responder as? NSTextView, textView.isFieldEditor {
            view = textView.delegate as? NSView
        } else {
            view = responder as? NSView
        }
        guard let view, view.isDescendant(of: container) else { return nil }
        return view
    }

    private func removeDetail(_ detail: TaskDetailAppKitViewController) {
        removeSubtaskDetail()
        detail.view.removeFromSuperview()
        detail.removeFromParent()
        detailPageView?.removeFromSuperview()
        detailPageView = nil
        detailController = nil
        detailLeadingConstraint = nil
        detailContentLeadingConstraint = nil
    }

    private var shouldAnimateDetailTransition: Bool {
        view.window != nil
            && containerView.bounds.width > 0
            && !prefersReducedMotion()
    }

    private func configureSelectionBar() {
        selectionBar.onClear = { [weak self] in
            self?.contentView.selectTasks(withIDs: [])
        }
        selectionBar.onToggleCompletion = { [weak self] in
            guard let self else { return }
            contentView.changeCompletion(of: contentView.selectedTasks, selectsNeighbor: false)
        }
        selectionBar.moveMenu = { [weak self] in
            guard let self else { return nil }
            return moveMenu(for: contentView.selectedTasks)
        }
        selectionBar.onDelete = { [weak self] in
            guard let self else { return }
            askToDelete(contentView.selectedTasks, selectsNeighbor: false)
        }
    }

    private func configureContentView(_ contentView: TaskListContentView) {
        contentView.linkOpener = .system(alerts: appState.alerts)
        contentView.onOpenTask = { [weak self] task in
            self?.presentTaskDetail(for: task)
        }
        contentView.onSetCompleted = { [appState, pane] task, completed in
            Task {
                await appState.setTask(task, completed: completed, in: pane)
            }
        }
        contentView.onSelectionChange = { [weak self] tasks in
            self?.renderSelectionBar(for: tasks)
        }
        contentView.selectionMenu = { [weak self] tasks in
            self?.selectionMenu(for: tasks)
        }
        contentView.onSetSeveralCompleted = { [appState, pane] tasks, completed in
            Task {
                await appState.setTasksCompleted(completed, tasks, in: pane)
            }
        }
        contentView.onDeleteSelected = { [weak self] tasks in
            self?.askToDelete(tasks, selectsNeighbor: true)
        }
        contentView.onDeleteTask = { [weak self] task in
            self?.askToDelete([task], selectsNeighbor: false)
        }
        contentView.onMoveTaskToList = { [weak self] task, listID in
            guard let self else { return }
            // The composer row belongs to the row that is about to leave the list.
            if addingSubtaskParentID == task.id {
                closeAddSubtaskField()
            }
            Task { [appState, pane] in
                await appState.moveTask(task, toList: listID, from: pane)
            }
        }
        contentView.onMoveTask = { [appState, pane] task, newParentID, previousTaskID in
            Task {
                await appState.moveTask(task, toParent: newParentID, after: previousTaskID, in: pane)
            }
        }
        contentView.onMoveTaskCommand = { [appState, pane] task, command in
            Task {
                await appState.moveTask(task, by: command, in: pane)
            }
        }
        contentView.onBeginAddSubtask = { [weak self] task in
            self?.openAddSubtaskField(for: task)
        }
        contentView.onAddSubtask = { [weak self] title, parentID in
            Task { [weak self] in
                guard let self,
                      let subtask = await appState.addSubtask(title: title, parentId: parentID, in: pane)
                else { return }
                contentView.flashTask(taskID: subtask.id)
            }
        }
        contentView.onCancelAddSubtask = { [weak self] in
            self?.closeAddSubtaskField()
            self?.renderListContent()
        }
        contentView.onToggleCollapsed = { [weak self] taskID in
            Task { @MainActor [weak self] in
                self?.pane.toggleCollapsed(taskID)
                self?.renderListContent()
            }
        }
        contentView.onToggleCompletedSection = { [weak self] in
            Task { @MainActor [weak self] in
                self?.showCompleted.toggle()
                self?.renderListContent()
            }
        }
        contentView.onToggleCompletedSubtasks = { [weak self] parentID in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if expandedCompletedSubtaskParentIDs.contains(parentID) {
                    expandedCompletedSubtaskParentIDs.remove(parentID)
                } else {
                    expandedCompletedSubtaskParentIDs.insert(parentID)
                }
                renderListContent()
            }
        }
    }

    // MARK: - Selected Tasks

    /// The add field, or the rows while the selection bar takes its place.
    private func focusAddField() {
        if quickAddView.isHidden, let rows = contentView.rowsFocusView {
            view.window?.makeFirstResponder(rows)
        } else {
            quickAddView.focusField()
        }
    }

    /// Shown from two selected tasks; one has its own row menu and keys.
    private func renderSelectionBar(for tasks: [TaskItem]) {
        let isShown = tasks.count > 1
        if isShown {
            selectionBar.render(
                count: tasks.count,
                marksDone: contentView.completionTarget(for: tasks),
                canMove: canMove(tasks)
            )
        } else if Self.firstResponder(in: selectionBar) {
            // Its buttons can hold the keyboard, and are about to go.
            if let rows = contentView.rowsFocusView {
                view.window?.makeFirstResponder(rows)
            } else {
                quickAddView.focusField()
            }
        }
        selectionBar.isHidden = !isShown
        quickAddView.isHidden = isShown || takesNoTasks
        bottomSlot.isHidden = takesNoTasks && !isShown
        quickAddSeparator.isHidden = bottomSlot.isHidden
    }

    /// Subtasks can't leave their parent.
    private func canMove(_ tasks: [TaskItem]) -> Bool {
        !appState.moveDestinationLists(for: tasks, in: pane).isEmpty
    }

    /// Right-click on one of several selected tasks.
    private func selectionMenu(for tasks: [TaskItem]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let marksDone = contentView.completionTarget(for: tasks)
        menu.addItem(ClosureMenuItem(
            title: "Mark \(tasks.count) \(marksDone ? "Done" : "Not Done")",
            symbolName: marksDone ? "checkmark.circle" : "circle"
        ) { [weak self] in
            self?.contentView.changeCompletion(of: tasks, selectsNeighbor: false)
        })
        if appState.taskLists.count > 1 {
            let moveItem = NSMenuItem(title: "Move \(tasks.count) to", action: nil, keyEquivalent: "")
            moveItem.image = TaskMenuAppKit.symbol("arrow.turn.up.right", pointSize: 13)
            moveItem.submenu = moveMenu(for: tasks)
            moveItem.isEnabled = canMove(tasks)
            menu.addItem(moveItem)
        }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: "Delete \(tasks.count)…", symbolName: "trash") { [weak self] in
            self?.askToDelete(tasks, selectsNeighbor: false)
        })
        return menu
    }

    private func moveMenu(for tasks: [TaskItem]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for list in appState.moveDestinationLists(for: tasks, in: pane) {
            menu.addItem(ClosureMenuItem(title: list.title) { [weak self] in
                guard let self else { return }
                contentView.updateSelection(afterLeaving: tasks, selectsNeighbor: false)
                Task { [appState, pane] in
                    await appState.moveTasks(tasks, toList: list.id, from: pane)
                }
            })
        }
        return menu
    }

    /// Asks as the editor's trash button does: a key is easily pressed by
    /// mistake, and several tasks are a lot to lose.
    private func askToDelete(_ tasks: [TaskItem], selectsNeighbor: Bool) {
        guard let first = tasks.first else { return }
        let shownID = pane.selectionID
        let ids = Set(tasks.map(\.id))
        // A view may not show them all.
        let subtaskIDs = Set(tasks.flatMap { task in
            appState.siblingTasks(ofTaskID: task.id, in: pane).filter { $0.parent == task.id }
        }.map(\.id)).subtracting(ids)
        let alert = TaskSelectionRules.deleteAlert(for: tasks, subtaskCount: subtaskIDs.count)
        appState.alerts.present(alert) { [weak self] button in
            // A refresh can move the pane to another list meanwhile, where
            // these tasks aren't.
            guard let self, button.role == .destructive, pane.selectionID == shownID else { return }
            // Otherwise they just leave the selection. A right-click can be on
            // a task outside it, which then stays as it is.
            if selectsNeighbor {
                contentView.updateSelection(afterLeaving: tasks, selectsNeighbor: true)
            }
            Task { [appState, pane] in
                if tasks.count == 1 {
                    await appState.deleteTask(first, in: pane)
                } else {
                    await appState.deleteTasks(tasks, in: pane)
                }
            }
        }
    }

    // MARK: - Inline Subtask Field

    /// Opens the inline subtask field under `task`. Any active filter is
    /// cleared so the parent (and the subtask about to be created) is visible,
    /// and a collapsed parent is expanded so the field itself is on screen.
    private func openAddSubtaskField(for task: TaskItem) {
        pane.searchText = ""
        pane.expandTask(task.id)
        addingSubtaskParentID = task.id
        renderListContent()
    }

    private func closeAddSubtaskField() {
        addingSubtaskParentID = nil
    }

    // MARK: - New List Composer

    /// Idempotent: the popup can dispatch "New List…" through both the item's
    /// action and its own, so a double fire must not re-render twice.
    private func openNewListComposer() {
        guard !isComposingNewList else { return }
        renamingListID = nil
        isComposingNewList = true
        renderListScreen()
    }

    private func closeNewListComposer() {
        guard isComposingNewList else { return }
        isComposingNewList = false
        renderListScreen()
    }

    /// Enter in the header field: close the field first so a slow request
    /// never leaves an editable field over a picker that is about to change,
    /// reset the per-list UI the way a list switch does (`AppState` selects
    /// the new list itself, bypassing `selectList(_:)` here), then create and
    /// select.
    private func commitNewList(title: String) {
        closeNewListComposer()
        resetPerListUIState()
        focusAddField()
        let accountID = headerView.newListAccountID
        Task { [appState, pane] in
            await appState.createTaskList(title: title, in: pane, accountID: accountID)
        }
    }

    // MARK: - Rename and Delete

    private func openRenameField() {
        guard renamingListID == nil,
              let listID = pane.selectedListId,
              appState.canManageTaskList(listID)
        else { return }
        isComposingNewList = false
        renamingListID = listID
        renderListScreen()
    }

    private func closeRenameField() {
        guard renamingListID != nil else { return }
        renamingListID = nil
        renderListScreen()
    }

    /// Closes the field at once; the picker shows the new name when Google
    /// confirms it, and keeps the old one, with the error in the strip, when
    /// it does not. Renames the list the field was opened for, whatever the
    /// pane shows by now.
    private func commitRename(title: String) {
        guard let listID = renamingListID else { return }
        closeRenameField()
        focusAddField()
        Task { [appState] in
            await appState.renameTaskList(listID, to: title)
        }
    }

    /// Fetches the task count first, then asks through `AppState.alerts`. The
    /// question is dropped if the pane moved to another list meanwhile.
    private func requestDeleteConfirmation() {
        guard let listID = pane.selectedListId,
              appState.canDeleteTaskList(listID),
              deletionRequestID == nil
        else { return }
        closeNewListComposer()
        closeRenameField()
        let requestID = UUID()
        deletionRequestID = requestID
        Task { [weak self, appState] in
            let summary = await appState.deletionSummary(forList: listID)
            guard let self, deletionRequestID == requestID else { return }
            deletionRequestID = nil
            guard let summary, pane.selectedListId == listID, detailController == nil else { return }
            askToDelete(summary)
        }
    }

    private func askToDelete(_ summary: TaskListDeletionSummary) {
        let alert = TaskListManagementPresentation.deleteAlert(for: summary)
        let alertID = appState.alerts.present(alert) { [weak self] button in
            guard let self else { return }
            deleteQuestion = nil
            if button.role == .destructive {
                deleteList(summary.listID)
            } else {
                focusAddField()
            }
        }
        deleteQuestion = alertID.map { ($0, summary.listID) }
    }

    /// Takes the question down unanswered, if it is showing.
    private func closeDeleteQuestion() {
        guard let deleteQuestion else { return }
        self.deleteQuestion = nil
        appState.alerts.dismiss(deleteQuestion.alertID)
    }

    /// Delete was clicked: the per-list UI resets the way a list switch does;
    /// `AppState` moves the pane to the next list once Google confirms.
    private func deleteList(_ listID: String) {
        resetPerListUIState()
        focusAddField()
        Task { [appState] in
            await appState.deleteTaskList(listID)
        }
    }

    /// Shared by `selectList(_:)` and `commitNewList(title:)`.
    private func resetPerListUIState() {
        showCompleted = false
        expandedCompletedSubtaskParentIDs = []
        closeAddSubtaskField()
        pane.searchText = ""
    }

    /// One-shot `--capture task` hook: the seeded tasks arrive asynchronously,
    /// so the push waits for the first render that has one to open. Only the
    /// primary pane opens it.
    private func presentTaskDetailForCaptureIfNeeded() {
        guard !hasPresentedCaptureDetail,
              pane.id == .primary,
              TaskMenuApp.captureScreen == .task,
              let task = appState.rootTasks(in: pane).first(where: {
                  !$0.isCompleted && !appState.subtasks(of: $0.id, in: pane).isEmpty
              }) ?? appState.rootTasks(in: pane).first(where: { !$0.isCompleted })
        else {
            return
        }

        hasPresentedCaptureDetail = true
        presentTaskDetail(for: task)
    }

    /// Between the list and the add-task field, which stays where it is.
    private func renderSupportCard() {
        // With two lists, one card is enough.
        let isShown = pane.id == .primary && appState.showsSupportCard
        guard isShown != (supportCardView != nil) else { return }
        if let supportCardView {
            listPageView.removeArrangedSubview(supportCardView)
            supportCardView.removeFromSuperview()
            self.supportCardView = nil
            return
        }
        let card = SupportCardView()
        card.onLeaveTip = { [weak self] in
            self?.appState.dismissSupportCard()
            self?.onOpenSupport()
        }
        card.onDecline = { [weak self] in
            self?.appState.dismissSupportCard()
        }
        let index = listPageView.arrangedSubviews.firstIndex(of: contentView).map { $0 + 1 }
        listPageView.insertArrangedSubview(card, at: index ?? 0)
        card.widthAnchor.constraint(equalTo: listPageView.widthAnchor).isActive = true
        supportCardView = card
    }

    private func renderListScreen() {
        presentTaskDetailForCaptureIfNeeded()
        renderSupportCard()
        let listTitle = appState.paneTitle(pane)
        // A list deleted or switched away from elsewhere (the other pane, a
        // refresh) takes its pending rename or question with it.
        if let deleteQuestion, deleteQuestion.listID != pane.selectedListId {
            closeDeleteQuestion()
        }
        if renamingListID != nil, renamingListID != appState.selectedList(in: pane)?.id {
            renamingListID = nil
        }
        let selectedListID = pane.selectedListId
        headerView.isSideBySideEnabled = appState.sideBySideListsEnabled
        headerView.isPinned = appState.popoverStaysOpen
        headerView.render(
            listTitle: listTitle,
            taskLists: appState.taskLists,
            selectedListID: pane.selectedListId,
            selectedViewID: pane.selectedViewID,
            // The lists of people's own views are not in the demo.
            views: appState.isDemoMode ? SettingsDefaults.views : appState.allViews,
            sortOrder: pane.sortOrder,
            isSortReversed: pane.isSortReversed,
            isLoading: pane.isLoading,
            isComposingNewList: isComposingNewList,
            isRenamingList: renamingListID != nil,
            canRenameList: selectedListID.map(appState.canManageTaskList) ?? false,
            canDeleteList: selectedListID.map(appState.canDeleteTaskList) ?? false,
            isDefaultList: selectedListID.map(appState.isDefaultTaskList) ?? false,
            pendingListIDs: Set(appState.taskLists.map(\.id).filter { appState.isPending(listID: $0) }),
            accounts: appState.accounts
        )
        quickAddView.render(listTitle: appState.addTargetList(in: pane)?.title ?? listTitle)
        renderSelectionBar(for: contentView.selectedTasks)
        restoreRefusedDraft()
        searchBarView.render(
            searchText: pane.searchText,
            isSearching: pane.isSearching,
            resultCount: appState.searchMatchCount(in: pane)
        )
        renderListContent()
    }

    private func renderListContent() {
        // The inline subtask field goes with its parent: deleted, completed or
        // nested, here, in the other pane or by a refresh. Left set, it would
        // keep Move and dragging switched off with no field on screen.
        if let parentID = addingSubtaskParentID,
           !pane.tasks.contains(where: { $0.id == parentID && $0.parent == nil && !$0.isCompleted }) {
            closeAddSubtaskField()
        }
        let rowsHadFocus = contentView.rowsFocusView.map { Self.firstResponder(in: $0) } ?? false
        contentView.render(
            appState: appState,
            pane: pane,
            showCompleted: showCompleted,
            expandedCompletedSubtaskParentIDs: expandedCompletedSubtaskParentIDs,
            addingSubtaskParentID: addingSubtaskParentID
        )
        // The last task went from the keyboard: the hidden rows can't keep it.
        if rowsHadFocus, contentView.rowsFocusView == nil {
            focusAddField()
        }
    }

    private func selectList(_ listID: String) {
        guard listID != pane.selectedListId else { return }
        prepareToShowAnotherList()
        Task { [appState, pane] in
            await appState.selectList(listID, in: pane)
        }
    }

    /// Shows another list, as the picker does, with its last loaded tasks.
    func showList(_ listID: String) {
        guard listID != pane.selectedListId else { return }
        prepareToShowAnotherList()
        appState.selectListWithoutRefresh(listID, in: pane)
    }

    private func prepareToShowAnotherList() {
        closeNewListComposer()
        closeRenameField()
        closeDeleteQuestion()
        resetPerListUIState()
    }

    private func restoreRefusedDraft() {
        guard let refusedDraft, refusedDraft.selectionID == pane.selectionID else { return }
        self.refusedDraft = nil
        quickAddView.restore(refusedDraft.draft)
    }

    /// A date chosen for the next task can wait in the add field overnight,
    /// and a pinned popover can stay open.
    private func observeDayChanges() {
        dayChangeObserver = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.quickAddView.refreshDateTitle()
                self?.renderListContent()
            }
        }
    }

    private func selectView(_ viewID: UUID) {
        guard viewID != pane.selectedViewID else { return }
        closeNewListComposer()
        closeRenameField()
        closeDeleteQuestion()
        resetPerListUIState()
        Task { [appState, pane] in
            await appState.selectView(viewID, in: pane)
        }
    }

    /// Tracks the pane's own state, never the primary-pane forwarders on
    /// `AppState`, so the secondary pane re-renders on its own changes.
    private func observeAppState() {
        appStateObserver.observe { [appState, pane] in
            _ = pane.isLoading
            _ = appState.savedTasksDate
            _ = appState.savedOnlyListIDs
            _ = appState.taskLists
            _ = appState.accounts
            _ = pane.selectedListId
            _ = pane.selectedViewID
            _ = appState.savedViews
            _ = pane.viewListIDByTaskID
            _ = pane.viewDay
            _ = pane.tasks
            _ = pane.collapsedTaskIDs
            _ = pane.searchText
            _ = pane.sortOrder
            _ = pane.isSortReversed
            _ = appState.sideBySideListsEnabled
            _ = appState.popoverStaysOpen
            _ = appState.notesPreviewEnabled
            _ = appState.markdownNotesEnabled
            _ = appState.taskTextScale
            // Row markers clear as Google confirms each queued edit.
            _ = appState.pendingEdits
            _ = appState.showsSupportCard
        } onChange: { [weak self] in
            self?.renderListScreen()
        }
    }
}

extension TaskListAppKitViewController: NSMenuItemValidation {
    /// Greys out ⌘N/⌘F whenever the list page is not showing. Note this is the
    /// *display* half of the scoping only: `performKeyEquivalent` was observed
    /// to still claim the event for a disabled item, so the guards inside
    /// `focusQuickAdd`/`focusFilterField` are what actually make them inert.
    /// Everything else must stay enabled — the clipboard items resolve to a text
    /// view earlier in the responder chain, but a blanket `false` here would be
    /// a silent trap for anything that does reach this controller.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(focusQuickAdd(_:)), #selector(focusFilterField(_:)):
            return isShowingListPage
                && (menuItem.action != #selector(focusQuickAdd(_:)) || !takesNoTasks)
        default:
            return true
        }
    }
}
