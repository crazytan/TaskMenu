import SwiftUI

/// The lists and the tasks of one of them, laid out as `MainLayout` says. A
/// task's details open over them, or on iPad beside them where there is room.
struct MainView: View {
    let state: AppState
    let openRequests: OpenRequests
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    /// The highlighted list or view. Nil on iPhone while the lists screen shows.
    @State private var selection: Selection?
    /// The task whose details are open.
    @State private var selectedTaskID: String?
    /// New Task on the lists screen: the list starts with a row to type in.
    @State private var wantsNewTask = false
    @State private var showsSettings: Bool
    /// A search result to scroll to in its list.
    @State private var revealedTaskID: String?
    /// `--list` or `--view` of the testing mode, until the lists are there.
    @State private var requested: Selection?
    /// `--task`, until its list is there.
    @State private var requestedTaskID: String?
    @State private var openTask = OpenTask()
    @State private var picks = TaskPicks()
    /// The list on the right, where two are shown.
    @State private var secondTaskID: String?
    @State private var secondPicks = TaskPicks()
    @State private var isSecondInUse = false
    @State private var requestedSecondListID: String?
    @State private var hold = LayoutHold()
    @Environment(KeyCommands.self) private var keys: KeyCommands?
    /// The layout on screen; nil until the first one is chosen.
    @State private var heldLayout: MainLayout?
    /// Whether that one has the details in a panel; nil until the window has a
    /// size.
    @State private var heldDetailsPanel: Bool?
    /// Goes up with every touch in the panel, which ends the typing in the list.
    @State private var panelTouches = 0
    /// Whether the last touch was there, so what is typed now is too.
    @State private var isPanelInUse = false
    @Environment(\.accessibilityReduceMotion) private var reducesMotion
    @State private var compactColumn = NavigationSplitViewColumn.sidebar
    @State private var windowSize = CGSize.zero
    @State private var columnVisibility = NavigationSplitViewVisibility.automatic
    /// `selection` when the app was last used, for the next launch.
    @AppStorage("lastShownList") private var lastShown: String?
    /// Until the lists are there for the first time.
    @State private var isLaunching = true

    init(state: AppState, options: LaunchOptions, openRequests: OpenRequests) {
        self.state = state
        self.openRequests = openRequests
        _showsSettings = State(initialValue: options.opensSettings)
        _requested = State(initialValue: options.view.map { .view($0.id) } ?? options.listID.map(Selection.list))
        _requestedTaskID = State(initialValue: options.taskID)
        _requestedSecondListID = State(initialValue: options.secondListID)
    }

    private var shown: Selection? { state.selection(in: state.primaryPane) }

    var body: some View {
        openingRequests(followingSelection(savingTyped(adoptingLayout(withKeys(layouts)))))
            .environment(hold)
            .environment(\.windowWidth, windowSize.width)
            .sheet(isPresented: $showsSettings) { SettingsScreen(state: state) }
    }

    // `body` in parts: in one piece it takes the compiler too long.

    /// A container of its own: on a `Group` the modifiers of `body` would go to
    /// each layout, and a change of layout would close the open task.
    private var layouts: some View {
        ZStack {
            switch layout {
            case .stack: stack
            case .pair: pair
            case .panes: panesAndDetails
            }
        }
    }

    private func withKeys(_ content: some View) -> some View {
        content
            .modifier(KeyInput(
                keys: keys, isActive: takesKeys, showsList: showsList, showsTwoLists: showsTwoLists, perform: perform
            ))
            .modifier(FollowsOpenTask(state: state, pane: state.secondaryPane, taskID: $secondTaskID, picks: secondPicks))
            .onChange(of: showsTwoLists) { isSecondInUse = false }
            .onChange(of: state.adoptedTaskIDs) { picks.follow(state.adoptedTaskIDs) }
            .onChange(of: shown) { picks.clear() }
    }

