import SwiftUI

/// The tasks of one list.
struct TaskListScreen: View {
    let state: AppState
    @Bindable var pane: TaskListPane
    /// Whether the completed tasks show at the end.
    @AppStorage("expandsCompletedTasks") private var expandsCompleted = false
    @State private var tickPause = TickPause()
    /// Whether the title in the list is scrolled away, so the bar shows it.
    @State private var isTitleHidden = false
    /// Of a `TaskCheckbox`.
    @ScaledMetric(relativeTo: .body) private var checkboxWidth: CGFloat = 28

    nonisolated private static let space = "task-list"

    private var title: String { state.selectedList(in: pane)?.title ?? "" }

    var body: some View {
        let rows = tickPause.rows(for: TickPause.Shown(state: state, pane: pane)) ?? TaskRows(state: state, pane: pane)
        list(rows)
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 40)
            .contentMargins(.top, 0, for: .scrollContent)
            .coordinateSpace(.named(Self.space))
            .overlay { if rows.isEmpty { emptyState } }
            .refreshable { await state.refreshShownList(in: pane) }
            .searchable(text: $pane.searchText, prompt: "Search this list")
            .navigationTitle(isTitleHidden ? title : "")
            .navigationBarTitleDisplayMode(.inline)
    }

    private func list(_ rows: TaskRows) -> some View {
        // A search shows every match.
        let active = pane.isSearching ? rows.active : rows.active(folding: pane.collapsedTaskIDs)
        let parentIDs = pane.isSearching ? [] : rows.parentIDs
        return List {
            header
            ForEach(active, id: \.task.id) { row($0, isParent: parentIDs.contains($0.task.id)) }
            if !rows.completed.isEmpty {
                completedHeader(count: rows.completed.count)
                if expandsCompleted || pane.isSearching {
                    ForEach(rows.completed, id: \.task.id) { row($0, isParent: false) }
                }
            }
        }
    }

    /// The title and, under it, whose list this is, in the list itself.
    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
                .onGeometryChange(for: Bool.self) { $0.frame(in: .named(Self.space)).maxY < 0 } action: {
                    isTitleHidden = $0
                }
                // The list lets go of the row once it is out of sight, and
                // of all rows when another screen covers it.
                .onAppear { isTitleHidden = false }
                .onDisappear { isTitleHidden = true }
            if state.hasSeveralAccounts, let account {
                Text(account.displayName).font(.subheadline).foregroundStyle(.secondary)
            }
            StatusBanner(state: state).padding(.top, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 6, trailing: 16))
        .listRowSeparator(.hidden)
    }

    private var account: SignedInAccount? {
        let accountID = state.selectedList(in: pane)?.accountID
        return state.accounts.first { $0.id == accountID }
    }

    private func completedHeader(count: Int) -> some View {
        let isOpen = expandsCompleted || pane.isSearching
        return HStack {
            Text("\(count) completed").foregroundStyle(.secondary)
            Spacer()
            if !pane.isSearching {
                Button(isOpen ? "Hide" : "Show") { withAnimation { expandsCompleted.toggle() } }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(isOpen ? "Hide completed tasks" : "Show completed tasks")
            }
        }
        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
        .listRowSeparator(.hidden)
    }

    private func row(_ entry: TaskListTaskEntry, isParent: Bool) -> some View {
        let task = entry.task
        let indent = CGFloat(entry.indentLevel) * TaskRowMetrics.indent
        let titleStart = indent + checkboxWidth + TaskRowMetrics.spacing
        return HStack(alignment: .firstTextBaseline, spacing: TaskRowMetrics.spacing) {
            TaskCheckbox(task: task, isSubtask: entry.indentLevel > 0) {
                tickPause.toggle(task, in: state, pane: pane)
            }
            TaskRowText(
                task: task,
                showsNotes: state.notesPreviewEnabled,
                // Online, sending it is a matter of a second.
                isPending: state.isOffline && state.isPending(taskID: task.id)
            )
            if isParent {
                FoldButton(isFolded: pane.collapsedTaskIDs.contains(task.id), title: task.title) {
                    withAnimation { pane.toggleCollapsed(task.id) }
                }
            }
        }
        .padding(.leading, indent)
        .alignmentGuide(.listRowSeparatorLeading) { _ in titleStart }
        .listRowInsets(TaskRowMetrics.insets)
    }

    @ViewBuilder
    private var emptyState: some View {
        switch EmptyTaskList.reason(in: state, pane: pane) {
        case .loading: ProgressView()
        case .noSearchResults: ContentUnavailableView.search(text: pane.searchText)
        case .noTasks: ContentUnavailableView("No Tasks", systemImage: "checkmark.circle")
        case .notLoaded: CantLoadView(title: "Can't Load This List") { await state.refreshShownList(in: pane) }
        }
    }
}
