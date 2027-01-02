import Foundation

/// What the banner under the title says. Nil most of the time: only when
/// something keeps the tasks here and in Google Tasks apart.
struct StatusNote: Equatable {
    enum Kind: Equatable {
        case error, offline, signingOut, conflicts
    }

    var kind: Kind
    var text: String

    /// `savedAt` is when the tasks last came from Google.
    static func make(
        error: String?,
        isOffline: Bool,
        savedAt: Date?,
        waitingCount: Int,
        conflictCount: Int,
        isSigningOut: Bool,
        now: Date
    ) -> StatusNote? {
        if let error { return StatusNote(kind: .error, text: error) }
        if isSigningOut {
            return StatusNote(
                kind: .signingOut,
                text: waitingCount == 0 ? "Signing out after the last change." : "Signing out after \(changes(waitingCount)) sync."
            )
        }
        // It needs an answer, also without a connection.
        if conflictCount > 0 {
            return StatusNote(
                kind: .conflicts,
                text: conflictCount == 1 ? "1 change needs your review." : "\(conflictCount) changes need your review."
            )
        }
        guard isOffline else { return nil }
        if waitingCount > 0 {
            return StatusNote(kind: .offline, text: "Offline. \(changes(waitingCount)) will be sent later.")
        }
        return StatusNote(kind: .offline, text: savedAt.map { "Offline. \(updatedText($0, now: now))." } ?? "Offline.")
    }

    private static func changes(_ count: Int) -> String { count == 1 ? "1 change" : "\(count) changes" }
}

/// "Updated just now", "Updated 5 min ago", "Updated 9:38 AM".
func updatedText(_ date: Date, now: Date) -> String {
    let minutes = Int(now.timeIntervalSince(date) / 60)
    if minutes < 1 { return "Updated just now" }
    if minutes < 60 { return "Updated \(minutes) min ago" }
    let isToday = Calendar.current.isDate(date, inSameDayAs: now)
    return "Updated " + date.formatted(date: isToday ? .omitted : .abbreviated, time: .shortened)
}

extension AppState {
    var statusNote: StatusNote? {
        // Demo mode has only its own errors.
        guard !isDemoMode else {
            return errorMessage.map { StatusNote(kind: .error, text: $0) }
        }
        // A new task can wait as several edits, but is one change to whoever
        // added it.
        let waiting = Set(pendingEdits.edits.map { $0.taskID ?? $0.id.uuidString })
        return StatusNote.make(
            // Being offline is a state, not an error.
            error: isConnectionError ? nil : errorMessage,
            isOffline: isOffline,
            // Opened without a connection, only the saved tasks have a time.
            savedAt: tasksUpdatedDate ?? savedTasksDate,
            waitingCount: waiting.count,
            conflictCount: pendingEditConflicts.count,
            isSigningOut: pendingSignOut != nil,
            now: Date()
        )
    }

    /// The account a conflict belongs to, where there are several.
    func accountName(for conflict: PendingEditConflict) -> String? {
        guard hasSeveralAccounts else { return nil }
        let accountID = conflict.edit.accountID
            ?? taskLists.first { $0.id == conflict.edit.listID }?.accountID
        return accounts.first { $0.id == accountID }?.displayName
    }
}

/// A change that clashes with one made elsewhere, as the review shows it: a
/// card for each version.
struct ConflictReview: Equatable {
    struct Card: Equatable {
        var heading: String
        var title: String
        var details: [String]
        /// Nil when this version can't be kept.
        var button: String?
    }

    var question: String
    /// The account, where there are several, and the list.
    var place: String?
    var explanation: String?
    var mine: Card
    var googles: Card

    init(_ conflict: PendingEditConflict, accountName: String?, listTitle: String?) {
        let alert = PendingEditPresentation.conflictAlert(for: conflict)
        question = alert.messageText
        let place = [accountName, listTitle].compactMap { $0 }.joined(separator: " · ")
        self.place = place.isEmpty ? nil : place

        mine = Card(
            heading: "Your change", title: conflict.title, details: [conflict.changeDescription],
            button: alert.keepMineTitle
        )
        if case .update(_, _, let after) = conflict.edit.kind {
            mine.details = Self.details(of: after, against: conflict.serverTask)
        }

        googles = Card(heading: "Google Tasks", title: "", details: [], button: alert.keepGooglesTitle)
        if let updated = conflict.serverTask?.updated.flatMap(DateFormatting.parseRFC3339) {
            googles.heading += " · " + updated.formatted(date: .abbreviated, time: .shortened)
        }
        switch conflict.reason {
        case .changedElsewhere:
            googles.title = conflict.serverTask?.title ?? conflict.title
            googles.details = conflict.serverTask.map {
                Self.details(of: $0, against: { if case .update(_, _, let after) = conflict.edit.kind { after } else { nil } }())
            } ?? []
        case .deletedElsewhere:
            googles.title = "Deleted"
            // What Keep Mine does, or why there is none.
            explanation = alert.informativeText.components(separatedBy: "\n").dropFirst().joined(separator: "\n")
        case .failed(let message):
            googles.title = "Not saved"
            googles.details = [message]
            explanation = alert.informativeText.components(separatedBy: "\n").dropFirst(2).joined(separator: "\n")
        }
        if explanation?.isEmpty == true { explanation = nil }
    }

    /// The date always; what else is said only where the versions differ.
    private static func details(of task: TaskItem, against other: TaskItem?) -> [String] {
        var details: [String] = []
        if let due = task.dueDate {
            details.append(DateFormatting.relativeString(from: due))
        } else if other?.dueDate != nil {
            details.append("No date")
        }
        if task.deadlineDate != other?.deadlineDate {
            details.append("Deadline: " + (task.deadlineDate.map { DateFormatting.relativeString(from: $0) } ?? "None"))
        }
        if task.isCompleted != other?.isCompleted ?? false { details.append(task.isCompleted ? "Completed" : "Not completed") }
        if (task.notes ?? "") != (other?.notes ?? "") { details.append(task.notes.flatMap { $0.isEmpty ? nil : $0 } ?? "No notes") }
        return details
    }
}
