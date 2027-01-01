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
                ForEach(destinations) { list in Button(list.title) { move(list) } }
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
}
