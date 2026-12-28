#if DIRECT_DOWNLOAD_BUILD
#if APP_STORE_BUILD
#error("The AppStore configuration must be built from TaskMenu.xcodeproj, which does not link Sparkle (App Review guideline 2.4.5(vii)).")
#endif
import AppKit
import Combine
import Sparkle

/// In-app updates for the notarized direct-download build.
///
/// Only `project-direct.yml` defines `DIRECT_DOWNLOAD_BUILD` and links Sparkle,
/// so nothing here exists in a Mac App Store binary. Sparkle runs inside the
/// sandbox with the hardened runtime and no `com.apple.security.cs.*`
/// exceptions. If an update fails to install, the signing is wrong, not the
/// entitlements.
///
/// The feed URL and the public EdDSA key are `SUFeedURL` and `SUPublicEDKey` in
/// Info.plist, filled from build settings in `project-direct.yml`. Sparkle
/// keeps the user's automatic-check choice in its own defaults.
@MainActor
@Observable
final class SoftwareUpdateService {
    /// The app's updater. Creating it starts the daily check, so the app
    /// delegate touches it at launch. Unit tests, `--testing-window` and builds
    /// without a feed or key get an inert service that never uses the network.
    static let shared: SoftwareUpdateService = {
        guard !TaskMenuApp.isUnitTesting,
              TaskMenuApp.currentUIMode == .menuBar,
              isConfigured(infoDictionary: Bundle.main.infoDictionary ?? [:])
        else {
            return SoftwareUpdateService(
                readiness: Empty().eraseToAnyPublisher(),
                checkForUpdates: {},
                automaticChecks: true,
                setAutomaticChecks: { _ in }
            )
        }

        let session = SparkleSession()
        let updater = session.updater
        let service = SoftwareUpdateService(
            readiness: updater.publisher(for: \.canCheckForUpdates).eraseToAnyPublisher(),
            checkForUpdates: { session.updater.checkForUpdates() },
            automaticChecks: updater.automaticallyChecksForUpdates,
            setAutomaticChecks: { session.updater.automaticallyChecksForUpdates = $0 }
        )
        service.adoptLegacyPreference(from: .standard)
        session.start()
        return service
    }()

    private(set) var canCheckForUpdates = false
    var automaticallyChecksForUpdates: Bool {
        didSet { applyAutomaticChecks(automaticallyChecksForUpdates) }
    }
    @ObservationIgnored private var readinessSubscription: AnyCancellable?
    @ObservationIgnored private let performUpdateCheck: @MainActor () -> Void
    @ObservationIgnored private let applyAutomaticChecks: @MainActor (Bool) -> Void

    init(
        readiness: AnyPublisher<Bool, Never>,
        checkForUpdates: @escaping @MainActor () -> Void,
        automaticChecks: Bool,
        setAutomaticChecks: @escaping @MainActor (Bool) -> Void
    ) {
        performUpdateCheck = checkForUpdates
        automaticallyChecksForUpdates = automaticChecks
        applyAutomaticChecks = setAutomaticChecks
        readinessSubscription = readiness
            .receive(on: DispatchQueue.main)
            .sink { [weak self] ready in
                MainActor.assumeIsolated {
                    self?.canCheckForUpdates = ready
                }
            }
    }

    func checkForUpdates() {
        performUpdateCheck()
    }

    /// Sparkle shows an error at launch when either value is missing, which is
    /// the normal state of a build made before the update key was set up.
    static func isConfigured(infoDictionary: [String: Any]) -> Bool {
        guard let feed = infoDictionary["SUFeedURL"] as? String,
              URL(string: feed)?.scheme == "https",
              let key = infoDictionary["SUPublicEDKey"] as? String
        else { return false }
        return !key.isEmpty
    }

    /// Versions up to 1.8.0 had their own GitHub update check. Someone who
    /// turned that off keeps automatic checks off. The old keys are then
    /// removed, so this happens once.
    func adoptLegacyPreference(from defaults: UserDefaults) {
        if defaults.object(forKey: "automaticUpdateChecksEnabled") as? Bool == false {
            automaticallyChecksForUpdates = false
        }
        for key in ["automaticUpdateChecksEnabled", "lastUpdateCheckDate", "lastAlertedUpdateVersion"] {
            defaults.removeObject(forKey: key)
        }
    }
}

/// Owns Sparkle's controller and is its user-driver delegate, which Sparkle
/// only references weakly.
@MainActor
private final class SparkleSession: NSObject {
    private lazy var controller = SPUStandardUpdaterController(
        startingUpdater: false,
        updaterDelegate: nil,
        userDriverDelegate: self
    )
    var updater: SPUUpdater { controller.updater }

    func start() {
        controller.startUpdater()
    }
}

/// TaskMenu has no Dock icon, so Sparkle would open the window for an update it
/// found by itself behind other apps, where nobody sees it. Taking over that
/// case and asking for the update again brings the window to the front.
extension SparkleSession: @preconcurrency SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem,
        andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        immediateFocus
    }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        guard !handleShowingUpdate else { return }
        updater.checkForUpdates()
    }
}
#endif
