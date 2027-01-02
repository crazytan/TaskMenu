import SwiftUI

/// The "…" menu of the shown list: sorting, completed tasks, and renaming or
/// deleting the list.
struct ListMenu: View {
    let state: AppState
    let pane: TaskListPane
    @Binding var showsCompleted: Bool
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
        .holdsLayout(while: deletion != nil)
        .nameAlert(
            "Rename List", isPresented: $renames, name: $newTitle, oldName: listToRename?.title ?? "", action: "Rename"
        ) {
            guard let listToRename else { return }
            Task { await state.renameTaskList(listToRename.id, to: newTitle) }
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

/// Asks for a list's name. Cancel asks once more before it drops one typed.
private struct NameAlert: ViewModifier {
    let title: LocalizedStringKey
    @Binding var isPresented: Bool
    @Binding var name: String
    let oldName: String
    let action: LocalizedStringKey
    let save: () -> Void
    @State private var asksToDiscard = false

    private var question: InAppAlert { .discardListName }

    func body(content: Content) -> some View {
        content
            .holdsLayout(while: isPresented || asksToDiscard)
            .alert(title, isPresented: $isPresented) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {
                    let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    asksToDiscard = !typed.isEmpty && typed != oldName
                }
                Button(action, action: save)
            }
            .alert(question.title, isPresented: $asksToDiscard) {
                Button("Keep Editing", role: .cancel) { isPresented = true }
                Button("Discard", role: .destructive) {}
            } message: {
                Text(question.message)
            }
    }
}

extension View {
    func nameAlert(
        _ title: LocalizedStringKey, isPresented: Binding<Bool>, name: Binding<String>, oldName: String = "",
        action: LocalizedStringKey, save: @escaping () -> Void
    ) -> some View {
        modifier(NameAlert(
            title: title, isPresented: isPresented, name: name, oldName: oldName, action: action, save: save
        ))
    }
}

/// The "…" menu of a view, which is always sorted the same way.
struct ViewMenu: View {
    let select: () -> Void

    var body: some View {
        Menu("View Options", systemImage: "ellipsis") {
            Button("Select Tasks", systemImage: "checkmark.circle", action: select)
        }
    }
}
