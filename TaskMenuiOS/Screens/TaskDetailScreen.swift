import SwiftUI

/// Details: a task with everything that has no place in the list. This is the
/// sheet on iPhone; on iPad `MainView` pushes the same pages. Subtasks open in
/// it too.
struct TaskDetails: View {
    let state: AppState
    /// The list it was opened from.
    let pane: TaskListPane
    let openTask: OpenTask
    /// The first ID the task had.
    let taskID: String
    let close: () -> Void
    @State private var path: [String] = []

    var body: some View {
        NavigationStack(path: $path) {
            page(taskID)
                .navigationDestination(for: String.self) { page($0) }
        }
        .onChange(of: path) { left, path in
            for id in Set(left).subtracting(path) where id != taskID { openTask.close(id, in: state) }
        }
        .onChange(of: path.last.map { state.openTask($0, in: pane) == nil }) { _, isGone in
            if isGone == true { path.removeLast() }
        }
    }

    private func page(_ id: String) -> some View {
        TaskDetailPage(state: state, pane: pane, openTask: openTask, id: id, isFirst: id == taskID) { task in
            let next = state.firstID(ofTask: task.id)
            // Back to the parent it was opened from, not another copy of it.
            if next == taskID {
                path = []
            } else if let index = path.firstIndex(of: next) {
                path.removeSubrange((index + 1)...)
            } else {
                path.append(next)
            }
        } leave: {
            if path.isEmpty { close() } else { path.removeLast() }
        } close: {
            close()
        }
    }
}

/// Keeps the draft while the screen closes, when `OpenTask` has let go of it.
struct TaskDetailPage: View {
    let state: AppState
    let pane: TaskListPane
    let openTask: OpenTask
    let id: String
    var isPushed = false
    var isFirst = true
    let open: (TaskItem) -> Void
    let leave: () -> Void
    let close: () -> Void
    @State private var draft: TaskDraft?

    var body: some View {
        if let (task, listID) = state.openTask(id, in: pane) {
            if let draft {
                TaskDetailScreen(
                    state: state, pane: pane, task: task, listID: listID, draft: draft,
                    isPushed: isPushed, isFirst: isFirst, open: open, leave: leave, close: close
                )
            } else {
                Color.clear.onAppear { draft = openTask.draft(id, task: task, listID: listID) }
            }
        } else {
            ContentUnavailableView("This Task Is Gone", systemImage: "checkmark.circle")
        }
    }
}

/// One task: title, notes, dates, list and subtasks. There is no Cancel:
/// changes are saved by the circle, by closing or leaving the screen and by
/// leaving the app.
struct TaskDetailScreen: View {
    let state: AppState
    let pane: TaskListPane
    let task: TaskItem
    let listID: String
    @Bindable var draft: TaskDraft
    /// In place of the list, with a back button and more width than a line of
    /// text needs.
    var isPushed = false
    /// Of the sheet's screens: whether no other task's screen is under this one.
    var isFirst = true
    /// Shows a subtask, or the parent.
    let open: (TaskItem) -> Void
    /// This task is deleted.
    let leave: () -> Void
    let close: () -> Void
    @State private var confirmsDeletion = false
    @State private var focusesNotes = false
    @State private var width: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var typeSize
    /// As wide as the circles of the subtasks above.
    @ScaledMetric(relativeTo: .body) private var markWidth: CGFloat = 28
    @FocusState private var isAddingSubtask: Bool

    private static let maxWidth: CGFloat = 700

    private var editor: TaskEditor { draft.editor }

    var body: some View {
        ScrollViewReader { proxy in
            form
                // The field is not there to take the focus while it is out of sight.
                .onChange(of: focusesNotes) { _, focuses in if focuses { proxy.scrollTo("notes", anchor: .top) } }
        }
    }

    private var form: some View {
        @Bindable var editor = draft.editor
        return Form {
            if state.errorMessage != nil {
                Section { StatusBanner(state: state) }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            Section {
                titleRow($editor.title)
                // The title is a field, where a tap places the cursor.
                ForEach(TaskLinks.addresses(in: editor.title)) { address in
                    Link(destination: address.url) {
                        Label(address.text, systemImage: address.url.scheme == "mailto" ? "envelope" : "safari")
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .accessibilityLabel("Open \(address.text)")
                }
                notes($editor.notes)
            }
            Section {
                DueDateMenu(date: $editor.dueDate) {
                    valueRow("Date", "calendar", editor.dueDate.map { DateFormatting.relativeString(from: $0) } ?? "None")
                }
                DueDateMenu(
                    name: "Deadline", date: $editor.deadline,
                    firstDate: TaskDetailDeadline.defaultDate(dueDate: editor.dueDate)
                ) {
                    valueRow("Deadline", "flag", editor.deadline.map { DateFormatting.relativeString(from: $0) } ?? "None")
                }
                if let parent { parentRow(parent) } else { listRow }
            }
            if task.parent == nil { subtasksSection }
            Section {
                Button("Delete Task", role: .destructive) { confirmsDeletion = true }
                    .deleteConfirmation(of: [task], haveSubtasks: !state.subtasks(of: task.id, inList: listID).isEmpty, isPresented: $confirmsDeletion) {
                        save()
                        leave()
                        await state.deleteTask(task, in: pane)
                    }
            }
        }
        // Starts right under the bar, with its sections close together.
        .contentMargins(.top, 4, for: .scrollContent)
        .safeAreaPadding(.horizontal, isPushed ? max(width - Self.maxWidth, 0) / 2 : 0)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .listSectionSpacing(.compact)
        .holdsLayout(while: confirmsDeletion)
        .navigationTitle("Details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // Not a checkmark: that would look like marking the task done. Back
            // is on the left of a subtask's screen.
            if !isPushed {
                ToolbarItem(placement: isFirst ? .topBarLeading : .topBarTrailing) {
                    Button("Close", systemImage: "xmark") {
                        save()
                        close()
                    }
                }
            }
        }
        .onChange(of: task) { _, task in editor.follow(task) }
        // A field can still take over a correction as it goes away.
        .onDisappear { if draft.isClosed { save() } }
    }

    private func titleRow(_ title: Binding<String>) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: TaskRowMetrics.spacing) {
            TaskCheckbox(task: task) { draft.toggleDone(task, listID: listID, in: state, pane: pane) }
            TextField("Title", text: title, axis: .vertical)
                .font(.title3.bold())
                .strikethrough(task.isCompleted)
                .foregroundStyle(task.isCompleted ? .secondary : .primary)
        }
    }

