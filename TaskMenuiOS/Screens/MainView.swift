import SwiftUI

/// The lists and the tasks of one of them: side by side on iPad, one after the
/// other on iPhone.
struct MainView: View {
    let state: AppState
    let openRequests: OpenRequests
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The highlighted list. Nil on iPhone while the lists screen shows.
    @State private var selection: Selection?
    @State private var showsSettings: Bool
    /// New Task on the lists screen: the list starts with a row to type in.
    @State private var wantsNewTask = false
    /// `--list` of the testing mode, until the lists are there.
    @State private var requestedListID: String?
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
        _requestedListID = State(initialValue: options.listID)
    }

    private var pane: TaskListPane { state.primaryPane }

    /// One screen at a time: iPhone, and a narrow iPad window.
    private var isStack: Bool { sizeClass != .regular }

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $compactColumn) {
            HomeScreen(
                state: state, selection: $selection, showsSettings: $showsSettings, isSidebar: !isStack,
                addTask: addTask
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
        .onChange(of: selection) { previous, selection in
            lastShown = selection?.stored
            guard let selection else { return }
            compactColumn = .detail
            // It covers most of the list.
            if !isStack, !hasRoomForSidebar { columnVisibility = .detailOnly }
            if selection != state.selection(in: pane) {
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
            openRequestedList()
            openTarget()
        }
        .onChange(of: openRequests.target) { openTarget() }
    }

    @ViewBuilder
    private var tasks: some View {
        if state.selection(in: pane) != nil {
            TaskListScreen(state: state, pane: pane, wantsNewTask: $wantsNewTask)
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
            if isStack, requestedListID == nil, openRequests.target == nil, lastShown == shown.stored { selection = shown }
        }
        // On iPhone the lists screen stays until a list is picked.
        guard !isStack || selection != nil else { return }
        selection = shown
    }

    /// Into the list for new tasks, ready to type.
    private func addTask() {
        guard let list = state.newTaskList else { return }
        pane.searchText = ""
        // At once, so that the row opens in this list and not in the last one.
        state.selectListWithoutRefresh(list.id, in: pane)
        selection = .list(list.id)
        wantsNewTask = true
        Task { await state.refreshTasks(in: pane) }
    }

    private func openRequestedList() {
        guard let id = requestedListID, state.taskLists.contains(where: { $0.id == id }) else { return }
        requestedListID = nil
        selection = .list(id)
    }

    /// Waits for the lists, when the request launched the app. A list that is
    /// gone by now opens nothing.
    private func openTarget() {
        guard !state.taskLists.isEmpty, let target = openRequests.take() else { return }
        switch target.selection {
        case .list(let id): guard state.taskLists.contains(where: { $0.id == id }) else { return }
        }
        showsSettings = false
        selection = target.selection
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