    private func adoptingLayout(_ content: some View) -> some View {
        content
            // Without the keyboard, which would make a window look wide.
            .background {
                GeometryReader { proxy in
                    Color.clear.onChange(of: proxy.size, initial: true) { _, size in windowSize = size }
                }
                .ignoresSafeArea()
            }
            .onChange(of: hasRoomForSidebar, initial: true) { _, hasRoom in
                columnVisibility = hasRoom ? .all : .detailOnly
            }
            .onChange(of: fitsSidebar) { if !fitsSidebar { columnVisibility = .detailOnly } }
            .onChange(of: fittingLayout, initial: true) { adoptLayout() }
            .onChange(of: fitsDetailsPanel, initial: true) { adoptLayout() }
            .onChange(of: windowSize) { adoptLayout() }
            .onChange(of: hasRoomForTwoLists) { state.hasRoomForSecondaryPane = hasRoomForTwoLists }
            // Also for a window that is narrow from the start.
            .onChange(of: windowSize) { state.hasRoomForSecondaryPane = hasRoomForTwoLists }
            .onChange(of: hold.isHeld) {
                adoptLayout()
                openTarget()
            }
            .onChange(of: compactColumn) { _, column in
                if layout == .stack, column == .sidebar { selection = nil }
            }
    }

    /// What is typed in an open task.
    private func savingTyped(_ content: some View) -> some View {
        content
            // Control Center and the app switcher only make the app inactive: a
            // subtask being typed stays in its field.
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { openTask.save(in: state, addsSubtask: phase == .background) }
            }
            .onChange(of: openTaskIDs) { _, ids in openTask.close(allBut: ids, in: state) }
            .onDisappear { openTask.close(allBut: [], in: state) }
            // Signing out there counts what is not saved yet.
            .onChange(of: showsSettings) { _, isShown in if isShown { openTask.save(in: state) } }
    }

    private func followingSelection(_ content: some View) -> some View {
        content
            .onChange(of: selection) { previous, selection in
                lastShown = selection?.stored
                if selection == nil { picks.clear() }
                guard let selection else {
                    if layout == .stack { selectedTaskID = nil }
                    return
                }
                if layout == .stack { compactColumn = .detail }
                // It covers most of the list.
                if layout == .panes, !fitsSidebar { columnVisibility = .detailOnly }
                guard selection != shown else {
                    // Coming back to the same list: a search typed there is over.
                    if previous == nil { state.primaryPane.searchText = "" }
                    return
                }
                selectedTaskID = nil
                Task { await state.show(selection, in: state.primaryPane) }
            }
            // The list on screen can go away (deleted elsewhere, account removed);
            // `AppState` then moves to another one.
            .onChange(of: shown, initial: true) { followSelection() }
            .onChange(of: state.primaryPane.tasks) {
                followSelectedTask()
                openRequestedTask()
            }
            // A view can hide the open task, so its tasks alone are not enough.
            .onChange(of: selectedTaskID.flatMap { state.openTask($0, in: state.primaryPane)?.task.id }) { followSelectedTask() }
    }

    private func openingRequests(_ content: some View) -> some View {
        content
            .onChange(of: state.taskLists, initial: true) {
                openRequested()
                openTarget()
            }
            .onChange(of: openRequests.target) {
                guard openRequests.target != nil else { return }
                // The details close first; `hold` then opens the target.
                selectedTaskID = nil
                secondTaskID = nil
                openTarget()
            }
    }

    // MARK: - Layouts

    /// Collapses to the home screen, which pushes the tasks.
    private var stack: some View {
        NavigationSplitView(preferredCompactColumn: $compactColumn) {
            home
        } detail: {
            tasks()
        }
    }

    /// iPhone on its side.
    private var pair: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                NavigationStack { home }
                    .frame(width: proxy.size.width * 0.42)
                Divider().ignoresSafeArea()
                NavigationStack { tasks() }
            }
        }
    }

    private static let sidebarWidth: CGFloat = 320

    private var hasRoomForSidebar: Bool {
        MainLayout.hasRoomForSidebar(
            in: windowSize, sidebarWidth: Self.sidebarWidth, listCount: showsTwoLists ? 2 : 1
        )
    }

    private var isPanelOpen: Bool { heldDetailsPanel == true && selectedTaskID != nil }

    /// Whether the sidebar is beside the tasks. With an open panel it slides
    /// over them in a window without room for all three.
    private var fitsSidebar: Bool {
        hasRoomForSidebar && (!isPanelOpen || showsTwoLists || fittingLayout.hasRoomForDetailsPanel(
            in: windowSize, sidebarWidth: Self.sidebarWidth
        ))
    }

    /// The part of the window the sidebar takes from the tasks.
    private var sidebarWidthBesideTasks: CGFloat {
        fitsSidebar && columnVisibility != .detailOnly ? Self.sidebarWidth : 0
    }

    /// By itself the split view wants more room for a list than it has beside a
    /// second one or the details, and puts the sidebar over it. Where it
    /// should, as upright, the list asks for all the room: else the sidebar
    /// would come back by itself when the details close.
    private var minListColumnWidth: CGFloat {
        guard !fitsSidebar, !showsTwoLists else { return PaneSplit.minListWidth }
        return max(windowSize.width - (panelTaskID == nil ? 0 : MainLayout.detailsPanelWidth), PaneSplit.minListWidth)
    }

    private var fitsDetailsPanel: Bool {
        fittingLayout.hasRoomForDetailsPanel(
            in: windowSize, sidebarWidth: isPanelOpen ? 0 : sidebarWidthBesideTasks, listCount: showsTwoLists ? 2 : 1
        )
    }

    private var showsDetailsInPanel: Bool {
        layout == .panes && !showsTwoLists && (heldDetailsPanel ?? fitsDetailsPanel)
    }

    /// The first ID of the task in the panel.
    private var panelTaskID: String? { showsDetailsInPanel ? selectedTaskID.map(state.firstID(ofTask:)) : nil }

    private var panesAndDetails: some View {
        HStack(spacing: 0) {
            // Nothing closes the panel by a tap beside it, so what was typed
            // there is saved by any touch of the lists.
            panes.background(TouchWatcher {
                guard panelTaskID != nil else { return }
                isPanelInUse = false
                openTask.save(in: state, addsSubtask: false)
            })
            if let id = panelTaskID {
                HStack(spacing: 0) {
                    Divider().ignoresSafeArea()
                    TaskDetails(
                        state: state, pane: state.primaryPane, openTask: openTask, taskID: id, takesEsc: isPanelInUse
                    ) { selectedTaskID = nil }
                        // Each task has a draft and subtask pages of its own.
                        .id(id)
                }
                .frame(width: MainLayout.detailsPanelWidth)
                .background(TouchWatcher {
                    isPanelInUse = true
                    panelTouches += 1
                })
                .transition(.move(edge: .trailing))
            }
        }
        // Only as it opens and closes, not from one task to the next.
        .animation(reducesMotion ? nil : .snappy, value: panelTaskID == nil)
    }

    private var panes: some View {
        // The second list has its own bar only outside the split view: inside,
        // the bars of both become one.
        TaskPanes(
            showsSecond: showsTwoLists,
            sidebarWidth: sidebarWidthBesideTasks
        ) {
            NavigationSplitView(columnVisibility: $columnVisibility) {
                home.navigationSplitViewColumnWidth(Self.sidebarWidth)
            } detail: {
                Group {
                    if showsTwoLists { listSide(isSecond: false) } else { tasks() }
                }
                .navigationSplitViewColumnWidth(min: minListColumnWidth, ideal: minListColumnWidth)
            }
        } second: {
            listSide(isSecond: true)
        }
    }

    // MARK: - Two lists

    private var hasRoomForTwoLists: Bool { layout == .panes && MainLayout.hasRoomForTwoLists(in: windowSize) }

    /// In a window that got too narrow only the first shows, until there is
    /// room again.
    private var showsTwoLists: Bool {
        hasRoomForTwoLists && state.sideBySideListsEnabled && !state.taskLists.isEmpty
    }

    private var twoListsSwitch: Binding<Bool>? {
        guard hasRoomForTwoLists else { return nil }
        return Binding { state.sideBySideListsEnabled } set: { state.sideBySideListsEnabled = $0 }
    }

    /// One of the two.
    private func listSide(isSecond: Bool) -> some View {
        NavigationStack { tasks(isSecond: isSecond) }
            .background(TouchWatcher { if isSecondInUse != isSecond { useList(isSecond: isSecond) } })
    }

    private func choose(_ selection: Selection, isSecond: Bool) {
        guard isSecond else { return self.selection = selection }
        guard selection != state.selection(in: state.secondaryPane) else { return }
        secondTaskID = nil
        Task { await state.show(selection, in: state.secondaryPane) }
    }

    /// The first IDs of the tasks on screen.
    private var openTaskIDs: Set<String> {
        Set([selectedTaskID, showsTwoLists ? secondTaskID : nil].compactMap { $0.map(state.firstID(ofTask:)) })
    }

    /// The keys go there from now on.
    private func useList(isSecond: Bool) {
        let left = isSecond ? picks : secondPicks
        if !left.isSelecting { left.clear() }
        isSecondInUse = isSecond
    }

    private func perform(_ command: KeyCommand) {
        switch command {
        case .settings: showsSettings = true
        case .leftList, .rightList:
            let isSecond = command == .rightList
            guard showsTwoLists, isSecond != isSecondInUse else { return }
            useList(isSecond: isSecond)
            // Shows which list has the keys now.
            let entered = isSecond ? secondPicks : picks
            if (isSecond ? secondTaskID : selectedTaskID) == nil { entered.wantsCursor = true }
        default: break
        }
    }

    private var home: some View {
        HomeScreen(
            state: state,
            selection: $selection,
            showsSettings: $showsSettings,
            isSidebar: layout == .panes,
            showsChevrons: layout == .stack,
            addTask: addTask,
            open: open
        )
    }

    /// Into the list for new tasks, ready to type.
    private func addTask() {
        guard let list = state.newTaskList else { return }
        go(to: .list(list.id))
        wantsNewTask = true
    }

    /// A search result: its details, over its list.
    private func open(_ found: FoundTask) {
        // A popover takes the keyboard from the search by itself.
        if showsDetailsInPanel {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        revealedTaskID = found.task.id
        go(to: .list(found.list.id))
        selectedTaskID = found.task.id
    }

    /// At once from the saved tasks. `AppState` goes first, so that following
    /// `selection` finds nothing to change, and a new row opens in this list
    /// and not in the last one.
    private func go(to target: Selection) {
        openTask.save(in: state)
        state.showSaved(target, in: state.primaryPane)
        selection = target
        // `selection` may be the same as before.
        if layout == .panes, !fitsSidebar { columnVisibility = .detailOnly }
        Task { await state.refreshTasks(in: state.primaryPane) }
    }

    @ViewBuilder
    private func tasks(isSecond: Bool = false) -> some View {
        let pane = isSecond ? state.secondaryPane : state.primaryPane
        if state.selection(in: pane) != nil {
            TaskListScreen(
                state: state, pane: pane, openTask: openTask, picks: isSecond ? secondPicks : picks,
                selectedTaskID: isSecond ? $secondTaskID : $selectedTaskID,
                wantsNewTask: isSecond ? .constant(false) : $wantsNewTask,
                revealedTaskID: isSecond ? .constant(nil) : $revealedTaskID,
                hasOpenRequest: openRequests.target != nil,
                showsDetailsInPanel: showsDetailsInPanel,
                panelTouches: panelTouches,
                takesKeys: !showsTwoLists || isSecond == isSecondInUse,
                showsTwoLists: twoListsSwitch,
                choose: showsTwoLists ? { choose($0, isSecond: isSecond) } : nil
            )
        } else if !state.isOffline, state.isLoading || state.isShowingInitialTaskLoad {
            ProgressView()
        } else if state.taskLists.isEmpty, state.isOffline || state.errorMessage != nil {
            // The sidebar, which says it too, is hidden in portrait.
            CantLoadView(title: "Can't Load Your Lists") { await state.refreshEverything() }
        } else {
            ContentUnavailableView("No List Selected", systemImage: "list.bullet")
        }
    }

    /// Not under a sheet or a question, which has keys of its own.
    private var takesKeys: Bool { !showsSettings && !hold.isHeld }

    private var showsList: Bool { shown != nil && (layout != .stack || selection != nil) }

    private var fittingLayout: MainLayout { MainLayout(horizontal: sizeClass, vertical: verticalSizeClass) }

    private var layout: MainLayout { heldLayout ?? fittingLayout }

    private func adoptLayout() {
        guard !hold.isHeld else { return }
        if windowSize != .zero, heldDetailsPanel != fitsDetailsPanel { heldDetailsPanel = fitsDetailsPanel }
        guard heldLayout != fittingLayout else { return }
        // The new stack opens on the screen that was in use.
        compactColumn = selection != nil ? .detail : .sidebar
        heldLayout = fittingLayout
        followSelection()
    }

    // MARK: - Following the selection

    private func followSelection() {
        if isLaunching, shown != nil {
            isLaunching = false
            reopenLastList()
        }
        guard layout != .stack || selection != nil else { return }
        selection = shown
    }

    /// Back to where the last launch ended, unless that was the lists screen,
    /// or that list is gone and another one took its place. Only the stack can
    /// also be on the lists screen; the other layouts always show a list.
    private func reopenLastList() {
        guard layout == .stack, selection == nil, requested == nil, openRequests.target == nil,
              let shown, lastShown == shown.stored else { return }
        selection = shown
        compactColumn = .detail
    }

    /// The open task got its real ID from Google, or is gone.
    private func followSelectedTask() {
        guard let id = selectedTaskID, shown != nil else { return }
        let currentID = state.openTask(id, in: state.primaryPane)?.task.id
        if currentID != id { selectedTaskID = currentID }
    }

    private func openRequested() {
        func isLoaded(_ id: String) -> Bool { state.taskLists.contains { $0.id == id } }
        if let id = requestedSecondListID, isLoaded(id) {
            requestedSecondListID = nil
            choose(.list(id), isSecond: true)
        }
        guard let requested, !state.taskLists.isEmpty else { return }
        if case .list(let id) = requested, !isLoaded(id) { return }
        self.requested = nil
        selection = requested
        // Else once its tasks show.
        if requested == shown { openRequestedTask() }
    }

    private func openRequestedTask() {
        guard let id = requestedTaskID, requested == nil,
              state.openTask(id, in: state.primaryPane) != nil else { return }
        requestedTaskID = nil
        selectedTaskID = id
    }

    /// Waits for the lists, when the request launched the app, and for an
    /// open sheet to close. A list that is gone by now opens nothing, a task
    /// that is gone just its list.
    private func openTarget() {
        guard !state.taskLists.isEmpty, let target = openRequests.take(isHeld: hold.isHeld) else { return }
        switch target.selection {
        case .list(let id): guard state.taskLists.contains(where: { $0.id == id }) else { return }
        case .view(let id): guard state.view(withID: id) != nil else { return }
        }
        openTask.save(in: state)
        showsSettings = false
        // At once from the saved tasks. `AppState` goes first, so that
        // following `selection` finds nothing to change.
        state.showSaved(target.selection, in: state.primaryPane)
        selection = target.selection
        // Also when that list was on screen already, under the lists.
        if layout == .panes, !fitsSidebar { columnVisibility = .detailOnly }
        let taskID = { target.taskID.flatMap { state.openTask($0, in: state.primaryPane)?.task.id } }
        selectedTaskID = taskID()
        let isTaskKnown = selectedTaskID != nil
        Task {
            await state.refreshTasks(in: state.primaryPane)
            // Not known until now, unless the user went elsewhere meanwhile.
            if !isTaskKnown, selection == target.selection, selectedTaskID == nil { selectedTaskID = taskID() }
        }
    }
}

