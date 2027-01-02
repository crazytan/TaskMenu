import Foundation

/// A key combination that opens and closes the popover from any app: the
/// virtual key code macOS matches on, the modifiers, and the key's label for
/// Settings, taken from the keyboard when it was recorded.
///
/// Foundation only, because the models are also built for iOS. The AppKit side
/// is in `GlobalShortcut+AppKit.swift`.
struct GlobalShortcut: Codable, Sendable, Equatable {
    let keyCode: UInt16
    /// `NSEvent.ModifierFlags` raw values, without Caps Lock, Fn and the like.
    let modifierFlagsRawValue: UInt
    let keyLabel: String

    private enum Modifier {
        static let shift: UInt = 1 << 17
        static let control: UInt = 1 << 18
        static let option: UInt = 1 << 19
        static let command: UInt = 1 << 20
    }

    static let relevantModifiersRawValue = Modifier.command | Modifier.option | Modifier.control | Modifier.shift

    init(keyCode: UInt16, modifierFlagsRawValue: UInt, keyLabel: String) {
        self.keyCode = keyCode
        self.modifierFlagsRawValue = modifierFlagsRawValue & Self.relevantModifiersRawValue
        self.keyLabel = keyLabel
    }

    /// Option or Shift alone would take ordinary typing, and macOS 15.0 and
    /// 15.1 never deliver those to a sandboxed app.
    var hasRequiredModifier: Bool {
        modifierFlagsRawValue & (Modifier.command | Modifier.control) != 0
    }

    /// ⌘C, ⌘V, ⌘Q and the like would stop working in every app. macOS lets
    /// TaskMenu take them, and doesn't tell.
    var isLeftToApps: Bool {
        modifierFlagsRawValue == Modifier.command
    }

    /// In the order macOS menus use: ⌃⌥⇧⌘.
    var displayString: String {
        var result = ""
        if modifierFlagsRawValue & Modifier.control != 0 { result += "⌃" }
        if modifierFlagsRawValue & Modifier.option != 0 { result += "⌥" }
        if modifierFlagsRawValue & Modifier.shift != 0 { result += "⇧" }
        if modifierFlagsRawValue & Modifier.command != 0 { result += "⌘" }
        return result + keyLabel
    }

    /// Whether both are the same keys, whatever their labels.
    func hasSameKeys(as other: GlobalShortcut) -> Bool {
        keyCode == other.keyCode && modifierFlagsRawValue == other.modifierFlagsRawValue
    }
}

/// Why a shortcut was refused, as Settings says it.
enum GlobalShortcutRefusal: Equatable, Sendable {
    case usedByAnotherApp
    /// macOS takes its own shortcuts before any app sees them.
    case usedByMacOS
    case leftToApps

    var message: String {
        switch self {
        case .usedByAnotherApp: "Used by another app. Choose another shortcut."
        case .usedByMacOS: "Used by macOS. Choose another shortcut."
        case .leftToApps: "Apps use ⌘ with one key themselves. Add ⌃, ⌥ or ⇧."
        }
    }
}
