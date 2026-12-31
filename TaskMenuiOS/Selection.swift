import Foundation

/// What the task side shows. Only a list so far: views across the lists, such
/// as Today, will be another case.
enum Selection: Hashable {
    case list(String)

    /// How the last one on screen is kept until the next launch.
    var stored: String {
        switch self {
        case .list(let id): "list:" + id
        }
    }
}

extension AppState {
    /// Nil until the lists are loaded, or when there are none.
    func selection(in pane: TaskListPane) -> Selection? {
        selectedList(in: pane).map { .list($0.id) }
    }

    func show(_ selection: Selection, in pane: TaskListPane) async {
        pane.searchText = ""
        switch selection {
        case .list(let id): await selectList(id, in: pane)
        }
    }
}
