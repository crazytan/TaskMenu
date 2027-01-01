import SwiftUI

/// The tasks of one list, which are typed right in the list.
struct TaskListScreen: View {
    let state: AppState
    @Bindable var pane: TaskListPane
    /// Set to start typing a new task as soon as the list is there.
    @Binding var wantsNewTask: Bool
    @AppStorage("showsCompletedTasks") private var showsCompleted = true
    /// Whether the completed tasks show at the end.
    @AppStorage("expandsCompletedTasks") private var expandsCompleted = false
    @State private var taskToDelete: TaskItem?
    @State private var isSearchOpen = false
    @Environment(\.scenePhase) private var scenePhase
    /// The rows as just dropped, for one update. The list shows that order by
    /// itself and only leaves it when its data changes, so a refused drop
    /// would stay on screen.
    @State private var droppedRows: [TaskListTaskEntry]?
    @State private var tickPause = TickPause()
    /// The row being typed in.
    @State private var edit: InlineEdit?
    @State private var frames = RowFrames()
    /// Whether the title in the list is scrolled away, so the bar shows it.
    @State private var isTitleHidden = false
    @FocusState private var isInNotes: Bool
    /// Of a `TaskCheckbox`.
    @ScaledMetric(relativeTo: .body) private var checkboxWidth: CGFloat = 28

    nonisolated private static let space = "task-list"

    private var title: String { state.selectedList(in: pane)?.title ?? "" }

    var body: some View {
        let held = tickPause.rows(for: TickPause.Shown(state: state, pane: pane, showsCompleted: showsCompleted))
        let rows = held ?? TaskRows(state: state, pane: pane, showsCompleted: showsCompleted)
        let list = laidOut(list(rows, isHeld: held != nil))
        withSheets(withBars(followingChanges(list, isEmpty: rows.isEmpty)))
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
            .onChange(of: pane.tasks) { followEditedTask() }
            .onChange(of: wantsNewTask, initial: true) {
                guard wantsNewTask else { return }
                wantsNewTask = false
                startNewTask()
            }
            .onDisappear { endEditing() }
            .overlay { if isEmpty, edit == nil { emptyState } }
    }

    private func withBars(_ content: some View) -> some View {
        content
            .refreshable { await state.refreshShownList(in: pane) }
            .searchable(text: $pane.searchText, isPresented: $isSearchOpen, prompt: "Search this list")
            .navigationTitle(isTitleHidden ? title : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarItems }
            .safeAreaInset(edge: .bottom) { bottomBar }
    }

    private func withSheets(_ content: some View) -> some View {
        content
            .deleteConfirmation(
                of: [taskToDelete].compactMap { $0 },
                haveSubtasks: taskToDelete.map { task in
                    pane.selectedListId.map { !state.subtasks(of: task.id, inList: $0).isEmpty } ?? false
                } ?? false,
                isPresented: Binding { taskToDelete != nil } set: { if !$0 { taskToDelete = nil } }
            ) { [taskToDelete] in
                if let taskToDelete { await state.deleteTask(taskToDelete, in: pane) }
            }
    }

    private func list(_ rows: TaskRows, isHeld: Bool) -> some View {
        // A search shows every match.
        let active = pane.isSearching ? rows.active : rows.active(folding: pane.collapsedTaskIDs)
        let parentIDs = pane.isSearching ? [] : rows.parentIDs
        let activeRows = TaskListRow.rows(
            droppedRows ?? active,
            rowID: state.firstID(ofTask:),
            newRow: edit.flatMap { $0.isNew ? TaskListRow.NewRow(parentID: $0.parentID) : nil }
        )
        return ScrollViewReader { proxy in
            List {
                header
                ForEach(activeRows) {
                    switch $0 {
                    case .task(let entry, let id): row(entry, id: id, isParent: parentIDs.contains(entry.task.id))
                    case .newTask: if let edit { newTaskRow(edit) }
                    }
                }
                // While typing the rows are not in their places.
                .onMove(perform: canDrag && edit == nil
                    ? { source, offset in move(active, from: source, to: offset, isHeld: isHeld) }
                    : nil)
                if !rows.completed.isEmpty {
                    completedHeader(count: rows.completed.count)
                    if expandsCompleted || pane.isSearching {
                        ForEach(rows.completed, id: \.task.id) { row($0, id: $0.task.id, isParent: false) }
                    }
                }
            }
            // Its place can be far down the list, or change with its parent,
            // and every task added moves it down, under the keyboard at last.
            .onChange(of: edit.map { "\($0.isNew) \($0.parentID ?? "") \($0.listID) \($0.addedCount)" }) {
                if edit?.isNew == true { withAnimation { proxy.scrollTo(TaskListRow.newTaskID, anchor: .center) } }
            }
        }
    }

