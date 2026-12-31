import Carbon.HIToolbox

/// `RegisterEventHotKey` from Carbon: it works in the sandbox and, unlike a
/// global `NSEvent` monitor for keys, needs no Accessibility permission.
@MainActor
final class CarbonGlobalHotKeyService: GlobalHotKeyRegistering {
    /// "TMhk", marking our hot keys among an event's.
    private static let signature: OSType = 0x544D_686B

    private var registered: GlobalShortcut?
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var onPress: (@MainActor () -> Void)?

    func register(_ shortcut: GlobalShortcut, onPress: @escaping @MainActor () -> Void) -> Bool {
        if let registered, registered.hasSameKeys(as: shortcut) {
            // macOS refuses the same keys twice, even to the app holding them.
            self.onPress = onPress
            return true
        }
        guard installHandlerIfNeeded() else { return false }
        var newRef: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(shortcut.keyCode),
            shortcut.carbonModifiers,
            EventHotKeyID(signature: Self.signature, id: 1),
            GetApplicationEventTarget(),
            0,
            &newRef
        )
        guard status == noErr, let newRef else { return false }
        unregister()
        hotKeyRef = newRef
        registered = shortcut
        self.onPress = onPress
        return true
    }

    func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
        registered = nil
        onPress = nil
    }

    fileprivate func handlePress() {
        onPress?()
    }

    /// Lives for the process, like the service itself.
    private func installHandlerIfNeeded() -> Bool {
        guard handlerRef == nil else { return true }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        return InstallEventHandler(
            GetApplicationEventTarget(),
            globalHotKeyHandler,
            1,
            &eventType,
            Unmanaged.passUnretained(self).toOpaque(),
            &handlerRef
        ) == noErr
    }
}

/// Carbon delivers hot keys on the main thread.
private func globalHotKeyHandler(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let userData else { return OSStatus(eventNotHandledErr) }
    let service = Unmanaged<CarbonGlobalHotKeyService>.fromOpaque(userData).takeUnretainedValue()
    MainActor.assumeIsolated { service.handlePress() }
    return noErr
}
