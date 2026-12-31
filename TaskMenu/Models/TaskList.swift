import Foundation

struct TaskList: Codable, Identifiable, Sendable, Equatable {
    let id: String
    var title: String
    let selfLink: String?
    let updated: String?
    /// The Google account the list belongs to (OpenID `sub`). Google doesn't
    /// send it: `AppState` fills it in, and it is saved with the task cache.
    /// Nil until the account is identified.
    var accountID: String?
}

struct TaskListCollection: Codable, Sendable {
    let kind: String?
    let etag: String?
    let items: [TaskList]?
    let nextPageToken: String?
}
