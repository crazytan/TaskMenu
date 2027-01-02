import Foundation
@testable import TaskMenu

actor TestDueDateNotificationService: DueDateNotificationServicing {
    struct SyncCall: Sendable {
        let tasks: [TaskItem]
        let list: TaskList
        var accountName: String?
    }

    private(set) var syncCalls: [SyncCall] = []
    private(set) var removedTaskIDs: [[String]] = []
    private(set) var removedListIDs: [String] = []
    /// Lists whose reminders were all removed, in call order.
    private(set) var removedAllForListIDs: [String] = []
    private(set) var removeAllCallCount = 0
    /// Ordered record of every call ("sync", "removeTasks", "removeList", "removeAll").
    private(set) var eventLog: [String] = []

    /// Until `answerQuestion()`, a sync waits like the real one does while the
    /// system's notification question is on screen.
    private var isAsking = false
    private var waitingSyncs: [CheckedContinuation<Void, Never>] = []
    var isWaitingForAnswer: Bool { !waitingSyncs.isEmpty }

    func askQuestion() { isAsking = true }

    func answerQuestion() {
        isAsking = false
        waitingSyncs.forEach { $0.resume() }
        waitingSyncs = []
    }

    func syncNotifications(for tasks: [TaskItem], in list: TaskList, accountName: String?) async {
        if isAsking { await withCheckedContinuation { waitingSyncs.append($0) } }
        syncCalls.append(SyncCall(tasks: tasks, list: list, accountName: accountName))
        eventLog.append("sync")
    }

    func removeNotifications(forTaskIDs taskIDs: [String], inListID listID: String) async {
        removedTaskIDs.append(taskIDs)
        removedListIDs.append(listID)
        eventLog.append("removeTasks")
    }

    func removeNotifications(forListID listID: String) async {
        removedAllForListIDs.append(listID)
        eventLog.append("removeList")
    }

    private(set) var replacedIDs: [String: String] = [:]
    func replaceID(_ temporaryID: String, with id: String) async {
        replacedIDs[temporaryID] = id
    }

    func removeAllNotifications() async {
        removeAllCallCount += 1
        eventLog.append("removeAll")
    }

    func latestSyncCall() -> SyncCall? {
        syncCalls.last
    }
}
