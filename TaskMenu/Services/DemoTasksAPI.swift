import Foundation

/// In-memory sample data backing demo mode, so the app can be used without a
/// Google account. Mutations live and die with the demo session. Unlike the
/// deliberately odd `TestingWindowTasksAPI` fixtures, this content is realistic.
actor DemoTasksAPI: TasksAPIProtocol {
    private var lists = [
        TaskList(id: "demo-today", title: "Today", selfLink: nil, updated: nil),
        TaskList(id: "demo-work", title: "Work", selfLink: nil, updated: nil),
        TaskList(id: "demo-personal", title: "Personal", selfLink: nil, updated: nil)
    ]
    private var tasksByListID: [String: [TaskItem]]

    init() {
        // Varied `updated` times so "Last modified" orders each list
        // differently from My order, as real Google data would.
        let now = Date()
        func due(inDays offset: Int) -> String? {
            guard let date = Calendar.current.date(byAdding: .day, value: offset, to: Date()) else { return nil }
            return DateFormatting.formatGoogleTaskDueDate(date)
        }

        func task(
            _ id: String,
            _ title: String,
            notes: String? = nil,
            status: TaskItem.TaskStatus = .needsAction,
            dueInDays: Int? = nil,
            deadlineInDays: Int? = nil,
            parent: String? = nil,
            position: Int,
            updatedHoursAgo: Double
        ) -> TaskItem {
            TaskItem(
                id: id,
                title: title,
                notes: notes,
                status: status,
                due: dueInDays.flatMap { due(inDays: $0) },
                selfLink: nil,
                parent: parent,
                position: String(format: "%020d", position),
                updated: DateFormatting.formatRFC3339Timestamp(now.addingTimeInterval(-updatedHoursAgo * 3600)),
                deadline: deadlineInDays
                    .flatMap { Calendar.current.date(byAdding: .day, value: $0, to: now) }
                    .map { TaskDeadline(date: $0) }
            )
        }

        tasksByListID = [
            "demo-today": [
                task(
                    "today-standup",
                    "Write up standup notes",
                    notes: "Blockers first, then what shipped yesterday.",
                    dueInDays: 0,
                    position: 0,
                    updatedHoursAgo: 3
                ),
                task(
                    "today-review",
                    "Review pull requests",
                    notes: """
                    Start with **release blockers**.

                    - [x] Agree on the review order
                    - [ ] Check the open comments
                    - [ ] Merge what is ready
                    """,
                    dueInDays: 0,
                    deadlineInDays: 1,
                    position: 1,
                    updatedHoursAgo: 26
                ),
                task("today-review-api", "Sync the API client changes", parent: "today-review", position: 0, updatedHoursAgo: 5),
                task("today-review-tests", "Leave notes on the test plan", parent: "today-review", position: 1, updatedHoursAgo: 30),
                task("today-invoice", "Send the client invoice", dueInDays: -1, position: 2, updatedHoursAgo: 50),
                task("today-walk", "Afternoon walk", dueInDays: 0, position: 3, updatedHoursAgo: 1),
                task("today-inbox", "Clear the inbox", status: .completed, dueInDays: 0, position: 4, updatedHoursAgo: 8)
            ],
            "demo-work": [
                task(
                    "work-launch",
                    "Ship the 2.0 launch checklist",
                    notes: "Everything below has to land before the announcement goes out.",
                    dueInDays: 3,
                    deadlineInDays: 5,
                    position: 0,
                    updatedHoursAgo: 20
                ),
                task("work-launch-copy", "Finalize the release notes", parent: "work-launch", position: 0, updatedHoursAgo: 4),
                task("work-launch-assets", "Export the marketing screenshots", dueInDays: 1, parent: "work-launch", position: 1, updatedHoursAgo: 10),
                task("work-launch-qa", "Run the regression pass", status: .completed, parent: "work-launch", position: 2, updatedHoursAgo: 30),
                task("work-roadmap", "Draft next quarter's roadmap", dueInDays: 7, position: 1, updatedHoursAgo: 2),
                task("work-onemore", "Book the team offsite", dueInDays: 14, position: 2, updatedHoursAgo: 70),
                task("work-retro", "Schedule the sprint retro", status: .completed, dueInDays: -2, position: 3, updatedHoursAgo: 100)
            ],
            "demo-personal": [
                task("personal-groceries", "Pick up groceries", notes: "Coffee, olive oil, lemons.", dueInDays: 0, position: 0, updatedHoursAgo: 6),
                task("personal-dentist", "Book a dentist appointment", dueInDays: -3, position: 1, updatedHoursAgo: 1),
                task("personal-trip", "Plan the summer trip", dueInDays: 21, position: 2, updatedHoursAgo: 40),
                task("personal-trip-flights", "Compare flight prices", parent: "personal-trip", position: 0, updatedHoursAgo: 12),
                task("personal-trip-stay", "Shortlist places to stay", parent: "personal-trip", position: 1, updatedHoursAgo: 15),
                task("personal-books", "Return the library books", status: .completed, dueInDays: -1, position: 3, updatedHoursAgo: 30)
            ]
        ]
    }

    func listTaskLists() async throws -> [TaskList] {
        lists
    }

    func createTaskList(title: String) async throws -> TaskList {
        let list = TaskList(id: "demo-list-\(UUID().uuidString)", title: title, selfLink: nil, updated: nil)
        lists.append(list)
        tasksByListID[list.id] = []
        return list
    }

    func renameTaskList(listId: String, title: String) async throws -> TaskList {
        guard let index = lists.firstIndex(where: { $0.id == listId }) else {
            throw APIError.serverError(404, "List not found")
        }
        lists[index].title = title
        return lists[index]
    }

    func deleteTaskList(listId: String) async throws {
        guard lists.contains(where: { $0.id == listId }) else {
            throw APIError.serverError(404, "List not found")
        }
        lists.removeAll { $0.id == listId }
        tasksByListID[listId] = nil
    }

    func listTasks(listId: String, showCompleted: Bool, showHidden: Bool) async throws -> [TaskItem] {
        let tasks = tasksByListID[listId] ?? []
        return showCompleted ? tasks : tasks.filter { !$0.isCompleted }
    }

    func createTask(listId: String, title: String, notes: String?, due: String?, parentId: String?) async throws -> TaskItem {
        let task = TaskItem(
            id: UUID().uuidString,
            title: title,
            notes: notes,
            status: .needsAction,
            due: due,
            selfLink: nil,
            parent: parentId,
            position: nil,
            updated: DateFormatting.formatRFC3339Timestamp(Date())
        )
        // Mirror the Tasks API: a task inserted without `previous` becomes the
        // first sibling and the group is renumbered.
        let tasks = tasksWithCreatedTask(task, in: tasksByListID[listId] ?? [])
        tasksByListID[listId] = tasks
        return tasks.first { $0.id == task.id } ?? task
    }

    func updateTask(listId: String, taskId: String, task: TaskItem) async throws -> TaskItem {
        // Mirror the Tasks API, which stamps `updated` on every change, so an
        // edit moves the task to the top under "Last modified".
        let updated = task.stampedAsModified()
        if let index = tasksByListID[listId]?.firstIndex(where: { $0.id == taskId }) {
            tasksByListID[listId]?[index] = updated
        }
        return updated
    }

    func deleteTask(listId: String, taskId: String) async throws {
        let tasks = tasksByListID[listId] ?? []
        let childIDs = tasks.filter { $0.parent == taskId }.map(\.id)
        let removedIDs = Set([taskId] + childIDs)
        tasksByListID[listId]?.removeAll { removedIDs.contains($0.id) }
    }

    func moveTask(
        listId: String,
        taskId: String,
        parentId: String?,
        previousTaskId: String?,
        destinationListId: String?
    ) async throws -> TaskItem {
        if let destinationListId, destinationListId != listId {
            // Cross-list move: the task tree lands first among the destination's roots.
            guard let moved = tasksMovingTaskTree(
                taskId,
                from: tasksByListID[listId] ?? [],
                to: tasksByListID[destinationListId] ?? [],
                parentId: parentId,
                previousTaskId: previousTaskId
            ) else {
                throw APIError.serverError(400, "Invalid move")
            }
            tasksByListID[listId] = moved.source
            tasksByListID[destinationListId] = moved.destination
            return moved.movedTask
        }
        guard let tasks = tasksByListID[listId],
              let reordered = tasksReorderedAfterMove(
                tasks,
                movedTaskID: taskId,
                newParentID: parentId,
                previousTaskID: previousTaskId
              ),
              let movedTask = reordered.first(where: { $0.id == taskId })
        else {
            throw APIError.serverError(400, "Invalid move")
        }
        tasksByListID[listId] = reordered
        return movedTask
    }
}
