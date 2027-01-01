import SwiftUI

@main
struct TaskMenuiOSApp: App {
    @State private var state: AppState
    private let options: LaunchOptions
    private let metricKitService: MetricKitService?
    private let openRequests = OpenRequests()

    init() {
        let options = LaunchOptions(arguments: CommandLine.arguments)
        self.options = options
        // Unit tests run inside the app: they get the fakes too, signed out,
        // so a test run never reads the real Keychain or reaches Google.
        let isUnitTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if isUnitTesting || options.isTesting {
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
            RootView(state: state, options: options, openRequests: openRequests)
        }
    }
}
