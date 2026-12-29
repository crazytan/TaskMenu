import AppKit

/// The "…" menu's Text Size submenu: Bigger, Smaller and Default Size, with
/// the shortcuts the main menu's View menu handles, then the current size.
@MainActor
enum TextSizeMenuItem {
    static func make(appState: AppState) -> NSMenuItem {
        let submenu = NSMenu(title: "Text Size")
        submenu.autoenablesItems = false
        submenu.addItem(command("Bigger", key: "+", isEnabled: appState.canIncreaseTextSize) { [weak appState] in
            appState?.increaseTextSize()
        })
        submenu.addItem(command("Smaller", key: "-", isEnabled: appState.canDecreaseTextSize) { [weak appState] in
            appState?.decreaseTextSize()
        })
        submenu.addItem(command("Default Size", key: "0", isEnabled: !appState.isTextSizeNormal) { [weak appState] in
            appState?.resetTextSize()
        })
        submenu.addItem(.separator())
        let current = NSMenuItem(
            title: "Now \(TaskTextSize.percentLabel(appState.taskTextScale))",
            action: nil,
            keyEquivalent: ""
        )
        current.isEnabled = false
        submenu.addItem(current)

        let item = NSMenuItem(title: "Text Size", action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    private static func command(
        _ title: String,
        key: String,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> NSMenuItem {
        let item = ClosureMenuItem(title: title, action: action)
        item.keyEquivalent = key
        item.keyEquivalentModifierMask = .command
        item.isEnabled = isEnabled
        return item
    }
}
