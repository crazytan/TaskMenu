import AppKit
import CoreServices
import ServiceManagement
import UserNotifications

enum TaskMenuUIMode: Equatable {
    case menuBar
    case testingWindow
}

@MainActor
enum TaskMenuApp {
    static let isUnitTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    static var currentUIMode: TaskMenuUIMode {
        uiMode(arguments: CommandLine.arguments)
    }

    /// Screen a `--testing-window --demo` launch opens on its own, so App
    /// Store preview sources can be recaptured identically each release
    /// instead of being clicked through by hand.
    enum CaptureScreen: String {
        case list
        case task
        case settings
    }

    static var captureScreen: CaptureScreen? {
        captureScreen(arguments: CommandLine.arguments)
    }

    /// Prints the identity `AppStorePreviews/capture_sources.py` needs to grab
    /// exactly this window: `screencapture -l<number>` plus the title-bar
    /// height to crop off, in backing pixels.
    /// Moves a capture window onto the sharpest attached display. Without
    /// this the shot follows whichever screen the window happened to open on,
    /// and a 1x display silently yields half-resolution screenshots.
    static func centerOnSharpestScreen(_ window: NSWindow) {
        guard let screen = NSScreen.screens.max(by: { $0.backingScaleFactor < $1.backingScaleFactor })
        else {
            return
        }

        let visible = screen.visibleFrame
        let frame = window.frame
        window.setFrameOrigin(
            NSPoint(
                x: visible.midX - frame.width / 2,
                y: visible.midY - frame.height / 2
            )
        )
    }

    static func printCaptureWindowDescriptor(for window: NSWindow) {
        let scale = window.backingScaleFactor
        let titleBarPoints = window.frame.height - window.contentLayoutRect.height
        print(
            "CAPTURE window=\(window.windowNumber)"
                + " titlebar=\(Int((titleBarPoints * scale).rounded()))"
                + " scale=\(Int(scale))"
                + " width=\(Int(window.frame.width))"
        )
        fflush(stdout)
    }

    static func captureScreen(arguments: [String]) -> CaptureScreen? {
        guard let flagIndex = arguments.firstIndex(of: "--capture"),
              arguments.indices.contains(flagIndex + 1)
        else {
            return nil
        }

        return CaptureScreen(rawValue: arguments[flagIndex + 1])
    }

    /// Whether to print the descriptor of the window to capture. `--capture`
    /// always does. `--announce-window` does it for any other testing-window
    /// state, which is how `AppStorePreviews/screenshot_tour.py` finds it.
    static func announcesWindow(arguments: [String]) -> Bool {
        captureScreen(arguments: arguments) != nil || arguments.contains("--announce-window")
    }

    /// `--testing-window --settings <pane>` also opens Settings on that pane
    /// ("general", "tasks", "account", "sync" or "about").
    static func settingsPane(arguments: [String]) -> SettingsPane? {
        guard let flagIndex = arguments.firstIndex(of: "--settings"),
              arguments.indices.contains(flagIndex + 1)
        else {
            return nil
        }

        return SettingsPane(rawValue: arguments[flagIndex + 1])
    }

    /// `--testing-window --accounts <n>`: how many fake accounts are signed in
    /// (1 or 2). Nil without the flag: one account, and no way to add another.
    static func testingAccountCount(arguments: [String]) -> Int? {
        guard let flagIndex = arguments.firstIndex(of: "--accounts"),
              arguments.indices.contains(flagIndex + 1),
              let count = Int(arguments[flagIndex + 1])
        else {
            return nil
        }

        return min(max(count, 1), 2)
    }

    static func uiMode(arguments: [String]) -> TaskMenuUIMode {
        if arguments.contains("--testing-window") {
            return .testingWindow
        }

        return .menuBar
    }
}

@main
@MainActor
enum TaskMenuApplication {
    private(set) static var installedDelegate: TaskMenuAppDelegate?

    static func main() {
        let application = NSApplication.shared
        let delegate = TaskMenuAppDelegate()
        installedDelegate = delegate
        application.delegate = delegate
        application.run()
    }
}

