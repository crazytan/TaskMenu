import SwiftUI

/// The lists and the tasks of one of them, laid out as `MainLayout` says. A
/// task's details open in a sheet, or on iPad in place of the tasks.
struct MainView: View {
    let state: AppState
    let openRequests: OpenRequests
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    /// The highlighted list or view. Nil on iPhone while the lists screen shows.
    @State private var selection: Selection?
    /// The task whose details are open and, on iPad, the subtasks opened from
    /// it, by the first ID each had.
    @State private var path: [String] = []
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
    @State private var hold = LayoutHold()
    @Environment(KeyCommands.self) private var keys: KeyCommands?
    /// The layout on screen; nil until the first one is chosen.
    @State private var heldLayout: MainLayout?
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
    }

    private var selectedTaskID: String? {
        get { path.first }
        nonmutating set { path = newValue.map { [state.firstID(ofTask: $0)] } ?? [] }
    }

    private var shown: Selection? { state.selection(in: state.primaryPane) }

    var body: some View {
        openingRequests(followingSelection(savingTyped(adoptingLayout(withKeys(layouts)))))
            .environment(hold)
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
            case .panes: panes
            }
        }
    }

    private func withKeys(_ content: some View) -> some View {
        content
            .modifier(KeyInput(
                keys: keys, isActive: takesKeys, showsList: showsList, perform: perform
            ))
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
            .onChange(of: fittingLayout, initial: true) { adoptLayout() }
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
            .onChange(of: path) { _, path in openTask.close(allBut: Set(path), in: state) }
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
                if layout == .panes, !hasRoomForSidebar { columnVisibility = .detailOnly }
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
                closeMissingTasks()
                openRequestedTask()
            }
            // A view can hide the open task, so its tasks alone are not enough.
            .onChange(of: path.last.map { state.openTask($0, in: state.primaryPane) == nil }) { closeMissingTasks() }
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
        MainLayout.hasRoomForSidebar(in: windowSize, sidebarWidth: Self.sidebarWidth)
    }

    /// iPad.
    private var panes: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            home.navigationSplitViewColumnWidth(Self.sidebarWidth)
        } detail: {
            NavigationStack(path: $path) {
                tasks().navigationDestination(for: String.self) { details($0).id($0) }
            }
        }
    }

    private func details(_ id: String) -> some View {
        TaskDetailPage(state: state, pane: state.primaryPane, openTask: openTask, id: id, isPushed: true) { task in
            let next = state.firstID(ofTask: task.id)
            // Back to the parent it was opened from, not another copy of it.
            if let index = path.firstIndex(of: next) { path.removeSubrange((index + 1)...) } else { path.append(next) }
        } leave: {
            // Only itself: another task can be open by now.
            if let index = path.firstIndex(of: id) { path.removeSubrange(index...) }
        } close: {
            path = []
        }
    }

    private func perform(_ command: KeyCommand) {
        switch command {
        case .settings: showsSettings = true
        default: break
        }
    }

    private var home: some View {
        HomeScreen(
            state: state,
            selection: Binding { selection } set: {
                // The list that shows already: back to it from a task.
                if $0 == selection { selectedTaskID = nil }
                selection = $0
            },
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
        let isInShownList = selection == .list(found.list.id)
        revealedTaskID = found.task.id
        go(to: .list(found.list.id))
        openDetails(of: found.task.id, isInShownList: isInShownList)
    }

    /// On iPad another list in the sidebar empties the stack beside it, so
    /// there the task waits for that.
    private func openDetails(of id: String, isInShownList: Bool) {
        guard layout == .panes, !isInShownList else { return selectedTaskID = id }
        selectedTaskID = nil
        let list = selection
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            if selection == list, selectedTaskID == nil { selectedTaskID = id }
        }
    }

    /// At once from the saved tasks. `AppState` goes first, so that following
    /// `selection` finds nothing to change, and a new row opens in this list
    /// and not in the last one.
    private func go(to target: Selection) {
        openTask.save(in: state)
        state.showSaved(target, in: state.primaryPane)
        selection = target
        // `selection` may be the same as before.
        if layout == .panes, !hasRoomForSidebar { columnVisibility = .detailOnly }
        Task { await state.refreshTasks(in: state.primaryPane) }
    }

    @ViewBuilder
    private func tasks() -> some View {
        if shown != nil {
            TaskListScreen(
                state: state, pane: state.primaryPane, openTask: openTask, picks: picks,
                selectedTaskID: Binding { selectedTaskID } set: { selectedTaskID = $0 }, wantsNewTask: $wantsNewTask, revealedTaskID: $revealedTaskID,
                hasOpenRequest: openRequests.target != nil, pushesDetails: layout == .panes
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

    private var showsList: Bool {
        shown != nil && (layout != .stack || selection != nil) && (layout != .panes || path.isEmpty)
    }

    private var fittingLayout: MainLayout { MainLayout(horizontal: sizeClass, vertical: verticalSizeClass) }

    private var layout: MainLayout { heldLayout ?? fittingLayout }

    private func adoptLayout() {
        guard !hold.isHeld, heldLayout != fittingLayout else { return }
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

    private func closeMissingTasks() {
        guard shown != nil, path.contains(where: { state.openTask($0, in: state.primaryPane) == nil }) else { return }
        path.removeAll { state.openTask($0, in: state.primaryPane) == nil }
    }

    private func openRequested() {
        func isLoaded(_ id: String) -> Bool { state.taskLists.contains { $0.id == id } }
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
        // The list can be new as well.
        openDetails(of: id, isInShownList: false)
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
        let isInShownList = selection == target.selection
        // At once from the saved tasks. `AppState` goes first, so that
        // following `selection` finds nothing to change.
        state.showSaved(target.selection, in: state.primaryPane)
        selection = target.selection
        // Also when that list was on screen already, under the lists.
        if layout == .panes, !hasRoomForSidebar { columnVisibility = .detailOnly }
        let taskID = { target.taskID.flatMap { state.openTask($0, in: state.primaryPane)?.task.id } }
        let knownID = taskID()
        if let knownID { openDetails(of: knownID, isInShownList: isInShownList) } else { selectedTaskID = nil }
        Task {
            await state.refreshTasks(in: state.primaryPane)
            // Not known until now, unless the user went elsewhere meanwhile.
            if knownID == nil, selection == target.selection, selectedTaskID == nil { selectedTaskID = taskID() }
        }
    }
}

/// Takes the keys while nothing covers the lists.
private struct KeyInput: ViewModifier {
    let keys: KeyCommands?
    let isActive: Bool
    let showsList: Bool
    let perform: (KeyCommand) -> Void

    func body(content: Content) -> some View {
        content
            .background { if let keys { KeyCatcher(keys: keys) } }
            .onChange(of: isActive, initial: true) { keys?.isActive = isActive }
            .onChange(of: showsList, initial: true) { keys?.showsList = showsList }
            .onDisappear { keys?.isActive = false }
            .onChange(of: keys?.pressCount) { keys?.take(where: \.isForMainScreen).forEach(perform) }
    }
}
