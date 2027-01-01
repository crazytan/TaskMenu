import Foundation

/// Builds the one `AppState` of a launch.
@MainActor
enum AppStateFactory {
    /// The real Keychain and Google. The lists, and changes that have not
    /// reached Google, are saved on the device.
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
        countEveryList(in: state)
        return state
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
        let hasAccounts = !options.isSignedOut && !options.isDemo && !options.isOffline
        let state = AppState(
            authService: GoogleAuthService(keychain: TestingWindowKeychainService(), legacyKeychain: nil),
            api: options.isOffline ? OfflineTestingWindowTasksAPI() as any TasksAPIProtocol : TestingWindowTasksAPI(),
            userDefaults: userDefaults,
            dueDateNotificationService: NoOpDueDateNotificationService(),
            widgetSnapshotPublisher: TaskWidgetSnapshotPublisher(store: widgetStore),
            taskCacheStore: taskCacheStore,
            widgetPendingCompletions: widgetStore.pendingCompletions,
            accountProvider: hasAccounts
                ? TestingWindowAccountProvider(
                    count: options.hasTwoAccounts ? 2 : 1, isSecondExpired: options.isSecondAccountExpired
                )
                : nil
        )
        countEveryList(in: state)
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
        return state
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

    /// The lists screen shows each list's open tasks. The refresh behind the
    /// Mac's menu bar count fetches the lists that aren't on screen.
    private static func countEveryList(in state: AppState) {
        state.menuBarCounterMode = .openTasks
    }
}
