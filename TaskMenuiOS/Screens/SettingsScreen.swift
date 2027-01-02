import SwiftUI
import UserNotifications

struct SettingsScreen: View {
    @Bindable var state: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var confirmsSignOut = false
    /// iOS doesn't let the app show any.
    @State private var notificationsAreOff = false
    @AppStorage(BackgroundRefresh.isOnKey) private var refreshesInBackground = true

    var body: some View {
        NavigationStack {
            Form {
                if state.isDemoMode {
                    Section("Accounts") {
                        Button("Exit the Demo") {
                            dismiss()
                            state.exitDemoMode()
                        }
                    }
                } else {
                    accountsSection
                }
                tasksSection
                if !state.taskLists.isEmpty { newTasksSection }
                if !state.isDemoMode {
                    refreshSection
                    signOutSection
                }
                Section {
                    Link("Support", destination: Constants.supportURL)
                    Link("Privacy", destination: Constants.privacyURL)
                } footer: {
                    Text("TaskMenu \(state.currentAppVersionDisplay)")
                }
            }
            .listSectionSpacing(.compact)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: String.self) { AccountScreen(state: state, accountID: $0) }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } }
            }
        }
    }

    private var accountsSection: some View {
        Section {
            ForEach(state.accounts) { account in
                NavigationLink(value: account.id) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.displayName)
                        if account.needsSignIn {
                            Text("Needs to sign in again").font(.footnote).foregroundStyle(.red)
                        } else if account.isDefault {
                            Text("Default").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .onMove(perform: state.hasSeveralAccounts ? { move(from: $0, to: $1) } : nil)
            // Not identified yet, or offline.
            if state.accounts.isEmpty { Text(state.googleAccountProfile?.displayEmail ?? "Google Account") }
            if state.canAddAccount {
                Button("Add Account…") { Task { await state.addAccount() } }.disabled(state.isAddingAccount)
            }
        } header: {
            Text("Accounts")
        } footer: {
            if let error = state.accountErrorMessage {
                Text(error).foregroundStyle(.red)
            } else if state.hasSeveralAccounts {
                Text("Touch and hold an account to drag it into another place.")
            }
        }
    }

    private func move(from source: IndexSet, to offset: Int) {
        guard let index = source.first, state.accounts.indices.contains(index) else { return }
        // `offset` counts the account at its old place too.
        state.moveAccount(state.accounts[index].id, to: offset > index ? offset - 1 : offset)
    }

    /// Demo mode reminds of nothing.
    private var tasksSection: some View {
        Section {
            if !state.isDemoMode {
                Toggle("Due date notifications", isOn: $state.dueDateNotificationsEnabled)
                if state.dueDateNotificationsEnabled, notificationsAreOff {
                    Button("Allow Notifications in Settings…") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                    }
                }
            }
            Toggle("Show notes in lists", isOn: $state.notesPreviewEnabled)
            Toggle("Format notes as Markdown", isOn: $state.markdownNotesEnabled)
        } header: {
            Text("Tasks")
        } footer: {
            if !state.isDemoMode { Text("Notifications come at 9:00 on the day a task is scheduled.") }
        }
        // Also when coming back from the Settings app.
        .task(id: scenePhase) {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            notificationsAreOff = settings.authorizationStatus == .denied
        }
    }

    private var refreshSection: some View {
        Section("Sync") {
            Toggle("Refresh in the background", isOn: $refreshesInBackground)
                .onChange(of: refreshesInBackground) { BackgroundRefresh.schedule(for: state) }
            if let date = state.tasksUpdatedDate {
                LabeledContent(
                    "Last refresh",
                    value: date.formatted(date: Calendar.current.isDateInToday(date) ? .omitted : .abbreviated, time: .shortened)
                )
            }
        }
    }

    private var newTasksSection: some View {
        Section {
            Picker(selection: Binding { state.newTaskList?.id } set: { state.setNewTaskList($0) }) {
                ForEach(ListSections.make(taskLists: state.taskLists, accounts: state.accounts).filter { !$0.lists.isEmpty }) { section in
                    Section(section.title ?? "") {
                        ForEach(section.lists) { Text($0.title).tag(Optional($0.id)) }
                    }
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Default list")
                    if state.hasSeveralAccounts, let account = state.accounts.first(where: { $0.id == state.newTaskList?.accountID }) {
                        Text(account.displayName).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        } header: {
            Text("New Tasks")
        } footer: {
            Text("Tasks you add in Today, Scheduled or All go here, unless you pick another list while typing.")
        }
    }

    /// Signing out loses changes that never reached Google, so it says so.
    private var unsynced: PendingEditPresentation.SignOutConfirmation? {
        guard state.requiresSignOutConfirmation else { return nil }
        return PendingEditPresentation.signOutConfirmation(
            queuedCount: state.unsentChangeCount,
            conflictCount: state.pendingEditConflicts.count,
            action: "Sign Out"
        )
    }

    private var signOutSection: some View {
        Section {
            Button(state.hasSeveralAccounts ? "Sign Out of All Accounts" : "Sign Out", role: .destructive) {
                confirmsSignOut = true
            }
            .confirmationDialog(
                unsynced?.messageText ?? "Sign out of TaskMenu?",
                isPresented: $confirmsSignOut,
                titleVisibility: .visible
            ) {
                if let syncFirst = unsynced?.syncFirstTitle {
                    Button(syncFirst) {
                        dismiss()
                        Task { await state.signOutAfterSync() }
                    }
                }
                Button(unsynced?.discardTitle ?? "Sign Out", role: .destructive) {
                    dismiss()
                    // An old error would show on the sign-in screen.
                    state.errorMessage = nil
                    state.signOut()
                }
            } message: {
                Text(unsynced?.informativeText ?? "Your tasks stay in Google Tasks.")
            }
        }
    }
}

/// One account: make it the default, sign in again, or remove it.
struct AccountScreen: View {
    let state: AppState
    let accountID: String
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsRemoval = false

    private var account: SignedInAccount? { state.accounts.first { $0.id == accountID } }

    var body: some View {
        Form {
            if let account {
                Section {
                    LabeledContent("Google account", value: account.email ?? "Unknown")
                    if account.needsSignIn {
                        Button("Sign In Again…") { Task { await state.addAccount(signingInAgainTo: accountID) } }
                            .disabled(state.isAddingAccount)
                    }
                } footer: {
                    if let error = state.accountErrorMessage { Text(error).foregroundStyle(.red) }
                }
                if state.hasSeveralAccounts {
                    Section {
                        if account.isDefault {
                            LabeledContent("Default account", value: "Yes")
                        } else {
                            Button("Make Default") { state.setDefaultAccount(accountID) }
                        }
                    }
                    Section { removeButton(account) }
                }
            }
        }
        .listSectionSpacing(.compact)
        .navigationTitle(account?.displayName ?? "Account")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func removeButton(_ account: SignedInAccount) -> some View {
        Button("Remove Account", role: .destructive) { confirmsRemoval = true }
            .confirmationDialog(
                "Remove \(account.displayName)?", isPresented: $confirmsRemoval, titleVisibility: .visible
            ) {
                Button("Remove", role: .destructive) {
                    dismiss()
                    Task { await state.removeAccount(accountID) }
                }
            } message: {
                Text(AccountRemovalPresentation.message(
                    unsyncedChangeCount: state.unsyncedChangeCount(forAccount: accountID)
                ))
            }
    }
}