@MainActor
final class TaskMenuAppDelegate: NSObject, NSApplicationDelegate {
    lazy var appState: AppState = {
        if TaskMenuApp.currentUIMode == .testingWindow {
            return Self.makeTestingWindowAppState()
        }

        let state = AppState(
            taskCacheStore: FileTaskCacheStore(),
            pendingEditStore: FilePendingEditStore(),
            widgetPendingCompletions: TaskWidgetPendingCompletionStore(),
            networkMonitor: SystemNetworkPathMonitor(),
            globalHotKeys: CarbonGlobalHotKeyService(),
            systemShortcuts: CarbonSystemShortcuts(),
            accountProvider: KeychainGoogleAccountProvider()
        )
        // A due task reminds from any list, not only the ones opened.
        state.remindsAboutEveryList = true
        return state
    }()

    /// Builds a fully in-memory `AppState` for `--testing-window` launches:
    /// fake seeded tasks, no Keychain access, no Google credentials, no
    /// notifications, no update checks, and throwaway UserDefaults.
    ///
    /// Adding `--signed-out` starts on the sign-in screen instead, which is
    /// how the demo-mode entry point gets exercised without credentials.
    /// Adding `--demo` skips straight into demo mode.
    /// Adding `--sort-due-date` (or `--sort-last-modified`) starts with the
    /// list sorted by due date (or last modified), `--sort-reversed` starts
    /// with the sort reversed, and `--list <id>` opens on that seeded list
    /// instead of the first one.
    /// Adding `--side-by-side` starts with the two-pane layout on (the second
    /// pane picks the list after the first pane's once the lists load), and
    /// `--secondary-list <id>` puts that seeded list in the second pane
    /// instead, so both panes on one list needs no clicking either.
    /// Adding `--text-size <percent>` starts at the closest text size step.
    /// Adding `--capture` renders the App Store preview states: the same
    /// realistic sample data, but signed in, so no demo banner or demo account
    /// row appears in the marketing screenshots.
    /// Adding `--accounts 2` signs in to two fake accounts, whose Add Account
    /// adds a third without Google, and `--expired-account` has Google refuse
    /// the second one's sign-in.
    /// The saved task cache for a `--testing-window` launch: nothing is
    /// written (the testing window runs in memory) unless `--offline` asks
    /// for a saved cache, which then lives in a fresh temporary directory.
    static func testingWindowTaskCacheStore(arguments: [String]) -> any TaskCacheStoring {
        guard arguments.contains("--offline") else { return NoOpTaskCacheStore() }
        return FileTaskCacheStore(directoryURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("TaskMenu.TestingWindow.TaskCache.\(UUID().uuidString)"))
    }

