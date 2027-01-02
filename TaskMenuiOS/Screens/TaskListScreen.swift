import SwiftUI

/// The tasks of one list or view, which are typed right in the list.
struct TaskListScreen: View {
    let state: AppState
    @Bindable var pane: TaskListPane
    let openTask: OpenTask
    let picks: TaskPicks
    /// The task whose details are open.
    @Binding var selectedTaskID: String?
    /// Set to start typing a new task as soon as the list is there.
    @Binding var wantsNewTask: Bool
    /// Set to scroll to a task as soon as the list is there.
    @Binding var revealedTaskID: String?
    /// A tapped reminder waits for the typing to end: that ends it.
    var hasOpenRequest = false
    /// `MainView` shows the details beside the list, which stays in use.
    var showsDetailsInPanel = false
    /// A touch there ends the typing here.
    var panelTouches = 0
    /// Of two lists, the one used last gets the keys.
    var takesKeys = true
    /// Set where a second list has room.
    var showsTwoLists: Binding<Bool>?
    /// Set with two lists on screen: the title then picks what this one shows.
    var choose: ((Selection) -> Void)?
    @AppStorage("showsCompletedTasks") private var listsShowCompleted = true
    /// Whether the completed tasks show at the end.
    @AppStorage("expandsCompletedTasks") private var keepsCompletedExpanded = false
    /// The list whose completed tasks opened to scroll to one of them.
    @State private var expandedToReveal: Selection?
    @State private var tasksToDelete: [TaskItem] = []
    @State private var isSearchOpen = false
    /// Set to open search once its field is back in the bar.
    @State private var wantsSearch = false
    @State private var barShrink = BarShrink()
    @Environment(KeyCommands.self) private var keys: KeyCommands?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.windowWidth) private var windowWidth
    /// The rows as just dropped, for one update. The list shows that order by
    /// itself and only leaves it when its data changes, so a refused drop
    /// would stay on screen.
    @State private var droppedRows: [TaskListTaskEntry]?
    @State private var tickPause = TickPause()
    /// The row being typed in.
    @State private var edit: InlineEdit?
    @State private var frames = RowFrames()
    /// Of the open task, which can be open before its row is in place.
    @State private var openRowFrame: CGRect?
    /// Of this screen in the window: the details point at a row from there.
    @State private var frame = CGRect.zero
    /// Whether the title in the list is scrolled away, so the bar shows it.
    @State private var isTitleHidden = false
    /// Of a `TaskCheckbox`.
    @ScaledMetric(relativeTo: .body) private var checkboxWidth: CGFloat = 28

    nonisolated private static let space = "task-list"

    private var title: String { state.selection(in: pane) == nil ? "" : state.paneTitle(pane) }

    private var fixedView: FixedView? { state.fixedView(in: pane) }

    /// The headings change at midnight even if the tasks stay the same.
    private var now: Date { pane.viewDay ?? state.now }

    /// A view says itself which tasks it has.
    private var showsCompleted: Bool { fixedView != nil || listsShowCompleted || expandsForRevealed }

    private var expandsForRevealed: Bool {
        expandedToReveal != nil && expandedToReveal == state.selection(in: pane)
    }

    private var expandsCompleted: Bool { keepsCompletedExpanded || expandsForRevealed }

    var body: some View {
        let held = tickPause.rows(for: TickPause.Shown(state: state, pane: pane, showsCompleted: showsCompleted))
        let rows = held ?? TaskRows(state: state, pane: pane, showsCompleted: showsCompleted)
        // A search shows every match.
        let active = pane.isSearching ? rows.active : rows.active(folding: pane.collapsedTaskIDs)
        let shown = active.map(\.task) + (expandsCompleted || pane.isSearching ? rows.completed.map(\.task) : [])
        let list = laidOut(list(rows, active: active, isHeld: held != nil))
        let searchable = withSearchAndTitle(followingChanges(list, isEmpty: rows.isEmpty), shown: shown)
        withSheets(withBars(followingKeys(searchable, shown: shown), shown: shown))
    }

    // `body` in parts: in one piece it takes the compiler too long.

    private func laidOut(_ content: some View) -> some View {
        content
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 40)
            .contentMargins(.top, 0, for: .scrollContent)
            .coordinateSpace(.named(Self.space))
            // The keyboard stays until the typing ends.
            .scrollDismissesKeyboard(edit == nil ? .automatic : .never)
            .onChange(of: droppedRows?.map(\.task.id)) { withAnimation { droppedRows = nil } }
            .simultaneousGesture(
                SpatialTapGesture(coordinateSpace: .global).onEnded { tap in
                    if let id = editedRowID, frames.byRow[id]?.contains(tap.location) != true { endEditing() }
                },
                including: edit == nil ? .subviews : .all
            )
    }

    private func followingChanges(_ content: some View, isEmpty: Bool) -> some View {
        content
            .onChange(of: pane.searchText) { if pane.isSearching, edit?.isNew != true { endEditing() } }
            .onChange(of: state.selection(in: pane)) { _, selection in
                if edit?.shownIn != selection { endEditing() }
            }
            .onChange(of: scenePhase) { _, phase in if phase == .background { endEditing() } }
            .onChange(of: hasOpenRequest) { if hasOpenRequest { endEditing() } }
            .onChange(of: panelTouches) { endEditing() }
            .onChange(of: pane.tasks) { followEditedTask() }
            .onChange(of: wantsNewTask, initial: true) {
                guard wantsNewTask else { return }
                wantsNewTask = false
                startNewTask()
            }
            .onDisappear { endEditing() }
            .overlay { if isEmpty, edit == nil { emptyState } }
    }

    private func withSearchAndTitle(_ content: some View, shown: [TaskItem]) -> some View {
        content
            .shrinksBar($barShrink)
            .onChange(of: state.selection(in: pane)) { barShrink = BarShrink() }
            .refreshable { await state.refreshShownList(in: pane) }
            .searchable(text: $pane.searchText, isPresented: $isSearchOpen, prompt: fixedView == nil ? "Search this list" : "Search this view")
            // With two lists the title is also the menu of lists.
            .navigationTitle(
                picks.isSelecting ? selectionTitle(shown) : (choose != nil || isTitleHidden ? title : "")
            )
            .navigationBarBackButtonHidden(picks.isSelecting)
            .navigationBarTitleDisplayMode(.inline)
            .modifier(TitleMenu(state: state, pane: pane, choose: choose))
    }

    private func followingKeys(_ content: some View, shown: [TaskItem]) -> some View {
        content
            .onChange(of: selectedTaskID) { if selectedTaskID != nil { picks.clear() } }
            .onChange(of: keys?.pressCount) { performKeys(on: shown) }
            .onChange(of: picks.wantsCursor) { picks.placeCursor(in: shown.map(\.id)) }
    }

    private func withBars(_ content: some View, shown: [TaskItem]) -> some View {
        content
            .toolbar { toolbar(shown) }
            .toolbar { searchRow }
            .toolbar(isBarSmall ? .hidden : .automatic, for: BarStyle.placement)
            .onChange(of: isBarSmall) {
                guard wantsSearch, !isBarSmall else { return }
                wantsSearch = false
                Task { isSearchOpen = true }
            }
            .safeAreaInset(edge: .top) { if isBarSmall, !BarStyle.isPhone { smallTitle } }
            .safeAreaInset(edge: .bottom) { bottomBar(shown) }
            .holdsLayout(while: !tasksToDelete.isEmpty || edit != nil || openedTask.wrappedValue != nil)
    }

    private func withSheets(_ content: some View) -> some View {
        let details = detailsPlace
        return content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            .popover(
                item: openedTask,
                attachmentAnchor: .rect(.rect(details.anchor)),
                // The side of the details that has the arrow, on iOS: leading
                // opens them to the right of the anchor.
                arrowEdge: details.opensRight ? .leading : .trailing
            ) { opened in
                TaskDetails(state: state, pane: pane, openTask: openTask, taskID: opened.id) { selectedTaskID = nil }
                    // One task can follow another without the details closing
                    // in between. Each has a draft and subtask pages of its own.
                    .id(opened.id)
                    .frame(minWidth: 320, idealWidth: Self.detailsWidth, minHeight: 320, idealHeight: 680)
                    .presentationCompactAdaptation(.sheet)
            }
            .deleteConfirmation(
                of: tasksToDelete,
                haveSubtasks: tasksToDelete.contains { task in
                    state.listID(ofTaskID: task.id, in: pane).map { !state.subtasks(of: task.id, inList: $0).isEmpty } ?? false
                },
                isPresented: Binding { !tasksToDelete.isEmpty } set: { if !$0 { tasksToDelete = [] } }
            ) { [tasksToDelete] in
                if picks.isSelecting { withAnimation { picks.clear() } }
                openTask.save(in: state)
                if tasksToDelete.count == 1 {
                    await state.deleteTask(tasksToDelete[0], in: pane)
                } else {
                    await state.deleteTasks(tasksToDelete, in: pane)
                }
            }
    }

    private func list(_ rows: TaskRows, active: [TaskListTaskEntry], isHeld: Bool) -> some View {
        let parentIDs = pane.isSearching ? [] : rows.parentIDs
        let sections = TaskSection.make(
            droppedRows ?? active, in: fixedView, now: now,
            listID: { state.listID(ofTaskID: $0, in: pane) },
            rowID: { state.firstID(ofTask: $0) },
            newRow: edit.flatMap { $0.isNew ? TaskSection.NewRow(listID: $0.listID, parentID: $0.parentID) : nil }
        )
        return ScrollViewReader { proxy in
            List {
                header
                ForEach(sections) { section in
                    if let heading = section.heading { headingRow(heading, isFirst: section.start == 0) }
                    ForEach(section.rows) {
                        switch $0 {
                        case .task(let entry, let id):
                            row(entry, id: id, heading: section.heading, isParent: parentIDs.contains(entry.task.id))
                        case .newTask: if let edit { newTaskRow(edit) }
                        }
                    }
                    // While typing the rows are not in their places.
                    .onMove(perform: canDrag && edit == nil && !picks.isSelecting
                        ? { source, offset in
                            move(
                                active, from: IndexSet(source.map { $0 + section.start }),
                                to: offset + section.start, isHeld: isHeld
                            )
                        }
                        : nil)
                }
                if !rows.completed.isEmpty {
                    completedHeader(count: rows.completed.count)
                    if expandsCompleted || pane.isSearching {
                        ForEach(rows.completed, id: \.task.id) { row($0, id: $0.task.id, heading: nil, isParent: false) }
                    }
                }
            }
            .onChange(of: picks.cursor) {
                if let cursor = picks.cursor { withAnimation { proxy.scrollTo(state.firstID(ofTask: cursor)) } }
            }
            // Known once the list on screen is the task's own.
            .onChange(of: revealedTaskID.flatMap { id in pane.tasks.first { $0.id == id } }, initial: true) { _, task in
                guard let task, pane.selectedListId != nil else { return }
                revealedTaskID = nil
                if let parentID = task.parent { pane.expandTask(parentID) }
                if task.isCompleted { expandedToReveal = state.selection(in: pane) }
                // After the rows this opens are there.
                Task { withAnimation { proxy.scrollTo(state.firstID(ofTask: task.id), anchor: .center) } }
            }
            // Its place can be far down the list, or change with its parent,
            // and every task added moves it down, under the keyboard at last.
            .onChange(of: edit.map { "\($0.isNew) \($0.parentID ?? "") \($0.listID) \($0.addedCount)" }) {
                if edit?.isNew == true { withAnimation { proxy.scrollTo(TaskListRow.newTaskID, anchor: .center) } }
            }
            .onChange(of: selectedTaskID, initial: true) {
                // Opened from elsewhere: the details point at its row.
                if let id = selectedTaskID.map(state.firstID(ofTask:)), frames.byRow[id] == nil { proxy.scrollTo(id) }
            }
        }
    }

    // MARK: - Bars

    @ToolbarContentBuilder
    private func toolbar(_ shown: [TaskItem]) -> some ToolbarContent {
        if picks.isSelecting {
            ToolbarItem(placement: .topBarLeading) {
                let all = Set(shown.map(\.id))
                let hasAll = !all.isEmpty && all.isSubset(of: picks.ids)
                Button(hasAll ? "Deselect All" : "Select All") { picks.startSelecting(hasAll ? [] : all) }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { withAnimation { picks.clear() } }
            }
        } else if edit != nil {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", systemImage: "checkmark") { endEditing() }
            }
        } else {
            ToolbarItem(placement: .primaryAction) {
                if fixedView == nil {
                    ListMenu(
                        state: state, pane: pane, showsCompleted: $listsShowCompleted, showsTwoLists: showsTwoLists,
                        select: select
                    )
                } else {
                    ViewMenu(showsTwoLists: showsTwoLists, select: select)
                }
            }
            if !BarStyle.isPhone, canAddTasks {
                ToolbarItem(placement: .primaryAction) { newTaskButton }
            }
        }
    }

    /// Search and New Task in one row at the bottom, on iPhone.
    @ToolbarContentBuilder
    private var searchRow: some ToolbarContent {
        if #available(iOS 26, *), BarStyle.floats {
            DefaultToolbarItem(kind: .search, placement: .bottomBar)
            if canAddTasks, !picks.isSelecting, edit == nil {
                ToolbarSpacer(.fixed, placement: .bottomBar)
                ToolbarItem(placement: .bottomBar) { newTaskButton }
            }
        }
    }

    private var newTaskButton: some View {
        Button("New Task", systemImage: "plus", action: startNewTask)
            .tint(.accentColor)
            .disabled(state.listsForNewTask(in: pane).isEmpty)
    }

    private var canAddTasks: Bool { fixedView != .completed }

    /// A search keeps its field in sight, also once the keyboard is gone.
    private var isBarSmall: Bool {
        barShrink.isSmall && edit == nil && !picks.isSelecting && !isSearchOpen && !pane.isSearching
    }

    /// A hidden field can't take the keyboard.
    private func openSearch() {
        guard isBarSmall else { return isSearchOpen = true }
        wantsSearch = true
        barShrink = BarShrink()
    }

    /// What is left of the top bar on iPad, as the address in Safari. A tap
    /// brings the bar back.
    private var smallTitle: some View {
        Button { barShrink = BarShrink() } label: {
            Text(title)
                .font(.footnote)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .frosted()
                .padding(.bottom, 4)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .background(.bar)
        .accessibilityHint("Shows the buttons and search")
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .transition(.opacity)
    }

    /// The buttons for the row being typed in, the actions on the selected
    /// tasks, or what is left of the search row while scrolling.
    @ViewBuilder
    private func bottomBar(_ shown: [TaskItem]) -> some View {
        if picks.isSelecting {
            let tasks = picks.targets(in: shown, openTask: nil)
            SelectionBar(tasks: tasks, destinations: destinations(for: tasks)) { done in
                withAnimation { picks.clear() }
                Task { await state.setTasksCompleted(done, tasks, in: pane) }
            } move: { list in
                move(tasks, to: list)
            } delete: {
                tasksToDelete = tasks
            }
        } else if let edit {
            editBar(edit)
        } else if isBarSmall, BarStyle.floats {
            SmallBar {
                if canAddTasks {
                    SmallBarButton(title: "New Task", symbol: "plus", action: startNewTask)
                        .disabled(state.listsForNewTask(in: pane).isEmpty)
                }
                SmallBarButton(title: "Search", symbol: "magnifyingglass") {
                    openSearch()
                }
            }
        } else if BarStyle.isPhone, !BarStyle.floats, canAddTasks {
            HStack {
                NewTaskButton(action: startNewTask).disabled(state.listsForNewTask(in: pane).isEmpty)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.bar)
        }
    }

    // MARK: - Details

    /// By the first ID a task had, so that the details stay open when Google
    /// gives it its real one.
    private struct OpenedTask: Identifiable {
        let id: String
    }

    private var openTaskID: String? { selectedTaskID.map(state.firstID(ofTask:)) }

    private var openedTask: Binding<OpenedTask?> {
        Binding {
            showsDetailsInPanel ? nil : openTaskID.map(OpenedTask.init)
        } set: {
            // Not when they only move to the panel.
            if $0 == nil, !showsDetailsInPanel { selectedTaskID = nil }
        }
    }

    /// Beside the start of the open task's row, so that its title stays in
    /// sight; to the left of the row where there is no room for that, as in the
    /// right one of two lists.
    private var detailsPlace: (anchor: CGRect, opensRight: Bool) {
        // `frames` is not observed: this has the details follow their row.
        _ = openRowFrame
        guard var row = openTaskID.flatMap({ frames.byRow[$0] }) else {
            return (CGRect(x: 0, y: 0, width: 200, height: 60), true)
        }
        let room = windowWidth - row.minX - Self.detailsWidth - 40
        let opensRight = room >= 160
        if opensRight { row.size.width = min(row.width, room) }
        return (row.offsetBy(dx: -frame.minX, dy: -frame.minY), opensRight)
    }

    private static let detailsWidth: CGFloat = 400

    private func openDetails(of task: TaskItem) {
        endEditing()
        selectedTaskID = task.id
    }

    private func infoButton(_ label: String = "Details", action: @escaping () -> Void) -> some View {
        // On iPad the row is lower than a finger: the space around counts too.
        let room: CGFloat = BarStyle.isPhone ? 0 : 8
        return Button(action: action) {
            Image(systemName: "info.circle")
                .font(.title3)
                .padding(room)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .padding(-room)
        .accessibilityLabel(label)
    }

    // MARK: - Typing

    private var editedRowID: String? {
        guard let edit else { return nil }
        return edit.isNew ? TaskListRow.newTaskID : state.firstID(ofTask: edit.editor.original.id)
    }

    private func startEditing(_ task: TaskItem) {
        guard edit?.edits(task.id, in: state) != true else { return }
        endEditing()
        picks.clear()
        guard let listID = state.listID(ofTaskID: task.id, in: pane) else { return }
        // The panel can have the same task, with something typed.
        openTask.save(in: state, addsSubtask: false)
        let task = state.currentTask(task.id, inList: listID) ?? task
        edit = InlineEdit(task: task, listID: listID, shownIn: state.selection(in: pane))
    }

    private func startNewTask() { startNewTask(under: nil) }

    private func startNewTask(under parent: TaskItem?) {
        endEditing()
        picks.clear()
        // A search could hide the new task at once.
        if !pane.searchText.isEmpty { pane.searchText = "" }
        isSearchOpen = false
        guard let new = state.newInlineEdit(in: pane, parentID: parent?.id) else { return }
        withAnimation {
            // Its subtasks, the new one too, would stay out of sight.
            if let parent { pane.expandTask(parent.id) }
            edit = new
        }
    }

    /// What was typed is saved, not lost.
    private func endEditing() {
        guard let edit else { return }
        self.edit = nil
        withAnimation { _ = edit.save(in: state, isLast: state.addsAtEnd(in: pane)) }
    }

    /// Return in a new row adds the task and leaves an empty row for the next.
    private func submit(_ edit: InlineEdit) -> Bool {
        withAnimation { edit.save(in: state, isLast: state.addsAtEnd(in: pane)) }
    }

    /// A refresh changed the task being typed in, or it is gone.
    private func followEditedTask() {
        guard let edit, !edit.isNew else { return }
        if let task = state.locateTask(edit.editor.original.id, lastListID: edit.listID).task {
            edit.editor.follow(task)
        } else if edit.shownIn == state.selection(in: pane) {
            self.edit = nil
        } else {
            // Its account has to sign in again: what was typed waits for that.
            endEditing()
        }
    }

    private func editBar(_ edit: InlineEdit) -> some View {
        let listID = state.adoptedListIDs[edit.listID] ?? edit.listID
        let task = edit.isNew ? nil : state.currentTask(edit.editor.original.id, inList: listID)
        // Subtasks stay in their parent's list.
        let lists = edit.isNew
            ? (edit.parentID == nil ? state.listsForNewTask(in: pane) : [])
            : task.map { $0.parent == nil ? state.moveDestinationLists(for: $0, in: pane) : [] } ?? []
        return EditBar(
            editor: edit.editor,
            showsNotes: edit.showsNotes,
            toggleNotes: { edit.showsNotes.toggle() },
            indentation: indentation(of: edit, task: task),
            listTitle: state.taskLists.first { $0.id == listID }?.title,
            lists: ListSections.make(taskLists: lists, accounts: state.accounts).filter { !$0.lists.isEmpty }
        ) { list in
            if let task {
                endEditing()
                move(task, to: list)
            } else {
                withAnimation { edit.setList(list.id) }
            }
        }
    }

    private func indentation(of edit: InlineEdit, task: TaskItem?) -> EditBar.Indentation? {
        if edit.isNew {
            if edit.parentID != nil {
                return EditBar.Indentation(isOut: true) { withAnimation { edit.setParent(nil) } }
            }
            guard let parentID = state.parentForNewLastRow(in: pane) else { return nil }
            return EditBar.Indentation(isOut: false) {
                pane.expandTask(parentID)
                withAnimation { edit.setParent(parentID) }
            }
        }
        guard let task, let command = indentCommand(for: task) else { return nil }
        return EditBar.Indentation(isOut: command == .moveOutOfParent) { move(task, by: command) }
    }

    // MARK: - Selecting

    private func selectionTitle(_ rows: [TaskItem]) -> String {
        let count = picks.targets(in: rows, openTask: nil).count
        return count == 0 ? "Select Tasks" : "\(count) selected"
    }

    private func select() {
        startSelecting([])
    }

    /// The actions are then for the selected tasks, so the panel closes.
    private func startSelecting(_ ids: Set<String>) {
        endEditing()
        selectedTaskID = nil
        withAnimation { picks.startSelecting(ids) }
    }

    /// None for subtasks alone, which only move with their parent.
    private func destinations(for tasks: [TaskItem]) -> [TaskList] {
        state.moveDestinationLists(for: tasks, in: pane)
    }

    private func move(_ tasks: [TaskItem], to list: TaskList) {
        withAnimation { picks.clear() }
        openTask.save(in: state)
        Task { await state.moveTasks(tasks, toList: list.id, from: pane) }
    }

    // MARK: - Keyboard

    private func performKeys(on rows: [TaskItem]) {
        guard takesKeys, let keys else { return }
        for command in keys.take(where: { !$0.isForMainScreen }) { perform(command, on: rows) }
    }

    private func perform(_ command: KeyCommand, on rows: [TaskItem]) {
        let tasks = picks.targets(in: rows, openTask: selectedTaskID)
        switch command {
        case .newTask: startNewTask()
        case .search: openSearch()
        case .refresh: Task { await state.refreshShownList(in: pane) }
        case .previousTask: picks.moveCursor(by: -1, in: rows.map(\.id), openTask: selectedTaskID)
        case .nextTask: picks.moveCursor(by: 1, in: rows.map(\.id), openTask: selectedTaskID)
        case .open: if tasks.count == 1 { selectedTaskID = tasks[0].id }
        case .toggleDone:
            if picks.isSelecting {
                let done = marksDone(tasks)
                Task { await state.setTasksCompleted(done, tasks, in: pane) }
            } else {
                tasks.forEach(toggle)
            }
        case .delete: tasksToDelete = tasks
        case .selectAll:
            startSelecting(Set(rows.map(\.id)))
        case .endSelection:
            if picks.isEmpty { selectedTaskID = nil } else { withAnimation { picks.clear() } }
        default:
            guard let move = command.move, tasks.count == 1, canUseMoveCommands, applies(move, to: tasks[0]) else { return }
            self.move(tasks[0], by: move)
        }
    }

    private func toggle(_ task: TaskItem) {
        tickPause.toggle(task, in: state, pane: pane, showsCompleted: showsCompleted)
    }

    // MARK: - Headers

    /// The title and, under it, whose list this is, in the list itself.
    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            if choose == nil {
                Text(title)
                    .font(.largeTitle.bold())
                    .foregroundStyle(fixedView?.color ?? .primary)
                    .accessibilityAddTraits(.isHeader)
                    .onGeometryChange(for: Bool.self) { $0.frame(in: .named(Self.space)).maxY < 0 } action: {
                        isTitleHidden = $0
                    }
                    // The list lets go of the row once it is out of sight, and
                    // of all rows when another screen covers it.
                    .onAppear { isTitleHidden = false }
                    .onDisappear { isTitleHidden = true }
            }
            if state.hasSeveralAccounts, let account {
                Text(account.displayName).font(.subheadline).foregroundStyle(.secondary)
            }
            StatusBanner(state: state).padding(.top, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 6, trailing: 16))
        .listRowSeparator(.hidden)
        .moveDisabled(true)
    }

    private var account: SignedInAccount? {
        let accountID = state.selectedList(in: pane)?.accountID
        return state.accounts.first { $0.id == accountID }
    }

    private func headingRow(_ heading: FixedViewHeading, isFirst: Bool) -> some View {
        let title: String = if case .list(let id) = heading {
            state.taskLists.first { $0.id == id }.map(state.rowTag(for:)) ?? ""
        } else {
            heading.title(now: now) ?? ""
        }
        return Text(title)
            .font(.title3.bold())
            .accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity, alignment: .leading)
            .listRowInsets(EdgeInsets(top: isFirst ? 6 : 20, leading: 16, bottom: 4, trailing: 16))
            .listRowSeparator(.hidden)
            .moveDisabled(true)
    }

    private func completedHeader(count: Int) -> some View {
        let isOpen = expandsCompleted || pane.isSearching
        return HStack {
            Text("\(count) completed").foregroundStyle(.secondary)
            Spacer()
            if !pane.isSearching {
                Button(isOpen ? "Hide" : "Show") {
                    withAnimation {
                        keepsCompletedExpanded = !isOpen
                        expandedToReveal = nil
                    }
                }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(isOpen ? "Hide completed tasks" : "Show completed tasks")
            }
        }
        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
        .listRowSeparator(.hidden)
        .moveDisabled(true)
    }

    // MARK: - Rows

    private func row(
        _ entry: TaskListTaskEntry, id: String, heading: FixedViewHeading?, isParent: Bool
    ) -> some View {
        let task = entry.task
        let edited = edit?.edits(task.id, in: state) == true ? edit : nil
        return rowLayout(id: id, indentLevel: entry.indentLevel) {
            if picks.isSelecting {
                SelectionMark(isSelected: picks.isPicked(task.id), isSubtask: entry.indentLevel > 0)
            } else {
                TaskCheckbox(task: task, isSubtask: entry.indentLevel > 0) { toggle(task) }
            }
        } text: {
            if let edited {
                editedText(edited, task: task, listTag: entry.listTag)
            } else {
                TaskRowText(
                    task: task,
                    showsNotes: state.notesPreviewEnabled,
                    formatsNotes: state.markdownNotesEnabled,
                    linksTitle: true,
                    showsDate: showsDate(under: heading),
                    isPending: isWaiting(task),
                    listTag: heading.isList ? nil : entry.listTag
                )
                .contentShape(.rect)
                .onTapGesture { startEditing(task) }
                .accessibilityAddTraits(isInPanel(task.id) ? [.isButton, .isSelected] : .isButton)
                .accessibilityHint("Edits the title")
                .accessibilityAction(.default) { startEditing(task) }
                .accessibilityAction(named: "Details") { openDetails(of: task) }
            }
        } end: {
            if edited != nil {
                infoButton { openDetails(of: task) }
            } else if isParent {
                FoldButton(isFolded: pane.collapsedTaskIDs.contains(task.id), title: task.title) {
                    withAnimation { pane.toggleCollapsed(task.id) }
                }
            }
            // The iPad has the room to show the way in on every row.
            if edited == nil, !BarStyle.isPhone {
                if picks.isSelecting {
                    // Keeps its room, so that no title wraps anew. No button,
                    // which VoiceOver would still find.
                    Image(systemName: "info.circle").font(.title3).hidden()
                } else {
                    infoButton("Details of \(task.title)") { openDetails(of: task) }.tint(.secondary)
                }
            }
        }
        // Takes every tap on the row, also on links and arrows.
        .overlay {
            if picks.isSelecting {
                Color.clear.contentShape(.rect)
                    .onTapGesture { picks.toggle(task.id) }
                    .accessibilityElement()
                    .accessibilityLabel(task.title)
                    .accessibilityAddTraits(picks.isPicked(task.id) ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction(.default) { picks.toggle(task.id) }
            }
        }
        .listRowBackground(picks.isPicked(task.id) || isInPanel(task.id) ? rowBackground(task.id) : nil)
        .moveDisabled(task.isCompleted)
        // Neither swipe does anything until its button is tapped.
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            if !picks.isSelecting, let command = indentCommand(for: task) {
                Button(
                    command == .makeSubtask ? "Indent" : "Outdent",
                    systemImage: command == .makeSubtask ? "increase.indent" : "decrease.indent"
                ) { move(task, by: command) }
                    .tint(.accentColor)
            }
        }
        // No destructive role: that would take the row away before the question
        // is answered.
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !picks.isSelecting {
                Button("Delete", systemImage: "trash") { tasksToDelete = [task] }.tint(.red)
                Button("Details", systemImage: "info.circle") { openDetails(of: task) }.tint(Color(.systemGray))
            }
        }
        .contextMenu { if !picks.isSelecting, edited == nil { menu(for: entry) } }
    }

    private func isInPanel(_ id: String) -> Bool { showsDetailsInPanel && selectedTaskID == id }

    @ViewBuilder
    private func rowBackground(_ id: String) -> some View {
        // Two branches: the list keeps drawing the first of two colors that
        // follow each other.
        if picks.isPicked(id) {
            Color.accentColor.opacity(0.16)
        } else if isInPanel(id) {
            Color(.secondarySystemFill)
        }
    }

    private func newTaskRow(_ edit: InlineEdit) -> some View {
        rowLayout(id: TaskListRow.newTaskID, indentLevel: edit.parentID == nil ? 0 : 1) {
            SelectionMark(isSelected: false, isSubtask: edit.parentID != nil)
        } text: {
            editedText(edit, task: edit.editor.original, listTag: nil)
        } end: {
            if edit.hasTitle {
                infoButton {
                    edit.save(in: state, isLast: state.addsAtEnd(in: pane)) { selectedTaskID = $0.id }
                    self.edit = nil
                }
            }
        }
        .moveDisabled(true)
    }

    /// A circle, the text over the rest of the width, and what goes at the end.
    private func rowLayout<Mark: View, RowText: View, End: View>(
        id: String,
        indentLevel: Int,
        @ViewBuilder mark: () -> Mark,
        @ViewBuilder text: () -> RowText,
        @ViewBuilder end: () -> End
    ) -> some View {
        let indent = CGFloat(indentLevel) * TaskRowMetrics.indent
        let textStart = indent + checkboxWidth + TaskRowMetrics.spacing
        return HStack(alignment: .firstTextBaseline, spacing: TaskRowMetrics.spacing) {
            mark()
            text()
            end()
        }
        .padding(.leading, indent)
        .frame(maxWidth: .infinity, alignment: .leading)
        .alignmentGuide(.listRowSeparatorLeading) { _ in textStart }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { [frames] in
            frames.byRow[id] = $0
            if id == openTaskID { openRowFrame = $0 }
        }
        .onDisappear { [frames] in frames.byRow[id] = nil }
        .listRowInsets(TaskRowMetrics.insets)
    }

    /// The title and notes as fields, over the date and list as they will be.
    private func editedText(_ edit: InlineEdit, task: TaskItem, listTag: String?) -> some View {
        @Bindable var editor = edit.editor
        let baseline = RowTitleField.firstBaseline
        return VStack(alignment: .leading, spacing: 2) {
            RowTitleField(
                title: Bindable(edit).title, placeholder: edit.isNew ? "New Task" : "Title",
                wantsKeyboard: !edit.showsNotes
            ) {
                submit(edit)
            } close: {
                endEditing()
            }
            // The list keeps the field of a closed row for the next one, and
            // a field takes the keyboard only when it is new.
            .id(edit.id)
            .alignmentGuide(.firstTextBaseline) { _ in baseline }
            if edit.showsNotes {
                RowNotesField(notes: $editor.notes)
            }
            TaskRowDetails(
                task: edit.shown(task),
                showsNotes: state.notesPreviewEnabled && !edit.showsNotes,
                formatsNotes: state.markdownNotesEnabled,
                isPending: !edit.isNew && isWaiting(task),
                listTag: listTag
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Only while it can't be sent: online that is a matter of a second.
    private func isWaiting(_ task: TaskItem) -> Bool { state.isOffline && state.isPending(taskID: task.id) }

    /// The heading of a single day says the date already.
    private func showsDate(under heading: FixedViewHeading?) -> Bool {
        switch heading {
        case .today, .tomorrow, .day: false
        case .overdue, .list, nil: true
        }
    }

    @ViewBuilder
    private func menu(for entry: TaskListTaskEntry) -> some View {
        let task = entry.task
        Button("Details", systemImage: "info.circle") { openDetails(of: task) }
        // Google has one level of subtasks, and none under a done task.
        // Today and Scheduled don't show them under their task.
        if entry.section == .active, entry.indentLevel == 0, task.parent == nil, !task.isCompleted,
           fixedView == nil || fixedView == .all {
            Button("Add Subtask", systemImage: "plus") { startNewTask(under: task) }
        }
        if canUseMoveCommands {
            ForEach(TaskMoveCommand.allCases.filter { applies($0, to: task) }, id: \.self) { command in
                Button(command.title) { move(task, by: command) }
            }
        }
        let destinations = task.parent == nil ? state.moveDestinationLists(for: task, in: pane) : []
        if !destinations.isEmpty {
            Menu("Move to List", systemImage: "list.bullet") {
                ForEach(destinations) { list in
                    Button(list.title) { move(task, to: list) }
                }
            }
        }
        Divider()
        Button("Delete…", systemImage: "trash", role: .destructive) { tasksToDelete = [task] }
    }

    // MARK: - Moving

    private func move(_ task: TaskItem, to list: TaskList) {
        openTask.save(in: state)
        Task { await state.moveTask(task, toList: list.id, from: pane) }
    }

    private func applies(_ command: TaskMoveCommand, to task: TaskItem) -> Bool {
        taskMoveDestination(
            for: command, taskID: task.id, in: pane.tasks, rootsReversed: pane.isSortReversed
        ) != nil
    }

    /// They work on one list's own order, so not in a view.
    private var canUseMoveCommands: Bool { state.canReorderTasks(in: pane) && !pane.isSearching }

    /// Indent or outdent, whichever `task` can do.
    private func indentCommand(for task: TaskItem) -> TaskMoveCommand? {
        guard canUseMoveCommands else { return nil }
        return [.makeSubtask, .moveOutOfParent].first { applies($0, to: task) }
    }

    private func move(_ task: TaskItem, by command: TaskMoveCommand) {
        Task { await state.moveTask(task, by: command, in: pane) }
        // It would go out of sight under a folded parent.
        if command == .makeSubtask, let parentID = taskMoveDestination(
            for: command, taskID: task.id, in: pane.tasks, rootsReversed: pane.isSortReversed
        )?.parentID { pane.expandTask(parentID) }
    }

    /// Search hides rows, so a drop between two results has no clear place.
    private var canDrag: Bool {
        (state.canReorderTasks(in: pane) || state.canReorderWithinLists(in: pane)) && !pane.isSearching
    }

    private func move(_ rows: [TaskListTaskEntry], from source: IndexSet, to offset: Int, isHeld: Bool) {
        var dropped = rows
        dropped.move(fromOffsets: source, toOffset: offset)
        droppedRows = dropped
        // Held rows are not in their real places.
        guard !isHeld, let source = source.first,
              let destination = taskDropDestination(
                in: rows, from: source, to: offset, reversed: fixedView == nil && pane.isSortReversed,
                listIDs: fixedView == nil ? nil : pane.viewListIDByTaskID
              )
        else { return }
        Task {
            await state.moveTask(
                rows[source].task, toParent: destination.parentID, after: destination.previousTaskID, in: pane
            )
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        switch EmptyTaskList.reason(in: state, pane: pane) {
        case .loading: ProgressView()
        case .noSearchResults: ContentUnavailableView.search(text: pane.searchText)
        case .noTasks:
            ContentUnavailableView(
                fixedView == .completed ? "No Completed Tasks" : "No Tasks", systemImage: "checkmark.circle"
            )
        case .notLoaded:
            CantLoadView(title: fixedView == nil ? "Can't Load This List" : "Can't Load This View") {
                await state.refreshShownList(in: pane)
            }
        }
    }
}

/// Where the rows are, for the taps beside the edited one and for the arrow
/// of the details. Not observed: it changes with every scroll.
@MainActor
private final class RowFrames {
    /// In the window: in the list's own space, a tap and a row differ by the
    /// height of the bar above.
    var byRow: [String: CGRect] = [:]
}

/// The views and lists under the title of one of two lists.
private struct TitleMenu: ViewModifier {
    let state: AppState
    let pane: TaskListPane
    let choose: ((Selection) -> Void)?

    func body(content: Content) -> some View {
        if let choose {
            content.toolbarTitleMenu {
                Picker("Views", selection: selection(choose)) {
                    ForEach(FixedView.allCases, id: \.self) {
                        Label($0.name, systemImage: $0.symbolName).tag(Selection.view($0.id) as Selection?)
                    }
                }
                .pickerStyle(.inline)
                ForEach(ListSections.make(taskLists: state.taskLists, accounts: state.accounts)) { section in
                    // This menu shows no headings, so the account goes with the name.
                    Picker(section.title ?? "Lists", selection: selection(choose)) {
                        ForEach(section.lists) { list in
                            Text(state.titleWithAccount(of: list)).tag(Selection.list(list.id) as Selection?)
                        }
                    }
                    .pickerStyle(.inline)
                }
            }
        } else {
            content
        }
    }

    private func selection(_ choose: @escaping (Selection) -> Void) -> Binding<Selection?> {
        Binding { state.selection(in: pane) } set: { if let selection = $0 { choose(selection) } }
    }
}

private extension FixedViewHeading? {
    var isList: Bool { if case .list? = self { true } else { false } }
}