/// Takes the keys while nothing covers the lists.
private struct KeyInput: ViewModifier {
    let keys: KeyCommands?
    let isActive: Bool
    let showsList: Bool
    let showsTwoLists: Bool
    let perform: (KeyCommand) -> Void

    func body(content: Content) -> some View {
        content
            .background { if let keys { KeyCatcher(keys: keys) } }
            .onChange(of: isActive, initial: true) { keys?.isActive = isActive }
            .onChange(of: showsList, initial: true) { keys?.showsList = showsList }
            .onChange(of: showsTwoLists, initial: true) { keys?.showsTwoLists = showsTwoLists }
            .onDisappear { keys?.isActive = false }
            .onChange(of: keys?.pressCount) { keys?.take(where: \.isForMainScreen).forEach(perform) }
    }
}

/// The open task of the second list got its real ID from Google, or is gone.
private struct FollowsOpenTask: ViewModifier {
    let state: AppState
    let pane: TaskListPane
    @Binding var taskID: String?
    let picks: TaskPicks

    func body(content: Content) -> some View {
        content
            .onChange(of: pane.tasks) { follow() }
            .onChange(of: taskID.flatMap { state.openTask($0, in: pane)?.task.id }) { follow() }
            .onChange(of: state.adoptedTaskIDs) { picks.follow(state.adoptedTaskIDs) }
            .onChange(of: state.selection(in: pane)) { picks.clear() }
    }

    private func follow() {
        guard let id = taskID else { return }
        let currentID = state.openTask(id, in: pane)?.task.id
        if currentID != id { taskID = currentID }
    }
}