    /// The `--testing-window` state for these launch `arguments`.
    static func makeTestingWindowAppState(arguments: [String] = CommandLine.arguments) -> AppState {
        let suiteName = "TaskMenu.TestingWindow"
        let userDefaults = UserDefaults(suiteName: suiteName) ?? .standard
        userDefaults.removePersistentDomain(forName: suiteName)

        let isCapture = TaskMenuApp.captureScreen(arguments: arguments) != nil
        // `--offline` opens on the seeded lists as a saved task cache from 25
        // minutes ago, with every Google call failing as if there were no
        // connection, so the offline launch can be seen and captured.
        let isOffline = !isCapture && arguments.contains("--offline")
        // `--offline-queue` loads the seeded lists, then cuts the fake network
        // and makes three edits, so the queued-changes strip shows; the
        // window's Go Online button replays them with a visible delay.
        // Adding `--conflict` also changes one of them "on another device".
        let isOfflineQueue = !isCapture && !isOffline && arguments.contains("--offline-queue")
        let queueAPI = isOfflineQueue ? QueueTestingWindowTasksAPI() : nil
        let queueNetwork = isOfflineQueue ? TestingWindowNetworkMonitor() : nil
        // `--other-account-edits` signs in as a second account while the first
        // one left unsent edits, so the question about them shows.
        let hasOtherAccountEdits = !isCapture && arguments.contains("--other-account-edits")
        let taskCacheStore = testingWindowTaskCacheStore(
            arguments: isOffline ? arguments : arguments.filter { $0 != "--offline" }
        )
        // A fresh temp directory per launch, never the production App Group:
        // `--testing-window` runs fully in memory (seeded fake tasks, no
        // Keychain, no network), and its widget snapshot must stay just as
        // disposable. Real `TaskWidgetSnapshotStore` behavior (coordinated
        // reads/writes, stale-write protection) still runs against it, so
        // load/mutation/sign-out snapshots are provable end to end without
        // ever touching the real container.
        let widgetSnapshotDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TaskMenu.TestingWindow.WidgetSnapshot.\(UUID().uuidString)")
        let legacyKeychain = TestingWindowKeychainService()
        let canHaveAccounts = !isCapture && !isOffline && !isOfflineQueue && !hasOtherAccountEdits
            && !arguments.contains("--signed-out") && !arguments.contains("--demo")
        // `--settings-sync`: two accounts, joining the settings another
        // device shares, with one line nobody can read.
        // `--view-clash` adds a view here with the name of the synced one.
        let hasViewClash = canHaveAccounts && arguments.contains("--view-clash")
        let syncsSettings = canHaveAccounts && (hasViewClash || arguments.contains("--settings-sync")
            || arguments.contains("--settings-list"))
        // `--sync-question`: two accounts on a new device, neither with a
        // settings list, so it asks about the settings sync.
        let asksAboutSync = canHaveAccounts && arguments.contains("--sync-question")
        let accountCount = canHaveAccounts
            ? TaskMenuApp.testingAccountCount(arguments: arguments) ?? (syncsSettings || asksAboutSync ? 2 : nil)
            : nil
        let accountProvider = accountCount.map {
            TestingWindowAccountProvider(
                count: $0,
                isSecondExpired: arguments.contains("--expired-account"),
                hasSyncedSettings: syncsSettings
            )
        }
        let state = AppState(
            authService: GoogleAuthService(
                keychain: TestingWindowKeychainService(),
                legacyKeychain: legacyKeychain,
                migration: KeychainMigration(legacyKeychain: legacyKeychain, sharedKeychain: nil)
            ),
            api: isCapture
                ? DemoTasksAPI()
                : (queueAPI ?? (isOffline ? OfflineTestingWindowTasksAPI() as any TasksAPIProtocol : TestingWindowTasksAPI())),
            userDefaults: userDefaults,
            dueDateNotificationService: NoOpDueDateNotificationService(),
            widgetSnapshotPublisher: TaskWidgetSnapshotPublisher(
                store: TaskWidgetSnapshotStore(directoryURL: widgetSnapshotDirectory)
            ),
            taskCacheStore: taskCacheStore,
            // The queue lives in memory: nothing about the testing window is
            // written to disk unless `--offline` asks for a saved cache.
            pendingEditStore: hasOtherAccountEdits
                ? OtherAccountTestingWindowEditStore() as any PendingEditStoring
                : NoOpPendingEditStore(),
            networkMonitor: queueNetwork,
            // Settings refuses the Mac's own shortcuts here too; nothing
            // recorded in the testing window is ever registered.
            systemShortcuts: CarbonSystemShortcuts(),
            accountProvider: accountProvider
        )
        if asksAboutSync { state.settingsSync.forgetDecision() }
        if let queueAPI, let queueNetwork {
            testingWindowNetworkToggle = TestingWindowNetworkToggle(api: queueAPI, monitor: queueNetwork)
        }
        if arguments.contains("--support-card") {
            userDefaults.set(Date.distantPast, forKey: Constants.UserDefaults.supportCardFirstUseKey)
            userDefaults.set(SupportCard.requiredCompletions, forKey: Constants.UserDefaults.supportCardCompletionsKey)
        }
        if arguments.contains("--sort-due-date") {
            state.taskSortOrder = .dueDate
        }
        if arguments.contains("--sort-last-modified") {
            state.taskSortOrder = .lastModified
        }
        if arguments.contains("--sort-reversed") {
            state.isTaskSortReversed = true
        }
        // `--solid` drops the vibrancy, so a screenshot isn't tinted by
        // whatever wallpaper is behind the window.
        if arguments.contains("--solid") {
            state.reduceTransparency = true
        }
        // `--text-size <percent>` picks the closest text size step.
        if let flagIndex = arguments.firstIndex(of: "--text-size"),
           arguments.indices.contains(flagIndex + 1),
           let percent = Double(arguments[flagIndex + 1]) {
            state.setTextSize(percent / 100)
        }
        // Not signed in yet, so this only records the preference; the signed-in
        // bootstrap (or demo entry) below picks the second pane's list.
        if arguments.contains("--side-by-side") {
            state.sideBySideListsEnabled = true
        }
        // `--popover-size 480x640` opens as if it had been dragged to that.
        if let flagIndex = arguments.firstIndex(of: "--popover-size"), arguments.indices.contains(flagIndex + 1) {
            let sides = arguments[flagIndex + 1].split(separator: "x").compactMap { Double($0) }
            if sides.count == 2 {
                state.setPopoverSize(
                    CGSize(width: sides[0], height: sides[1]),
                    sideBySide: state.sideBySideListsEnabled
                )
            }
        }
        // `--view <name>` opens on a view: today, scheduled, all or completed.
        if let flagIndex = arguments.firstIndex(of: "--view"),
           arguments.indices.contains(flagIndex + 1),
           let view = FixedView.allCases.first(where: { $0.name.lowercased() == arguments[flagIndex + 1] }) {
            Task { @MainActor in
                var remainingPolls = 200
                while !state.hasCompletedInitialTaskLoad, remainingPolls > 0 {
                    remainingPolls -= 1
                    try? await Task.sleep(for: .milliseconds(50))
                }
                guard state.hasCompletedInitialTaskLoad else { return }
                await state.selectView(view.id)
            }
        }
        // `--list <id>` switches to that seeded list (e.g. `seeded-due-dates`)
        // once the first load lands, so screenshots need no clicking, and
        // `--secondary-list <id>` does the same for the second pane. The
        // bootstrap only runs while nothing is selected, so this cannot preset
        // the selection up front. The wait is bounded so a `--signed-out`
        // launch, which never loads, does not poll forever.
        let paneListFlags: [(flag: String, pane: TaskListPane)] = [
            ("--list", state.primaryPane),
            ("--secondary-list", state.secondaryPane)
        ]
        for (flag, pane) in paneListFlags {
            guard let flagIndex = arguments.firstIndex(of: flag),
                  arguments.indices.contains(flagIndex + 1)
            else { continue }
            let listID = arguments[flagIndex + 1]
            Task { @MainActor in
                var remainingPolls = 200
                while !state.hasCompletedInitialTaskLoad, remainingPolls > 0 {
                    remainingPolls -= 1
                    try? await Task.sleep(for: .milliseconds(50))
                }
                guard state.hasCompletedInitialTaskLoad else { return }
                guard state.taskLists.contains(where: { $0.id == listID }) else { return }
                await state.selectList(listID, in: pane)
            }
        }
        guard !arguments.contains("--signed-out") else { return state }
        if hasOtherAccountEdits {
            Task { await state.completeSignIn(profile: GoogleAccountProfile(email: "second@example.com")) }
            return state
        }

        if !isCapture, arguments.contains("--demo") {
            state.enterDemoMode()
            return state
        }

        state.isSignedIn = true
        state.googleAccountProfile = GoogleAccountProfile(
            email: isCapture ? "you@example.com" : "testing-window@example.com"
        )
        if syncsSettings {
            if hasViewClash { state.saveView(TestingWindowAccountProvider.clashingView) }
            state.settingsSync.turnOn(accountID: "1")
            state.settingsSync.showsList = arguments.contains("--settings-list")
        }
        if isOffline {
            // Seeded only now: `init` saw a signed-out session, which clears
            // the store, and restores only for one already signed in.
            taskCacheStore.save(TaskCacheSnapshot(
                accountEmail: nil,
                savedAt: Date().addingTimeInterval(-25 * 60),
                taskLists: TestingWindowTasksAPI.seededLists,
                tasksByListID: TestingWindowTasksAPI.seededTasksByListID()
            ))
            state.restoreSavedTasks()
        }
        if let queueAPI, let queueNetwork {
            let withConflict = arguments.contains("--conflict")
            Task { @MainActor in
                var remainingPolls = 200
                while !state.hasCompletedInitialTaskLoad, remainingPolls > 0 {
                    remainingPolls -= 1
                    try? await Task.sleep(for: .milliseconds(50))
                }
                await queueAPI.setOffline(true)
                queueNetwork.send(false)
                if let target = state.tasks.first(where: { $0.id == "delete-target" }) {
                    await state.toggleTask(target)
                }
                if var edited = state.tasks.first(where: { $0.id == "active-standalone" }) {
                    edited.title = "Edited while offline"
                    await state.updateTask(edited)
                }
                _ = await state.addTask(title: "Added while offline")
                if withConflict {
                    await queueAPI.editElsewhere(taskID: "active-standalone", in: "seeded-list", title: "Edited on another device")
                }
            }
        }
        return state
    }

