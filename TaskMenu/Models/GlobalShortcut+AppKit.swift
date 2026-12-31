import AppKit
import Carbon.HIToolbox

extension GlobalShortcut {
    init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, keyLabel: String) {
        self.init(keyCode: keyCode, modifierFlagsRawValue: modifiers.rawValue, keyLabel: keyLabel)
    }

    var modifiers: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifierFlagsRawValue) }

    /// The modifiers as Carbon's hot key functions count them.
    var carbonModifiers: UInt32 {
        var result = 0
        if modifiers.contains(.command) { result |= cmdKey }
        if modifiers.contains(.option) { result |= optionKey }
        if modifiers.contains(.control) { result |= controlKey }
        if modifiers.contains(.shift) { result |= shiftKey }
        return UInt32(result)
    }
}

/// What a key press means while Settings records a shortcut.
enum ShortcutRecorderInput: Equatable {
    case cancel
    case clear
    case reject
    case record(GlobalShortcut)

    private static let namedKeys: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤", kVK_Tab: "⇥", kVK_Escape: "⎋",
        kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17",
        kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20"
    ]

    /// Escape and Delete on their own cancel and clear. Anything else is
    /// recorded if it has Command or Control. `character` is what the key
    /// types without modifiers, so ⇧⌘1 isn't shown as ⇧⌘!.
    static func interpret(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, character: String?) -> ShortcutRecorderInput {
        let label = namedKeys[Int(keyCode)] ?? printableLabel(character)
        let shortcut = GlobalShortcut(keyCode: keyCode, modifiers: modifiers, keyLabel: label)
        if shortcut.modifiers.isEmpty {
            switch Int(keyCode) {
            case kVK_Escape: return .cancel
            case kVK_Delete, kVK_ForwardDelete: return .clear
            default: break
            }
        }
        guard !label.isEmpty, shortcut.hasRequiredModifier else { return .reject }
        return .record(shortcut)
    }

    /// Empty for a key without a character of its own: AppKit reports those as
    /// control or private-use characters.
    private static func printableLabel(_ character: String?) -> String {
        let label = (character ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let isPrintable = label.unicodeScalars.allSatisfy {
            ![.control, .privateUse, .unassigned].contains($0.properties.generalCategory)
        }
        return isPrintable ? label : ""
    }
}
