import SwiftUI

/// The first screen: every account's lists, with their open tasks. On iPad it
/// is the sidebar.
struct HomeScreen: View {
    let state: AppState
    @Binding var selection: Selection?
    @Binding var showsSettings: Bool
    /// Beside the tasks, which have the banner and New Task themselves.
    let isSidebar: Bool
    let addTask: () -> Void
    @State private var addsList = false
    @State private var newListTitle = ""
    @State private var newListAccountID: String?

    var body: some View {
        List(selection: $selection) {
            if !isSidebar || state.taskLists.isEmpty { StatusBanner(state: state).homeBlock() }
            if state.isDemoMode {
                Section {
                    Button("Exit the Demo") { state.exitDemoMode() }
                } footer: {
                    Text("You're looking at sample data. Nothing here is saved.")
                }
            }
            ForEach(ListSections.make(taskLists: state.taskLists, accounts: state.accounts)) { section in
                Section {
                    ForEach(section.lists) { row($0) }
                    if section.needsSignIn {
                        Button("Sign In Again…") { Task { await state.addAccount(signingInAgainTo: section.id) } }
                            .disabled(state.isAddingAccount)
                    }
                } header: {
                    if let title = section.title { Text(title).textCase(nil) }
                }
            }
        }
        .modifier(HomeListStyle(isSidebar: isSidebar))
        .listSectionSpacing(.compact)
        .alert("New List", isPresented: $addsList) {
            TextField("Name", text: $newListTitle)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                Task { await state.createTaskList(title: newListTitle, accountID: newListAccountID) }
            }
        }
        .overlay {
            if state.taskLists.isEmpty {
                if state.isLoading {
                    ProgressView()
                } else if state.isOffline || state.errorMessage != nil {
                    CantLoadView(title: "Can't Load Your Lists") { await state.refreshEverything() }
                }
            }
        }
        .refreshable { await state.refreshEverything() }
        .navigationTitle("Lists")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Settings", systemImage: "gearshape") { showsSettings = true }
            }
        }
        .safeAreaInset(edge: .bottom) { if !state.taskLists.isEmpty { bottomBar } }
    }

    private func row(_ list: TaskList) -> some View {
        let tag = Selection.list(list.id)
        let count = state.openTaskCount(ofListID: list.id)
        return HStack(spacing: 8) {
            Label {
                Text(list.title)
            } icon: {
                Image(systemName: "list.bullet").foregroundStyle(iconStyle(isSelected: selection == tag))
            }
            Spacer(minLength: 0)
            if let count, count > 0 { Text(count, format: .number).foregroundStyle(.secondary) }
            if !isSidebar {
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
        }
        .tag(tag)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(list.title)
        .accessibilityValue(count.map { "\($0) open" } ?? "")
        .accessibilityAddTraits(.isButton)
    }

    /// Before iOS 26 the selected row is filled with the tint, on which a
    /// tinted icon would not show.
    private func iconStyle(isSelected: Bool) -> AnyShapeStyle {
        if #unavailable(iOS 26), isSelected { return AnyShapeStyle(.foreground) }
        return AnyShapeStyle(.tint)
    }

    private var bottomBar: some View {
        HStack {
            if !isSidebar {
                NewTaskButton(action: addTask)
                Spacer()
            }
            addListButton
            if isSidebar { Spacer() }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.bar)
    }

    /// With several accounts it first asks which one gets the list.
    @ViewBuilder
    private var addListButton: some View {
        if state.hasSeveralAccounts {
            Menu("Add List") {
                ForEach(state.accounts.filter { !$0.needsSignIn }) { account in
                    Button(account.displayName) { askForNewList(accountID: account.id) }
                }
            }
        } else {
            Button("Add List") { askForNewList(accountID: nil) }
        }
    }

    private func askForNewList(accountID: String?) {
        newListAccountID = accountID
        newListTitle = ""
        addsList = true
    }
}

/// "+ New Task" at the bottom of the screens.
struct NewTaskButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "plus.circle.fill").font(.title2)
                Text("New Task").fontWeight(.semibold)
            }
        }
        .buttonStyle(.borderless)
    }
}

/// Nothing to show because Google could not be reached.
struct CantLoadView: View {
    let title: LocalizedStringKey
    let retry: @MainActor () async -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "exclamationmark.icloud")
        } description: {
            Text("Check your connection, then try again.")
        } actions: {
            Button("Try Again") { Task { await retry() } }
        }
    }
}

private struct HomeListStyle: ViewModifier {
    let isSidebar: Bool

    func body(content: Content) -> some View {
        if isSidebar { content.listStyle(.sidebar) } else { content.listStyle(.insetGrouped) }
    }
}

private extension View {
    /// A row of the home list that brings its own background.
    func homeBlock() -> some View {
        listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .selectionDisabled()
    }
}
