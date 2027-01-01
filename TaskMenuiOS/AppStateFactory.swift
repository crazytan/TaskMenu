import UIKit

/// Builds the one `AppState` of a launch.
@MainActor
enum AppStateFactory {
    /// The real Keychain and Google. The lists, and changes that have not
    /// reached Google, are saved on the device. iOS asks to allow
    /// notifications once a task with a date is loaded.
    static func live() -> AppState {
        #if DEBUG
        WidgetTestingMode.stop()
        #endif
        let state = AppState(
            taskCacheStore: FileTaskCacheStore(),
            pendingEditStore: FilePendingEditStore(),
            widgetPendingCompletions: TaskWidgetPendingCompletionStore(),
            networkMonitor: SystemNetworkPathMonitor(),
            accountProvider: KeychainGoogleAccountProvider()
        )
        loadEveryList(in: state)
        state.keepShownTasksFresh { UIApplication.shared.applicationState == .active }
        return state
    }

    /// Whether the Keychain holds a sign-in that `live()` could use.
    static func hasStoredSignIn() -> Bool {
        if GoogleAuthService().isSignedIn { return true }
        let provider = KeychainGoogleAccountProvider()
        let accounts = (try? provider.accountList().accounts) ?? []
        return accounts.contains { provider.makeSession(for: $0).auth?.isSignedIn == true }
    }

    /// Seeded fake lists, all in memory: no Keychain, no Google, no network.
    static func testing(_ options: LaunchOptions) -> AppState {
        let suiteName = "TaskMenu.TestingWindow"
        let userDefaults = UserDefaults(suiteName: suiteName) ?? .standard
        userDefaults.removePersistentDomain(forName: suiteName)

        let taskCacheStore: any TaskCacheStoring = options.isOffline
            ? FileTaskCacheStore(directoryURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("TaskMenu.TestingWindow.TaskCache.\(UUID().uuidString)"))
            : NoOpTaskCacheStore()
        let widgetStore = widgetStore(for: options)
        let queueAPI = options.hasConflict ? QueueTestingWindowTasksAPI() : nil
        let api: any TasksAPIProtocol = if let queueAPI {
            queueAPI
        } else if options.isOffline {
            OfflineTestingWindowTasksAPI()
        } else {
            TestingWindowTasksAPI()
        }
        let hasAccounts = !options.isSignedOut && !options.isDemo && !options.isOffline && !options.hasConflict
        let state = AppState(
            authService: GoogleAuthService(keychain: TestingWindowKeychainService(), legacyKeychain: nil),
            api: api,
            userDefaults: userDefaults,
            dueDateNotificationService: options.hasReminders
                ? DueDateNotificationService(defaults: userDefaults) as any DueDateNotificationServicing
                : NoOpDueDateNotificationService(),
            widgetSnapshotPublisher: TaskWidgetSnapshotPublisher(store: widgetStore),
            taskCacheStore: taskCacheStore,
            widgetPendingCompletions: widgetStore.pendingCompletions,
            accountProvider: hasAccounts
                ? TestingWindowAccountProvider(
                    count: options.hasTwoAccounts ? 2 : 1, isSecondExpired: options.isSecondAccountExpired
                )
                : nil
        )
        loadEveryList(in: state)
        state.sideBySideListsEnabled = options.showsTwoLists
        if options.isSignedOut { return state }
        if options.isDemo {
            state.enterDemoMode()
            return state
        }
        state.isSignedIn = true
        state.googleAccountProfile = GoogleAccountProfile(email: "testing-window@example.com")
        if options.isOffline {
            // Only now: a signed-out start clears the saved tasks.
            taskCacheStore.save(TaskCacheSnapshot(
                accountEmail: nil,
                savedAt: Date().addingTimeInterval(-25 * 60),
                taskLists: TestingWindowTasksAPI.seededLists,
                tasksByListID: TestingWindowTasksAPI.seededTasksByListID()
            ))
            state.restoreSavedTasks()
        }
        if let queueAPI { Task { await makeConflict(in: state, api: queueAPI) } }
        return state
    }

    private static func makeConflict(in state: AppState, api: QueueTestingWindowTasksAPI) async {
        await state.loadTaskLists()
        let taskID = "active-standalone"
        guard var task = state.tasks.first(where: { $0.id == taskID }), let listID = state.selectedListId else { return }
        await api.setOffline(true)
        task.title = "Edited offline"
        await state.updateTask(task)
        await api.editElsewhere(taskID: taskID, in: listID, title: "Edited on another device")
        await api.setOffline(false)
        await state.syncPendingEdits()
    }

    /// The widget shows the sample tasks too, in Debug builds. Unit tests
    /// leave it alone.
    static func widgetStore(for options: LaunchOptions) -> TaskWidgetSnapshotStore {
        #if DEBUG
        let isUnitTest = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if !isUnitTest { return WidgetTestingMode.start(isOffline: options.isWidgetOffline) }
        #endif
        return TaskWidgetSnapshotStore(directoryURL: nil)
    }

    /// The lists screen shows each list's open tasks, and every list gets its
    /// reminders. The refresh behind the Mac's menu bar count fetches the
    /// lists that aren't on screen.
    static func loadEveryList(in state: AppState) {
        state.remindsAboutEveryList = true
        state.menuBarCounterMode = .openTasks
    }
}
