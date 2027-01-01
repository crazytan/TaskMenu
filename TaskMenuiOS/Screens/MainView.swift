import SwiftUI

/// The lists and the tasks of one of them: side by side on iPad, one after the
/// other on iPhone. A task's details open over them.
struct MainView: View {
    let state: AppState
    let openRequests: OpenRequests
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.scenePhase) private var scenePhase
    /// The highlighted list or view. Nil on iPhone while the lists screen shows.
    @State private var selection: Selection?
    /// The task whose details are open.
    @State private var selectedTaskID: String?
    @State private var openTask = OpenTask()
    @State private var showsSettings: Bool
    /// New Task on the lists screen: the list starts with a row to type in.
    @State private var wantsNewTask = false
    /// A search result to scroll to in its list.
    @State private var revealedTaskID: String?
    /// `--list` or `--view` of the testing mode, until the lists are there.
    @State private var requested: Selection?
    /// `--task`, until its list is there.
    @State private var requestedTaskID: String?
    @State private var compactColumn = NavigationSplitViewColumn.sidebar
    @State private var columnVisibility = NavigationSplitViewVisibility.automatic
    @State private var hasRoomForSidebar = false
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

    private var pane: TaskListPane { state.primaryPane }

    /// One screen at a time: iPhone, and a narrow iPad window.
    private var isStack: Bool { sizeClass != .regular }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $compactColumn) {
            HomeScreen(
                state: state, selection: $selection, showsSettings: $showsSettings, isSidebar: !isStack,
                addTask: addTask, open: open
            )
            .navigationSplitViewColumnWidth(MainLayout.sidebarWidth)
        } detail: {
            tasks
        }
        // Without the keyboard, which would make a window look wide.
        .background {
            GeometryReader { proxy in
                Color.clear.onChange(of: MainLayout.hasRoomForSidebar(in: proxy.size), initial: true) { _, hasRoom in
                    hasRoomForSidebar = hasRoom
                    columnVisibility = hasRoom ? .all : .detailOnly
                }
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showsSettings) { SettingsScreen(state: state) }
        // What is typed in the open task is saved when the app leaves the
        // foreground, when the task closes, and before Settings, where signing
        // out counts what is not saved yet. Control Center and the app switcher
        // only make it inactive: a subtask being typed stays in its field.
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { openTask.save(in: state, addsSubtask: phase == .background) }
        }
        .onChange(of: showsSettings) { _, isShown in if isShown { openTask.save(in: state) } }
        .onChange(of: openTaskIDs) { _, ids in openTask.close(allBut: ids, in: state) }
        .onDisappear { openTask.close(allBut: [], in: state) }
        .onChange(of: selection) { previous, selection in
            lastShown = selection?.stored
            guard let selection else {
                if isStack { selectedTaskID = nil }
                return
            }
            compactColumn = .detail
            // It covers most of the list.
            if !isStack, !hasRoomForSidebar { columnVisibility = .detailOnly }
            if selection != state.selection(in: pane) {
                selectedTaskID = nil
                Task { await state.show(selection, in: pane) }
            } else if previous == nil {
                // Coming back to the same list: a search typed there is over.
                pane.searchText = ""
            }
        }
        .onChange(of: compactColumn) { _, column in
            if isStack, column == .sidebar { selection = nil }
        }
        .onChange(of: sizeClass) {
            // The new stack opens on the screen that was in use.
            compactColumn = selection != nil ? .detail : .sidebar
            followSelection()
        }
        // The list on screen can go away (deleted elsewhere, account removed);
        // `AppState` then moves to another one.
        .onChange(of: state.selection(in: pane), initial: true) { followSelection() }
        .onChange(of: state.taskLists, initial: true) {
            openRequested()
            openTarget()
        }
        .onChange(of: openRequests.target) {
            guard openRequests.target != nil else { return }
            // The open task closes first; the target follows once it has.
            selectedTaskID = nil
            openTarget()
        }
        .onChange(of: selectedTaskID) { openTarget() }
        .onChange(of: pane.tasks) {
            followSelectedTask()
            openRequestedTask()
        }
        // A view can hide the open task, so its tasks alone are not enough.
        .onChange(of: selectedTaskID.flatMap { state.openTask($0, in: pane)?.task.id }) { followSelectedTask() }
    }

    @ViewBuilder
    private var tasks: some View {
        if state.selection(in: pane) != nil {
            TaskListScreen(
                state: state, pane: pane, openTask: openTask, selectedTaskID: $selectedTaskID,
                wantsNewTask: $wantsNewTask, revealedTaskID: $revealedTaskID
            )
        } else if !state.isOffline, state.isLoading || state.isShowingInitialTaskLoad {
            ProgressView()
        } else if state.taskLists.isEmpty, state.isOffline || state.errorMessage != nil {
            // The sidebar, which says it too, is hidden on an upright iPad.
            CantLoadView(title: "Can't Load Your Lists") { await state.refreshEverything() }
        } else {
            ContentUnavailableView("No List Selected", systemImage: "list.bullet")
        }
    }

    private func followSelection() {
        let shown = state.selection(in: pane)
        if isLaunching, let shown {
            isLaunching = false
            // Back to where the last launch ended, unless that was the lists
            // screen, or that list is gone and another one took its place.
            if isStack, requested == nil, openRequests.target == nil, lastShown == shown.stored { selection = shown }
        }
        // On iPhone the lists screen stays until a list is picked.
        guard !isStack || selection != nil else { return }
        selection = shown
    }

    /// Into the list for new tasks, ready to type.
    private func addTask() {
        guard let list = state.newTaskList else { return }
        go(to: .list(list.id))
        wantsNewTask = true
    }

    /// A search result: its details, over its list.
    private func open(_ found: FoundTask) {
        revealedTaskID = found.task.id
        go(to: .list(found.list.id))
        selectedTaskID = found.task.id
    }

    /// At once from the saved tasks. `AppState` goes first, so that following
    /// `selection` finds nothing to change, and a new row opens in this list
    /// and not in the last one.
    private func go(to target: Selection) {
        state.showSaved(target, in: pane)
        selection = target
        // `selection` may be the same as before.
        if !isStack, !hasRoomForSidebar { columnVisibility = .detailOnly }
        Task { await state.refreshTasks(in: pane) }
    }

    private func openRequested() {
        guard let requested, !state.taskLists.isEmpty else { return }
        if case .list(let id) = requested, !state.taskLists.contains(where: { $0.id == id }) { return }
        self.requested = nil
        selection = requested
        // Else once its tasks show.
        if requested == state.selection(in: pane) { openRequestedTask() }
    }

    // MARK: - The open task

    /// Its first ID, as `OpenTask` knows it.
    private var openTaskIDs: Set<String> { Set([selectedTaskID].compactMap { $0.map(state.firstID(ofTask:)) }) }

    /// The open task got its real ID from Google, or is gone.
    private func followSelectedTask() {
        guard let id = selectedTaskID, state.selection(in: pane) != nil else { return }
        let currentID = state.openTask(id, in: pane)?.task.id
        if currentID != id { selectedTaskID = currentID }
    }

    private func openRequestedTask() {
        guard let id = requestedTaskID, requested == nil, state.openTask(id, in: pane) != nil else { return }
        requestedTaskID = nil
        selectedTaskID = id
    }

    /// Waits for the lists, when the request launched the app, and for the
    /// open task to close. A list that is gone by now opens nothing, a task
    /// that is gone just its list.
    private func openTarget() {
        guard selectedTaskID == nil, !state.taskLists.isEmpty, let target = openRequests.take() else { return }
        switch target.selection {
        case .list(let id): guard state.taskLists.contains(where: { $0.id == id }) else { return }
        case .view(let id): guard state.view(withID: id) != nil else { return }
        }
        openTask.save(in: state)
        showsSettings = false
        // At once from the saved tasks. `AppState` goes first, so that
        // following `selection` finds nothing to change.
        state.showSaved(target.selection, in: pane)
        selection = target.selection
        // Also when that list was on screen already, under the lists.
        if !isStack, !hasRoomForSidebar { columnVisibility = .detailOnly }
        let taskID = { target.taskID.flatMap { state.openTask($0, in: pane)?.task.id } }
        selectedTaskID = taskID()
        let isTaskKnown = selectedTaskID != nil
        Task {
            await state.refreshTasks(in: pane)
            // Not known until now, unless the user went elsewhere meanwhile.
            if !isTaskKnown, selection == target.selection, selectedTaskID == nil { selectedTaskID = taskID() }
        }
    }
}

/// How the lists and the tasks share the window.
enum MainLayout {
    static let sidebarWidth: CGFloat = 320
    static let minListWidth: CGFloat = 320

    /// Whether the sidebar fits beside the tasks. Upright it stays behind its
    /// button.
    static func hasRoomForSidebar(in window: CGSize) -> Bool {
        window.width > window.height && window.width >= sidebarWidth + minListWidth
    }
}
