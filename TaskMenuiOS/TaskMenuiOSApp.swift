import SwiftUI
import UserNotifications

@main
struct TaskMenuiOSApp: App {
    @State private var state: AppState
    @State private var keys = KeyCommands()
    private let options: LaunchOptions
    private let isLive: Bool
    private let metricKitService: MetricKitService?
    private let openRequests: OpenRequests
    /// The notification center does not keep its delegate alive.
    private let reminderDelegate: ReminderDelegate

    init() {
        let options = LaunchOptions(arguments: CommandLine.arguments)
        self.options = options
        openRequests = OpenRequests()
        reminderDelegate = ReminderDelegate(openRequests: openRequests)
        // Set before launch ends, or the tap that launched the app is lost.
        UNUserNotificationCenter.current().delegate = reminderDelegate
        // Unit tests run inside the app: they get the fakes too, signed out,
        // so a test run never reads the real Keychain or reaches Google.
        let isUnitTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        isLive = !isUnitTesting && !options.isTesting
        if !isLive {
            _state = State(initialValue: AppStateFactory.testing(isUnitTesting ? .unitTestHost : options))
            metricKitService = nil
        } else {
            _state = State(initialValue: AppStateFactory.live())
            let service = MetricKitService()
            service.start()
            metricKitService = service
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView(state: state, options: options, openRequests: openRequests, checkSignIn: checkSignIn)
                .environment(keys)
        }
        .commands { TaskCommands(keys: keys) }
        .backgroundTask(.appRefresh(BackgroundRefresh.identifier)) { [state] in
            await BackgroundRefresh.run(state)
        }
    }

    private func checkSignIn() {
        guard isLive, !state.isSignedIn, !state.isSigningIn, state.errorMessage == nil else { return }
        // iOS can launch the app before the first unlock after a restart,
        // when the Keychain and the saved tasks cannot be read yet.
        if AppStateFactory.hasStoredSignIn() {
            state = AppStateFactory.live()
        } else {
            state.finishLostSignIn()
        }
    }
}