    /// Formatted until they are tapped.
    @ViewBuilder
    private func notes(_ text: Binding<String>) -> some View {
        if state.markdownNotesEnabled, !draft.editsNotes {
            MarkdownNotesView(notes: editor.notes) { location in
                editor.toggleCheckbox(at: location, in: state)
            }
            .contentShape(.rect)
            .onTapGesture { editNotes() }
            .accessibilityAction(named: "Edit Notes") { editNotes() }
            .id("notes")
        } else {
            NotesField(
                text: text,
                formatsMarkdown: state.markdownNotesEnabled,
                takesFocus: $focusesNotes,
                ended: { draft.editsNotes = !editor.hasNotes }
            )
            .id("notes")
        }
    }

    private func editNotes() {
        draft.editsNotes = true
        focusesNotes = true
    }

    private func save() {
        draft.save(in: state)
    }

    private func valueRow(_ title: LocalizedStringKey, _ symbol: String, _ value: String) -> some View {
        LabeledContent {
            HStack(spacing: 6) {
                Text(value).lineLimit(typeSize.isAccessibilitySize ? nil : 1).multilineTextAlignment(.leading)
                Image(systemName: "chevron.up.chevron.down").imageScale(.small).accessibilityHidden(true)
            }
        } label: {
            rowLabel(title, symbol)
        }
    }

    private func rowLabel(_ title: LocalizedStringKey, _ symbol: String) -> some View {
        Label {
            Text(title).foregroundStyle(Color.primary)
        } icon: {
            Image(systemName: symbol).foregroundStyle(.tint)
        }
    }

    private var parent: TaskItem? {
        task.parent.flatMap { id in state.tasks(in: listID).first { $0.id == id } }
    }

    private func parentRow(_ parent: TaskItem) -> some View {
        Button { open(parent) } label: {
            LabeledContent {
                Text(parent.title).lineLimit(1)
            } label: {
                rowLabel("Subtask of", "arrow.turn.down.right")
            }
        }
    }

    @ViewBuilder
    private var listRow: some View {
        let title = state.taskLists.first { $0.id == listID }.map(state.titleWithAccount(of:)) ?? ""
        let destinations = state.moveDestinationLists(for: task, in: pane)
        if destinations.isEmpty {
            LabeledContent {
                Text(title).lineLimit(typeSize.isAccessibilitySize ? nil : 1).multilineTextAlignment(.leading)
            } label: {
                rowLabel("List", "list.bullet")
            }
        } else {
            Menu {
                ForEach(destinations) { list in
                    Button(list.title) { move(to: list) }
                }
            } label: {
                valueRow("List", "list.bullet", title)
            }
        }
    }

    private func move(to list: TaskList) {
        // The move takes the task as it is, so what was typed goes first.
        save()
        close()
        Task { await state.moveTask(task, toList: list.id, from: pane) }
    }

    private var subtasksSection: some View {
        Section {
            ForEach(subtasksWithCompletedLast(state.subtasks(of: task.id, inList: listID))) { subtask in
                HStack(alignment: .firstTextBaseline, spacing: TaskRowMetrics.spacing) {
                    TaskCheckbox(task: subtask, isSubtask: true) {
                        Task { await state.toggleTask(subtask, in: pane) }
                    }
                    Button { open(subtask) } label: {
                        TaskRowText(
                            task: subtask, showsNotes: false,
                            isPending: state.isOffline && state.isPending(taskID: subtask.id)
                        )
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            HStack(spacing: TaskRowMetrics.spacing) {
                // At the largest text sizes the line needs all the room.
                if !typeSize.isAccessibilitySize {
                    Image(systemName: "plus").foregroundStyle(.tint).frame(width: markWidth, alignment: .leading)
                        .accessibilityHidden(true)
                }
                TextField("Add Subtask", text: $draft.newSubtask, prompt: Text("Add Subtask").foregroundStyle(.tint))
                    .focused($isAddingSubtask)
                    .submitLabel(.next)
                    .onSubmit(addSubtask)
            }
        } header: {
            Text("Subtasks").textCase(nil)
        }
    }

    private func addSubtask() {
        guard !draft.newSubtask.isEmpty else { return }
        editor.addSubtask(draft.newSubtask, in: state)
        draft.newSubtask = ""
        // Stays ready for the next one.
        isAddingSubtask = true
    }
}
