import SwiftUI

/// The actions on the selected tasks, in place of the "+" button.
struct SelectionBar: View {
    let tasks: [TaskItem]
    /// The lists they can go to; none across accounts.
    let destinations: [TaskList]
    let mark: (_ done: Bool) -> Void
    let move: (TaskList) -> Void
    let delete: () -> Void

    var body: some View {
        let marksDone = tasks.isEmpty || TaskMenu.marksDone(tasks)
        HStack {
            Button(marksDone ? "Mark Done" : "Mark Not Done") { mark(marksDone) }
            Spacer()
            Menu("Move") {
                Section {
                    ForEach(destinations) { list in Button(list.title) { move(list) } }
                } header: {
                    if let note = Self.moveNote(for: tasks) { Text(note) }
                }
            }
            .disabled(destinations.isEmpty)
            Spacer()
            Button("Delete", role: .destructive, action: delete)
        }
        .disabled(tasks.isEmpty)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar, in: .capsule)
        .padding(.horizontal, 16)
    }

    /// A subtask only moves with its parent: says how many of `tasks` stay.
    static func moveNote(for tasks: [TaskItem]) -> String? {
        let ids = Set(tasks.map(\.id))
        let count = tasks.filter { task in task.parent.map { !ids.contains($0) } ?? false }.count
        guard count > 0 else { return nil }
        return count == 1 ? "1 subtask stays with its parent" : "\(count) subtasks stay with their parents"
    }
}