    // MARK: - Bars

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        if edit != nil {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", systemImage: "checkmark") { endEditing() }
            }
        } else {
            ToolbarItem(placement: .primaryAction) {
                ListMenu(state: state, pane: pane, showsCompleted: $showsCompleted)
            }
        }
    }

    /// New Task, or the buttons for the row being typed in.
    @ViewBuilder
    private var bottomBar: some View {
        if let edit {
            editBar(edit)
        } else {
            HStack {
                NewTaskButton(action: startNewTask).disabled(state.listsForNewTask(in: pane).isEmpty)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.bar)
        }
    }

    // MARK: - Typing

    private var editedRowID: String? {
        guard let edit else { return nil }
        return edit.isNew ? TaskListRow.newTaskID : state.firstID(ofTask: edit.editor.original.id)
    }

    private func startEditing(_ task: TaskItem) {
        guard edit?.edits(task.id, in: state) != true else { return }
        endEditing()
        guard let listID = pane.selectedListId else { return }
        edit = InlineEdit(task: task, listID: listID, shownIn: state.selection(in: pane))
    }

    private func startNewTask() { startNewTask(under: nil) }

    private func startNewTask(under parent: TaskItem?) {
        endEditing()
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
            toggleNotes: {
                edit.showsNotes.toggle()
                isInNotes = edit.showsNotes
            },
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

    // MARK: - Headers

    /// The title and, under it, whose list this is, in the list itself.
    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
                .onGeometryChange(for: Bool.self) { $0.frame(in: .named(Self.space)).maxY < 0 } action: {
                    isTitleHidden = $0
                }
                // The list lets go of the row once it is out of sight, and
                // of all rows when another screen covers it.
                .onAppear { isTitleHidden = false }
                .onDisappear { isTitleHidden = true }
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

    private func completedHeader(count: Int) -> some View {
        let isOpen = expandsCompleted || pane.isSearching
        return HStack {
            Text("\(count) completed").foregroundStyle(.secondary)
            Spacer()
            if !pane.isSearching {
                Button(isOpen ? "Hide" : "Show") { withAnimation { expandsCompleted.toggle() } }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(isOpen ? "Hide completed tasks" : "Show completed tasks")
            }
        }
        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
        .listRowSeparator(.hidden)
        .moveDisabled(true)
    }

    // MARK: - Rows

    private func row(_ entry: TaskListTaskEntry, id: String, isParent: Bool) -> some View {
        let task = entry.task
        let edited = edit?.edits(task.id, in: state) == true ? edit : nil
        return rowLayout(id: id, indentLevel: entry.indentLevel) {
            TaskCheckbox(task: task, isSubtask: entry.indentLevel > 0) {
                tickPause.toggle(task, in: state, pane: pane, showsCompleted: showsCompleted)
            }
        } text: {
            if let edited {
                editedText(edited, task: task)
            } else {
                TaskRowText(task: task, showsNotes: state.notesPreviewEnabled, isPending: isWaiting(task))
                    .contentShape(.rect)
                    .onTapGesture { startEditing(task) }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Edits the title")
                    .accessibilityAction(.default) { startEditing(task) }
            }
        } end: {
            if edited == nil, isParent {
                FoldButton(isFolded: pane.collapsedTaskIDs.contains(task.id), title: task.title) {
                    withAnimation { pane.toggleCollapsed(task.id) }
                }
            }
        }
        .moveDisabled(task.isCompleted)
        // Neither swipe does anything until its button is tapped.
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            if let command = indentCommand(for: task) {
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
            Button("Delete", systemImage: "trash") { taskToDelete = task }.tint(.red)
        }
        .contextMenu { if edited == nil { menu(for: entry) } }
    }

    private func newTaskRow(_ edit: InlineEdit) -> some View {
        rowLayout(id: TaskListRow.newTaskID, indentLevel: edit.parentID == nil ? 0 : 1) {
            NewTaskMark(isSubtask: edit.parentID != nil)
        } text: {
            editedText(edit, task: edit.editor.original)
        } end: {
            EmptyView()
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
        }
        .onDisappear { [frames] in frames.byRow[id] = nil }
        .listRowInsets(TaskRowMetrics.insets)
    }

    /// The title and notes as fields, over the date as it will be.
    private func editedText(_ edit: InlineEdit, task: TaskItem) -> some View {
        @Bindable var editor = edit.editor
        let baseline = RowTitleField.firstBaseline
        return VStack(alignment: .leading, spacing: 2) {
            RowTitleField(title: Bindable(edit).title, placeholder: edit.isNew ? "New Task" : "Title") {
                submit(edit)
            } close: {
                endEditing()
            }
            // The list keeps the field of a closed row for the next one, and
            // a field takes the keyboard only when it is new.
            .id(edit.id)
            .alignmentGuide(.firstTextBaseline) { _ in baseline }
            if edit.showsNotes {
                TextField("Notes", text: $editor.notes, axis: .vertical)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .focused($isInNotes)
                    .onAppear { isInNotes = true }
            }
            TaskRowDetails(
                task: edit.shown(task),
                showsNotes: state.notesPreviewEnabled && !edit.showsNotes,
                isPending: !edit.isNew && isWaiting(task)
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Only while it can't be sent: online that is a matter of a second.
    private func isWaiting(_ task: TaskItem) -> Bool { state.isOffline && state.isPending(taskID: task.id) }

    @ViewBuilder
    private func menu(for entry: TaskListTaskEntry) -> some View {
        let task = entry.task
        // Google has one level of subtasks, and none under a done task.
        if entry.section == .active, entry.indentLevel == 0, task.parent == nil, !task.isCompleted {
            Button("Add Subtask", systemImage: "plus") { startNewTask(under: task) }
        }
        if canDrag {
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
        Button("Delete…", systemImage: "trash", role: .destructive) { taskToDelete = task }
    }

    // MARK: - Moving

    private func move(_ task: TaskItem, to list: TaskList) {
        Task { await state.moveTask(task, toList: list.id, from: pane) }
    }

    private func applies(_ command: TaskMoveCommand, to task: TaskItem) -> Bool {
        taskMoveDestination(
            for: command, taskID: task.id, in: pane.tasks, rootsReversed: pane.isSortReversed
        ) != nil
    }

    /// Indent or outdent, whichever `task` can do; only in Google's own order.
    private func indentCommand(for task: TaskItem) -> TaskMoveCommand? {
        guard canDrag else { return nil }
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
    private var canDrag: Bool { state.canReorderTasks(in: pane) && !pane.isSearching }

    private func move(_ rows: [TaskListTaskEntry], from source: IndexSet, to offset: Int, isHeld: Bool) {
        var dropped = rows
        dropped.move(fromOffsets: source, toOffset: offset)
        droppedRows = dropped
        // Held rows are not in their real places.
        guard !isHeld, let source = source.first,
              let destination = taskDropDestination(
                in: rows, from: source, to: offset, reversed: pane.isSortReversed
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
        case .noTasks: ContentUnavailableView("No Tasks", systemImage: "checkmark.circle")
        case .notLoaded: CantLoadView(title: "Can't Load This List") { await state.refreshShownList(in: pane) }
        }
    }
}

/// Where the rows are in the list, for the taps beside the edited one. Not
/// observed: it changes with every scroll.
@MainActor
private final class RowFrames {
    /// In the window: in the list's own space, a tap and a row differ by the
    /// height of the bar above.
    var byRow: [String: CGRect] = [:]
}
