import AppKit
import Carbon.HIToolbox

/// The shortcuts turned on in System Settings > Keyboard > Keyboard Shortcuts,
/// plus the usual ones in case macOS doesn't list them.
@MainActor
final class CarbonSystemShortcuts: SystemShortcutChecking {
    typealias SymbolicHotKey = (keyCode: UInt16, carbonModifiers: UInt32)

    private static let usual: [(keyCode: Int, modifiers: NSEvent.ModifierFlags)] = [
        (kVK_Space, [.command]),
        (kVK_Space, [.command, .option]),
        (kVK_Space, [.control]),
        (kVK_Space, [.control, .option]),
        (kVK_Space, [.control, .command]),
        (kVK_Tab, [.command]),
        (kVK_Tab, [.command, .shift]),
        (kVK_ANSI_3, [.command, .shift]),
        (kVK_ANSI_4, [.command, .shift]),
        (kVK_ANSI_5, [.command, .shift])
    ]

    private let symbolicHotKeys: @MainActor () -> [SymbolicHotKey]

    init(symbolicHotKeys: @escaping @MainActor () -> [SymbolicHotKey] = CarbonSystemShortcuts.enabledSymbolicHotKeys) {
        self.symbolicHotKeys = symbolicHotKeys
    }

    func isReservedBySystem(_ shortcut: GlobalShortcut) -> Bool {
        if Self.usual.contains(where: {
            shortcut.hasSameKeys(as: GlobalShortcut(keyCode: UInt16($0.keyCode), modifiers: $0.modifiers, keyLabel: ""))
        }) { return true }
        return symbolicHotKeys().contains {
            $0.keyCode == shortcut.keyCode && $0.carbonModifiers == shortcut.carbonModifiers
        }
    }

    /// Read at every check, so a change in System Settings counts.
    static func enabledSymbolicHotKeys() -> [SymbolicHotKey] {
        var unmanaged: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&unmanaged) == noErr,
              let entries = unmanaged?.takeRetainedValue() as? [[String: Any]]
        else { return [] }
        let relevant = UInt32(cmdKey | optionKey | controlKey | shiftKey)
        return entries.compactMap { entry in
            guard entry[kHISymbolicHotKeyEnabled as String] as? Bool == true,
                  let code = entry[kHISymbolicHotKeyCode as String] as? Int,
                  let modifiers = entry[kHISymbolicHotKeyModifiers as String] as? Int,
                  (0..<0xFFFF).contains(code), modifiers >= 0
            else { return nil }
            return (keyCode: UInt16(code), carbonModifiers: UInt32(truncatingIfNeeded: modifiers) & relevant)
        }
    }
}
