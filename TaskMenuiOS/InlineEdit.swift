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
    /// The date a new task starts with, see `FixedView.newTaskDueDate`.
    private let firstDueDate: Date?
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
        firstDueDate = nil
        editor = TaskEditor(task: task, listID: listID)
    }

    /// Types a new task.
    init(newIn listID: String, parentID: String? = nil, dueDate: Date? = nil, shownIn: Selection?) {
        self.shownIn = shownIn
        self.listID = listID
        self.parentID = parentID
        isNew = true
        firstDueDate = dueDate
        editor = Self.blank(listID: listID, dueDate: dueDate)
    }

    private static func blank(listID: String, dueDate: Date?) -> TaskEditor {
        let editor = TaskEditor(
            task: TaskItem(
                id: "", title: "", notes: nil, status: .needsAction, due: nil,
                selfLink: nil, parent: nil, position: nil, updated: nil
            ),
            listID: listID
        )
        editor.dueDate = dueDate
        return editor
    }

    /// Whether this is the row of `task`, also after Google gave it its real
    /// ID.
    func edits(_ taskID: String, in state: AppState) -> Bool {
        !isNew && (editor.original.id == taskID || state.adoptedTaskIDs[editor.original.id] == taskID)
    }

    /// `task` with what is typed, for the lines under the title.
    func shown(_ task: TaskItem) -> TaskItem { editor.changed(task) ?? task }

    var hasTitle: Bool { !editor.title.allSatisfy(\.isWhitespace) }

    // MARK: - A new task's place

    /// Google has one level of subtasks, and they are in their parent's list.
    func setParent(_ parentID: String?) { self.parentID = parentID }

    func setList(_ listID: String) {
        guard isNew, listID != self.listID else { return }
        self.listID = listID
        parentID = nil
    }

    // MARK: - Saving

    /// Saves what is typed. A new task without a title is not added, unless it
    /// has notes: their first line is then its title, so they are kept. Returns
    /// whether there was something to add; `added` gets the task.
    @discardableResult
    func save(in state: AppState, isLast: Bool, added: (@MainActor (TaskItem) -> Void)? = nil) -> Bool {
        guard isNew else {
            editor.save(in: state)
            return false
        }
        let firstLine = { (text: String) in
            text.split(whereSeparator: \.isNewline).lazy
                .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        }
        let typed = editor.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let title = typed.isEmpty ? firstLine(editor.notes) : typed else { return false }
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
            isLast: isLast,
            added: added
        )
        editor = Self.blank(listID: listID, dueDate: firstDueDate)
        showsNotes = false
        addedCount += 1
        return true
    }
}

extension AppState {
    /// The lists a new task can go to here.
    func listsForNewTask(in pane: TaskListPane) -> [TaskList] { taskLists }

    /// Whether a task typed at the end of `pane` stays there: in Google's own
    /// order, from top to bottom. In All, at the end of its list.
    func addsAtEnd(in pane: TaskListPane) -> Bool {
        canReorderWithinLists(in: pane) || (canReorderTasks(in: pane) && !pane.isSortReversed)
    }

    /// The new row of `pane`, under `parentID` if given; nil without a list to
    /// add to, as in Completed.
    func newInlineEdit(in pane: TaskListPane, parentID: String? = nil) -> InlineEdit? {
        guard fixedView(in: pane) != .completed,
              let listID = parentID.flatMap({ self.listID(ofTaskID: $0, in: pane) })
                ?? addTargetList(in: pane)?.id ?? selectedList(in: pane)?.id
        else { return nil }
        return InlineEdit(
            newIn: listID, parentID: parentID, dueDate: fixedView(in: pane)?.newTaskDueDate(now: now),
            shownIn: selection(in: pane)
        )
    }

    /// The task a new last row would go under: the last open top-level one.
    func parentForNewLastRow(in pane: TaskListPane) -> String? {
        guard canReorderTasks(in: pane), !pane.isSearching else { return nil }
        return TaskListPresentation.incompleteRootTasks(from: self, pane: pane).last?.id
    }
}
