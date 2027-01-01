import Foundation

/// The row being typed in: a task of the list, or a new one. The buttons
/// above the keyboard change its other fields.
@MainActor
@Observable
final class InlineEdit: Identifiable {
    let id = UUID()
    /// What the list showed when the typing began. The row belongs there.
    let shownIn: Selection?
    let isNew: Bool
    /// The fields. For a new task those of one that does not exist yet.
    private(set) var editor: TaskEditor
    /// Where a new task goes.
    private(set) var listID: String
    /// The task a new one becomes a subtask of.
    private(set) var parentID: String?
    /// Whether the notes have a field of their own under the title.
    var showsNotes = false
    /// How many tasks were added from this row. Each one moves it down.
    private(set) var addedCount = 0

    /// The title of `editor`. Return replaces that one, and what is typed
    /// before the row is drawn again belongs to the new one.
    var title: String {
        get { editor.title }
        set { editor.title = newValue }
    }

    /// Types in `task`.
    init(task: TaskItem, listID: String, shownIn: Selection?) {
        self.shownIn = shownIn
        self.listID = listID
        isNew = false
        editor = TaskEditor(task: task, listID: listID)
    }

    /// Types a new task.
    init(newIn listID: String, parentID: String? = nil, shownIn: Selection?) {
        self.shownIn = shownIn
        self.listID = listID
        self.parentID = parentID
        isNew = true
        editor = Self.blank(listID: listID)
    }

    private static func blank(listID: String) -> TaskEditor {
        TaskEditor(
            task: TaskItem(
                id: "", title: "", notes: nil, status: .needsAction, due: nil,
                selfLink: nil, parent: nil, position: nil, updated: nil
            ),
            listID: listID
        )
    }

    /// Whether this is the row of `task`, also after Google gave it its real
    /// ID.
    func edits(_ taskID: String, in state: AppState) -> Bool {
        !isNew && (editor.original.id == taskID || state.adoptedTaskIDs[editor.original.id] == taskID)
    }

    /// `task` with what is typed, for the lines under the title.
    func shown(_ task: TaskItem) -> TaskItem { editor.changed(task) ?? task }

    // MARK: - A new task's place

    /// Google has one level of subtasks, and they are in their parent's list.
    func setParent(_ parentID: String?) { self.parentID = parentID }

    func setList(_ listID: String) {
        guard isNew, listID != self.listID else { return }
        self.listID = listID
        parentID = nil
    }

    // MARK: - Saving

    /// Saves what is typed. A new task without a title is not added. Returns
    /// whether there was something to add.
    @discardableResult
    func save(in state: AppState, isLast: Bool) -> Bool {
        guard isNew else {
            editor.save(in: state)
            return false
        }
        let title = editor.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return false }
        let listID = state.adoptedListIDs[self.listID] ?? self.listID
        guard state.taskLists.contains(where: { $0.id == listID }) else { return false }
        // Its parent can be gone by now; the task is not lost with it.
        let parent = parentID.flatMap { state.currentTask($0, inList: listID) }
        state.saveNewTask(
            title: title,
            notes: editor.hasNotes ? editor.notes : nil,
            due: editor.dueDate,
            deadline: editor.deadline,
            parentID: parent?.id,
            listID: listID,
            isLast: isLast
        )
        editor = Self.blank(listID: listID)
        showsNotes = false
        addedCount += 1
        return true
    }
}

extension AppState {
    /// The list for a task added on the lists screen: the default account's
    /// default one.
    var newTaskList: TaskList? {
        let accountID = accounts.first(where: \.isDefault)?.id
        return taskLists.first { $0.accountID == accountID } ?? taskLists.first
    }

    /// The lists a new task can go to here.
    func listsForNewTask(in pane: TaskListPane) -> [TaskList] { taskLists }

    /// Whether a task typed at the end of `pane` stays there: in Google's own
    /// order, from top to bottom.
    func addsAtEnd(in pane: TaskListPane) -> Bool {
        canReorderTasks(in: pane) && !pane.isSortReversed
    }

    /// The new row of `pane`, under `parentID` if given; nil without a list to
    /// add to.
    func newInlineEdit(in pane: TaskListPane, parentID: String? = nil) -> InlineEdit? {
        guard let list = selectedList(in: pane) else { return nil }
        return InlineEdit(newIn: list.id, parentID: parentID, shownIn: selection(in: pane))
    }

    /// The task a new last row would go under: the last open top-level one.
    func parentForNewLastRow(in pane: TaskListPane) -> String? {
        guard canReorderTasks(in: pane), !pane.isSearching else { return nil }
        return TaskListPresentation.incompleteRootTasks(from: self, pane: pane).last?.id
    }
}
