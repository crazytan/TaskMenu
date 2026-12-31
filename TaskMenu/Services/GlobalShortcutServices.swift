import Foundation

/// Registers one system-wide hot key at a time.
@MainActor
protocol GlobalHotKeyRegistering: AnyObject {
    /// Replaces the current hot key. If macOS refuses `shortcut`, the current
    /// one stays registered and this returns false.
    func register(_ shortcut: GlobalShortcut, onPress: @escaping @MainActor () -> Void) -> Bool
    func unregister()
}

/// Whether macOS itself uses a key combination. It takes those before any app
/// sees them, although registering one reports success.
@MainActor
protocol SystemShortcutChecking: AnyObject {
    func isReservedBySystem(_ shortcut: GlobalShortcut) -> Bool
}