    /// Set by `--offline-queue`: the fake network the window's button flips.
    private static var testingWindowNetworkToggle: TestingWindowNetworkToggle?

    private var statusBarController: StatusBarController?
    private var testingWindowController: TestingWindowController?
    private var settingsWindowController: SettingsWindowController?
    private var supportWindowController: SupportWindowController?
    #if !DIRECT_DOWNLOAD_BUILD
    private lazy var tipJar: TipJar = {
        let jar = TipJar(
            seller: TaskMenuApp.currentUIMode == .testingWindow
                ? TestingWindowTipSeller(arguments: CommandLine.arguments)
                : StoreKitTipSeller()
        )
        jar.onTip = { [appState] in appState.dismissSupportCard() }
        return jar
    }()
    #endif
    private let metricKitService = MetricKitService()

    /// Buffers a widget deep link that arrives before `statusBarController`
    /// exists (including one that cold-launched the process) until
    /// `flushBufferedDeepLink()` runs.
    private let deepLinkBuffer = DeepLinkColdStartBuffer()
    private let widgetChangeSignal = TaskWidgetChangeSignal()
    private var widgetChangeSignalToken: TaskWidgetChangeSignalToken?
    /// Debounces a burst of widget-originated Darwin notifications (e.g. a
    /// parent completion cascading through several open children) into one
    /// refresh instead of one per notification.
    private var widgetChangeCoalesceTask: Task<Void, Never>?

