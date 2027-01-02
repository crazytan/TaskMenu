import Foundation

/// What the widget reads and completes tasks with: the shared snapshot, the
/// shared Keychain and Google. Asked for each time, because on iOS the app
/// can turn its testing mode on or off while the extension runs.
enum WidgetServices {
    static var store: TaskWidgetSnapshotStore {
        #if DEBUG && os(iOS)
        if let store = WidgetTestingMode.store { return store }
        #endif
        return TaskWidgetSnapshotStore()
    }

    static var keychain: any KeychainServiceProtocol {
        #if DEBUG && os(iOS)
        if let store = WidgetTestingMode.store { return WidgetTestingKeychain(store: store) }
        #endif
        return KeychainService(accessGroup: SharedConstants.keychainAccessGroup)
    }

    static func api(slot: GoogleCredentialSlot) -> any TasksAPIProtocol {
        #if DEBUG && os(iOS)
        if let store = WidgetTestingMode.store { return WidgetTestingAPI(store: store) }
        #endif
        return GoogleTasksAPI(tokenProvider: WidgetGoogleAccessTokenProvider(slot: slot))
    }
}
