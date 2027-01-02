import SwiftUI

/// The "…" menu of the shown list: sorting, completed tasks, and renaming or
/// deleting the list.
struct ListMenu: View {
    let state: AppState
    let pane: TaskListPane
    @Binding var showsCompleted: Bool
    /// Set where a second list has room.
    var showsTwoLists: Binding<Bool>?
    let select: () -> Void
    @State private var renames = false
    @State private var newTitle = ""
    /// The list being renamed: the one on screen can change meanwhile.
    @State private var listToRename: TaskList?
    @State private var deletion: TaskListDeletionSummary?

    var body: some View {
        Menu("List Options", systemImage: "ellipsis") {
            Button("Select Tasks", systemImage: "checkmark.circle", action: select)
            Picker("Sort by", selection: Binding { pane.sortOrder } set: { state.setSortOrder($0, in: pane) }) {
                ForEach(TaskSortOrder.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.inline)
            Section {
                Toggle("Reverse order", isOn: Binding { pane.isSortReversed } set: { state.setSortReversed($0, in: pane) })
                Toggle("Show completed", isOn: $showsCompleted)
            }
            TwoListsToggle(isOn: showsTwoLists)
            if let list = state.selectedList(in: pane) {
                Section {
                    Button("Rename List…") {
                        listToRename = list
                        newTitle = list.title
                        renames = true
                    }
                    .disabled(!state.canManageTaskList(list.id))
                    Button("Delete List…", role: .destructive) {
                        // Google is asked first how much would be deleted.
                        Task { deletion = await state.deletionSummary(forList: list.id) }
                    }
                    .disabled(!state.canDeleteTaskList(list.id))
                } footer: {
                    if state.isDefaultTaskList(list.id) {
                        Text(TaskListManagementPresentation.defaultListDeleteNote)
                    }
                }
            }
        }
        .holdsLayout(while: renames || deletion != nil)
        .alert("Rename List", isPresented: $renames, presenting: listToRename) { list in
            TextField("Name", text: $newTitle)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { Task { await state.renameTaskList(list.id, to: newTitle) } }
        }
        .alert(
            deletion.map { TaskListManagementPresentation.deleteAlert(for: $0).title } ?? "",
            isPresented: Binding { deletion != nil } set: { if !$0 { deletion = nil } },
            presenting: deletion
        ) { summary in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { Task { await state.deleteTaskList(summary.listID) } }
        } message: { summary in
            Text(TaskListManagementPresentation.deleteAlert(for: summary).message)
        }
    }
}

/// The "…" menu of a view, which is always sorted the same way.
struct ViewMenu: View {
    var showsTwoLists: Binding<Bool>?
    let select: () -> Void

    var body: some View {
        Menu("View Options", systemImage: "ellipsis") {
            Button("Select Tasks", systemImage: "checkmark.circle", action: select)
            TwoListsToggle(isOn: showsTwoLists)
        }
    }
}

/// Only on an iPad, in a window with room for both.
private struct TwoListsToggle: View {
    let isOn: Binding<Bool>?

    var body: some View {
        if let isOn {
            Section { Toggle("Show Two Lists", systemImage: "rectangle.split.2x1", isOn: isOn) }
        }
    }
}