    /// Registers for "Get URL" Apple Events as early as possible so a link
    /// that cold-launches the app (delivered before
    /// `applicationDidFinishLaunching` finishes standing up the status item)
    /// is not missed. Gated the same way `configureUserInterface` is so
    /// `--testing-window` (no `StatusBarController` to route into) and unit
    /// test runs of `TaskMenuAppTests` (which run the real `NSApplication`
    /// lifecycle in-process but never call `configureUserInterface`) never
    /// register a handler.
    func applicationWillFinishLaunching(_ notification: Notification) {
        guard TaskMenuApp.currentUIMode == .menuBar, !TaskMenuApp.isUnitTesting else { return }

        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    @objc private func handleGetURLEvent(_ event: NSAppleEventDescriptor, withReplyEvent replyEvent: NSAppleEventDescriptor) {
        guard let urlString = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: urlString)
        else { return }

        if let urlToRoute = deepLinkBuffer.receive(url) {
            routeDeepLink(urlToRoute)
        }
    }

    /// Flushes exactly one buffered deep link (if any arrived before this
    /// point) and marks the buffer ready so every later link routes
    /// immediately. Call once `statusBarController` exists.
    private func flushBufferedDeepLink() {
        guard let url = deepLinkBuffer.markReady() else { return }
        routeDeepLink(url)
    }

