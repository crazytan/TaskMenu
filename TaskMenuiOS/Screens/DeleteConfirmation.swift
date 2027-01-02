import SwiftUI

extension View {
    /// The one question asked before tasks are deleted.
    func deleteConfirmation(
        of tasks: [TaskItem],
        haveSubtasks: Bool,
        isPresented: Binding<Bool>,
        delete: @escaping @MainActor () async -> Void
    ) -> some View {
        alert(
            tasks.count > 1 ? "Delete \(tasks.count) tasks?" : "Delete “\(tasks.first?.title ?? "")”?",
            isPresented: isPresented
        ) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { Task { await delete() } }
        } message: {
            switch (tasks.count > 1, haveSubtasks) {
            case (true, true): Text("These tasks and their subtasks will be deleted.")
            case (true, false): Text("These tasks will be deleted.")
            case (false, true): Text("The task and its subtasks will be deleted.")
            case (false, false): Text("The task will be deleted.")
            }
        }
    }
}
