import AppKit

/// The Settings window: a toolbar tab per `SettingsPane`, as in Apple's own
/// apps. It is as tall as the selected pane, is titled after it, cannot be
/// resized or minimized, and reopens on the pane that was last shown.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let appState: AppState
    private let tabViewController: SettingsTabViewController
    private var hasCenteredWindow = false

    init(
        appState: AppState,
        launchAtLoginService: any LaunchAtLoginServicing = SystemLaunchAtLoginService()
    ) {
        self.appState = appState
        tabViewController = SettingsTabViewController(
            appState: appState,
            launchAtLoginService: launchAtLoginService
        )

        let window = NSWindow(contentViewController: tabViewController)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.autorecalculatesKeyViewLoop = true

        super.init(window: window)
        window.delegate = self
        tabViewController.fitWindow(animated: false)
        refreshAccountProfile()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var selectedPane: SettingsPane { tabViewController.selectedPane }

    func select(_ pane: SettingsPane) {
        tabViewController.select(pane)
    }

    func showSettings() {
        prepareToShow()
        showWindow(nil)
        if !hasCenteredWindow {
            // After the first showing: the toolbar tabs, installed as the
            // window appears, are part of its height.
            tabViewController.fitWindow(animated: false)
            window?.center()
            hasCenteredWindow = true
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    /// Brings the rows and the account profile up to date for a fresh opening.
    /// `showSettings()` calls it before showing the window; tests call it
    /// directly, without activating the app.
    func prepareToShow() {
        tabViewController.refreshSelectedPane()
        refreshAccountProfile()
    }

    /// ⌘W. The File menu's Close item finds this only while Settings is key,
    /// so the shortcut leaves the popover alone.
    @objc func closeSettingsWindow(_ sender: Any?) {
        window?.performClose(sender)
    }

    /// Launch at login can change in System Settings, which nothing observes,
    /// so read it again when the user comes back.
    func windowDidBecomeKey(_ notification: Notification) {
        tabViewController.refreshSelectedPane()
    }

    private func refreshAccountProfile() {
        Task { [appState] in
            await appState.refreshGoogleAccountProfileIfNeeded()
        }
    }
}

@MainActor
private final class SettingsTabViewController: NSTabViewController {
    private let panes: [SettingsPaneViewController]

    init(appState: AppState, launchAtLoginService: any LaunchAtLoginServicing) {
        panes = SettingsPane.allCases.map {
            $0.makeViewController(appState: appState, launchAtLoginService: launchAtLoginService)
        }
        super.init(nibName: nil, bundle: nil)
        tabStyle = .toolbar
        transitionOptions = []
        for (pane, controller) in zip(SettingsPane.allCases, panes) {
            // The tab view controller titles the window from this.
            controller.title = pane.title
            let item = NSTabViewItem(viewController: controller)
            item.identifier = pane.rawValue
            item.label = pane.title
            item.image = NSImage(systemSymbolName: pane.symbolName, accessibilityDescription: nil)
            addTabViewItem(item)
            controller.onContentSizeChange = { [weak self, weak controller] in
                guard let self, let controller, controller === selectedController else { return }
                fitWindow(animated: true)
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var selectedController: SettingsPaneViewController? {
        panes.indices.contains(selectedTabViewItemIndex) ? panes[selectedTabViewItemIndex] : nil
    }

    var selectedPane: SettingsPane {
        let index = selectedTabViewItemIndex
        return SettingsPane.allCases.indices.contains(index) ? SettingsPane.allCases[index] : .general
    }

    func select(_ pane: SettingsPane) {
        selectedTabViewItemIndex = SettingsPane.allCases.firstIndex(of: pane) ?? 0
    }

    func refreshSelectedPane() {
        selectedController?.refresh()
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        refreshSelectedPane()
        fitWindow(animated: true)
    }

    /// Sizes the window to the selected pane's rows, keeping the title bar
    /// where it is.
    func fitWindow(animated: Bool) {
        guard isViewLoaded, let window = view.window, let selectedController else { return }
        let size = window.frameRect(forContentRect: NSRect(origin: .zero, size: selectedController.contentSize)).size
        var frame = window.frame
        guard frame.size != size else { return }
        frame.origin.y += frame.height - size.height
        frame.size = size
        let animates = animated && window.isVisible
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        window.setFrame(frame, display: true, animate: animates)
    }
}