    /// Clicked due-date reminders. The notification center holds it weakly.
    private lazy var reminderClickDelegate = ReminderClickDelegate { [weak self] identifier in
        self?.openReminder(identifier)
    }

    private func openReminder(_ identifier: String) {
        guard let statusBarController else { return }
        Task { @MainActor [appState] in
            await ReminderClickRouter.route(
                identifier: identifier,
                activate: { NSApp.activate(ignoringOtherApps: true) },
                appState: appState,
                presenter: statusBarController
            )
        }
    }

    private func routeDeepLink(_ url: URL) {
        guard let statusBarController else { return }
        let appState = appState
        Task { @MainActor in
            await TaskWidgetDeepLinkRouter.route(
                url: url,
                activate: { NSApp.activate(ignoringOtherApps: true) },
                appState: appState,
                popover: statusBarController
            )
        }
    }

    /// Observes the widget's Darwin notification (posted after
    /// `CompleteTaskIntent` commits) and refreshes the visible list(s) so a
    /// running TaskMenu reflects a completion made from the widget. Chosen
    /// over reading a coalescing hint from the App Group because it needs no
    /// new shared file/format: `AppState.refreshTasks()` already refreshes
    /// every visible pane's list through the same per-request-start-time
    /// stale-write-protected path the rest of the app uses, so this is both
    /// cheaper (no extra I/O to design or parse) and race-safe by
    /// construction. Never presents an error alert — a failed refresh here
    /// is exactly like any other failed background refresh and only sets
    /// `AppState.errorMessage`.
    private func startObservingWidgetChangeSignal() {
        widgetChangeSignalToken = widgetChangeSignal.startObserving { [weak self] in
            Task { @MainActor in
                self?.handleWidgetChangeSignal()
            }
        }
    }

    private func handleWidgetChangeSignal() {
        widgetChangeCoalesceTask?.cancel()
        widgetChangeCoalesceTask = Task { [weak self] in
            // Coalesce a burst (e.g. a parent-plus-children cascade posting
            // several times in quick succession) into one refresh.
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            guard self.appState.isSignedIn else { return }
            // A completion the widget saved while offline joins the queue,
            // which the refresh sends first.
            self.appState.importWidgetCompletions()
            await self.appState.refreshTasks()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard !TaskMenuApp.isUnitTesting else { return }
        appState.prepareForTermination()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Install before any UI. The main menu is what routes Cut/Copy/Paste/
        // Select All/Undo to the first responder, and every UI mode needs it:
        // popover text fields, the Settings window, and --testing-window.
        TaskMenuMainMenu.install(into: NSApplication.shared)

        if TaskMenuApp.currentUIMode == .testingWindow || !TaskMenuApp.isUnitTesting {
            configureUserInterface(for: TaskMenuApp.currentUIMode)
        }

        Task {
            await appState.bootstrapSignedInState()
        }
    }

    private func configureUserInterface(for uiMode: TaskMenuUIMode) {
        switch uiMode {
        case .menuBar:
            metricKitService.start()
            #if !DIRECT_DOWNLOAD_BUILD
            // Listens for tips that complete outside the Support window.
            _ = tipJar
            #endif
            statusBarController = StatusBarController(appState: appState)
            appState.keepShownTasksFresh { [weak self] in
                self?.statusBarController?.isShownRefreshDue() == true
            }
            // Before launching ends, or a click that launched the app is lost.
            UNUserNotificationCenter.current().delegate = reminderClickDelegate
            appState.activateGlobalShortcut { [weak self] in
                self?.statusBarController?.togglePopoverFromAnyApp()
            }
            #if DIRECT_DOWNLOAD_BUILD
            // Creating the service starts Sparkle's daily check.
            _ = SoftwareUpdateService.shared
            #endif
            flushBufferedDeepLink()
            startObservingWidgetChangeSignal()
        case .testingWindow:
            _ = NSApp.setActivationPolicy(.regular)
            // `--dark` shows the dark look without touching the Mac's setting.
            if CommandLine.arguments.contains("--dark") {
                NSApp.appearance = NSAppearance(named: .darkAqua)
            }
            testingWindowController = TestingWindowController(
                appState: appState,
                networkToggle: Self.testingWindowNetworkToggle
            )
            testingWindowController?.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
            let settingsPane = TaskMenuApp.settingsPane(arguments: CommandLine.arguments)
            if settingsPane != nil || TaskMenuApp.captureScreen == .settings {
                showSettingsWindow(nil)
                settingsWindowController?.select(settingsPane ?? .general)
            }
            let showsSupport = CommandLine.arguments.contains("--support")
            if showsSupport { showSupportWindow(nil) }
            if TaskMenuApp.announcesWindow(arguments: CommandLine.arguments) {
                let captureWindow = showsSupport
                    ? supportWindowController?.window
                    : TaskMenuApp.captureScreen == .settings || settingsPane != nil
                    ? settingsWindowController?.window
                    : testingWindowController?.window
                if let captureWindow {
                    TaskMenuApp.centerOnSharpestScreen(captureWindow)
                    TaskMenuApp.printCaptureWindowDescriptor(for: captureWindow)
                }
            }
        }
    }

    @objc func showSettingsWindow(_ sender: Any?) {
        statusBarController?.forgetAppInFront()
        if settingsWindowController == nil {
            // The testing window must not register the temporary build as a
            // real login item.
            settingsWindowController = TaskMenuApp.currentUIMode == .testingWindow
                ? SettingsWindowController(
                    appState: appState,
                    launchAtLoginService: TestingWindowLaunchAtLoginService()
                )
                : SettingsWindowController(appState: appState)
        }

        settingsWindowController?.showSettings()
        if let window = settingsWindowController?.window {
            statusBarController?.moveOutFromUnderPinnedPopover(window)
        }
    }

    /// The Support window, from the "…" menu, the thank-you card or Settings.
    @objc func showSupportWindow(_ sender: Any?) {
        statusBarController?.forgetAppInFront()
        if supportWindowController == nil {
            #if DIRECT_DOWNLOAD_BUILD
            supportWindowController = SupportWindowController { [appState] in appState.dismissSupportCard() }
            #else
            supportWindowController = SupportWindowController(tipJar: tipJar)
            #endif
        }

        supportWindowController?.showSupport()
        if let window = supportWindowController?.window {
            statusBarController?.moveOutFromUnderPinnedPopover(window)
        }
    }
}

#if !DIRECT_DOWNLOAD_BUILD
/// Tips for testing-window launches, without the App Store. `--tips <outcome>`
/// picks what happens: `offline` (no prices), or what a tip does (`pending`,
/// `fails`, `cancelled`); otherwise a tip goes through.
@MainActor
private final class TestingWindowTipSeller: TipSelling {
    var onTipCompleted: (() -> Void)?
    private let outcome: String?

    init(arguments: [String]) {
        outcome = arguments.firstIndex(of: "--tips")
            .flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
    }

    func offers() async throws -> [TipOffer] {
        if outcome == "offline" { throw TipError.offline }
        return [
            TipOffer(id: "small", name: "Small Tip", price: "$2.99"),
            TipOffer(id: "nice", name: "Nice Tip", price: "$4.99"),
            TipOffer(id: "big", name: "Big Tip", price: "$9.99")
        ]
    }

    func buy(_ offerID: String, in window: NSWindow?) async throws -> TipPurchaseResult {
        try await Task.sleep(for: .milliseconds(700))
        switch outcome {
        case "pending": return .pending
        case "cancelled": return .cancelled
        case "fails": throw TipError.offline
        default: return .completed
        }
    }
}
#endif

/// Login-item stand-in for testing-window launches: the Settings switch flips
/// an in-memory status instead of registering the build with
/// `SMAppService`, and nothing survives a relaunch.
@MainActor
private final class TestingWindowLaunchAtLoginService: LaunchAtLoginServicing {
    private(set) var status: SMAppService.Status = .notRegistered

    func register() throws {
        status = .enabled
    }

    func unregister() throws {
        status = .notRegistered
    }

    func openSystemSettingsLoginItems() {}
}
