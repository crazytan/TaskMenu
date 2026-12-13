import AppKit
import ServiceManagement

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let settingsViewController: SettingsViewController
    private var hasCenteredWindow = false

    init(
        appState: AppState,
        launchAtLoginService: any LaunchAtLoginServicing = SystemLaunchAtLoginService()
    ) {
        settingsViewController = SettingsViewController(
            appState: appState,
            launchAtLoginService: launchAtLoginService
        )

        let window = NSWindow(contentViewController: settingsViewController)
        window.title = "Settings"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.contentMinSize = NSSize(
            width: SettingsLayout.windowWidth,
            height: SettingsLayout.minimumWindowHeight
        )
        window.setContentSize(NSSize(
            width: SettingsLayout.windowWidth,
            height: SettingsLayout.windowHeight
        ))
        window.isReleasedWhenClosed = false

        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func showSettings() {
        prepareToShow()
        if !hasCenteredWindow {
            window?.center()
            hasCenteredWindow = true
        }
        showWindow(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    /// Resets the page for a fresh opening (scrolled to the top, account
    /// profile refreshed). `showSettings()` calls it before showing the
    /// window; tests call it directly, without activating the app.
    func prepareToShow() {
        settingsViewController.prepareToShow()
    }
}

@MainActor
private enum SettingsLayout {
    static let windowWidth: CGFloat = 360
    static let windowHeight: CGFloat = 570
    static let minimumWindowHeight: CGFloat = 460
    static let contentInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
    static let contentWidth: CGFloat = windowWidth - contentInsets.left - contentInsets.right
}

@MainActor
private final class SettingsViewController: NSViewController {
    private let appState: AppState
    private let launchAtLoginService: any LaunchAtLoginServicing
    private let observer = TaskMenuAppStateObserver()
    /// The page's scroll view, replaced on every render; read before each
    /// rebuild to carry the scroll position over.
    private weak var scrollView: NSScrollView?

    #if !APP_STORE_BUILD
    private let coffeeURL = URL(string: "https://buymeacoffee.com/crazytan")!
    #endif
    private let discordURL = URL(string: "https://discord.gg/2QaR8xVJJm")!
    private let githubURL = URL(string: "https://github.com/crazytan/TaskMenu")!
    private let supportURL = URL(string: "https://taskmenu.crazytan.dev/support")!
    private let privacyURL = URL(string: "https://taskmenu.crazytan.dev/privacy")!

    init(appState: AppState, launchAtLoginService: any LaunchAtLoginServicing) {
        self.appState = appState
        self.launchAtLoginService = launchAtLoginService
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        view = NSView(frame: NSRect(
            origin: .zero,
            size: NSSize(width: SettingsLayout.windowWidth, height: SettingsLayout.windowHeight)
        ))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        render()
        observeAppState()
        refreshAccountProfile()
    }

    func prepareToShow() {
        // A freshly opened Settings window starts at the top.
        render(preservingScrollPosition: false)
        refreshAccountProfile()
    }

    private func observeAppState() {
        observer.observe { [appState] in
            _ = appState.isSignedIn
            _ = appState.isDemoMode
            _ = appState.googleAccountProfile?.displayEmail
            _ = appState.dueDateNotificationsEnabled
            _ = appState.menuBarCounterMode
            _ = appState.sideBySideListsEnabled
            _ = appState.notesPreviewEnabled
            _ = appState.markdownNotesEnabled
            _ = appState.reduceTransparency
            #if !APP_STORE_BUILD
            _ = appState.automaticUpdateChecksEnabled
            _ = appState.isCheckingForUpdates
            _ = appState.updateCheckErrorMessage
            _ = appState.latestAvailableUpdate
            _ = appState.lastUpdateCheckDate
            #endif
            _ = appState.currentAppVersionDisplay
        } onChange: { [weak self] in
            self?.render()
        }
    }

    private func refreshAccountProfile() {
        Task { [appState] in
            await appState.refreshGoogleAccountProfileIfNeeded()
        }
    }

    /// Rebuilds the whole Settings page. Every change (a switch, a picker, an
    /// update-check result) re-renders, so by default the page keeps the
    /// scroll position it had instead of jumping back to the top.
    private func render(preservingScrollPosition: Bool = true) {
        let previousScrollOffset = preservingScrollPosition
            ? scrollView?.contentView.bounds.origin.y ?? 0
            : 0
        view.subviews.forEach { $0.removeFromSuperview() }

        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        // Flipped so a clip-view origin of 0 is the top of the page and a
        // saved offset means the same thing after the page is rebuilt.
        let documentView = SettingsDocumentView(frame: NSRect(
            origin: .zero,
            size: NSSize(width: SettingsLayout.windowWidth, height: SettingsLayout.windowHeight)
        ))
        documentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = documentView
        self.scrollView = scrollView

        let stack = rootStack()
        documentView.addSubview(stack)

        view.addSubview(scrollView)

        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            documentView.leadingAnchor.constraint(equalTo: scrollView.contentView.leadingAnchor),
            documentView.trailingAnchor.constraint(equalTo: scrollView.contentView.trailingAnchor),
            documentView.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor),
            documentView.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
            documentView.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.contentView.heightAnchor),

            stack.leadingAnchor.constraint(
                equalTo: documentView.leadingAnchor,
                constant: SettingsLayout.contentInsets.left
            ),
            stack.trailingAnchor.constraint(
                equalTo: documentView.trailingAnchor,
                constant: -SettingsLayout.contentInsets.right
            ),
            stack.topAnchor.constraint(
                equalTo: documentView.topAnchor,
                constant: SettingsLayout.contentInsets.top
            ),
            // Let the stack hug its natural height instead of stretching to
            // fill a taller window; the document still grows to contain it.
            stack.bottomAnchor.constraint(
                lessThanOrEqualTo: documentView.bottomAnchor,
                constant: -SettingsLayout.contentInsets.bottom
            )
        ])

        restoreScrollOffset(previousScrollOffset, in: scrollView)
    }

    private func restoreScrollOffset(_ offset: CGFloat, in scrollView: NSScrollView) {
        guard offset > 0 else { return }
        view.layoutSubtreeIfNeeded()
        let documentHeight = scrollView.documentView?.frame.height ?? 0
        let visibleHeight = scrollView.contentView.bounds.height
        let clampedOffset = min(offset, max(0, documentHeight - visibleHeight))
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: clampedOffset))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func rootStack() -> NSStackView {
        let stack = verticalStack(spacing: 18)

        stack.addArrangedSubview(preferencesSection())
        stack.addArrangedSubview(updatesSection())
        stack.addArrangedSubview(accountSection())
        #if !APP_STORE_BUILD
        stack.addArrangedSubview(communitySection())
        #endif
        stack.addArrangedSubview(aboutSection())

        return stack
    }

    private func preferencesSection() -> NSView {
        var rows = [
            switchRow(
                title: "Launch at login",
                isOn: launchAtLoginService.status == .enabled,
                onChange: { [weak self] isOn in
                    self?.setLaunchAtLogin(isOn)
                }
            ),
            switchRow(
                title: "Due date notifications",
                isOn: appState.dueDateNotificationsEnabled,
                onChange: { [appState] isOn in
                    appState.dueDateNotificationsEnabled = isOn
                }
            ),
            popUpRow(
                title: "Show in menu bar",
                options: MenuBarCounterMode.allCases.map(\.title),
                selectedIndex: MenuBarCounterMode.allCases.firstIndex(of: appState.menuBarCounterMode) ?? 0,
                onChange: { [appState] index in
                    guard MenuBarCounterMode.allCases.indices.contains(index) else { return }
                    appState.menuBarCounterMode = MenuBarCounterMode.allCases[index]
                }
            ),
            switchRow(
                title: "Reduce transparency",
                isOn: appState.reduceTransparency,
                onChange: { [appState] isOn in
                    appState.reduceTransparency = isOn
                }
            ),
            switchRow(
                title: "Show notes in the task list",
                isOn: appState.notesPreviewEnabled,
                onChange: { [appState] isOn in
                    appState.notesPreviewEnabled = isOn
                }
            ),
            switchRow(
                title: "Format notes as Markdown",
                isOn: appState.markdownNotesEnabled,
                onChange: { [appState] isOn in
                    appState.markdownNotesEnabled = isOn
                }
            ),
            switchRow(
                title: "Show two lists side by side",
                isOn: appState.sideBySideListsEnabled,
                onChange: { [appState] isOn in
                    appState.sideBySideListsEnabled = isOn
                }
            )
        ]

        // No update loop to toggle in Mac App Store builds.
        #if !APP_STORE_BUILD
        rows.append(
            switchRow(
                title: "Automatically check for updates",
                isOn: appState.automaticUpdateChecksEnabled,
                onChange: { [appState] isOn in
                    appState.automaticUpdateChecksEnabled = isOn
                }
            )
        )
        #endif

        return section("General", views: [groupBox(rows: rows)])
    }

    #if APP_STORE_BUILD
    /// Version only; the Mac App Store handles updates.
    private func updatesSection() -> NSView {
        section("Version", views: [
            groupBox(rows: [
                settingRow(
                    title: "Version \(appState.currentAppVersionDisplay)",
                    subtitle: "Updates are delivered through the Mac App Store.",
                    control: TaskMenuAppKit.spacer()
                )
            ])
        ])
    }
    #else
    private func updatesSection() -> NSView {
        let checkButton = actionButton(
            title: appState.isCheckingForUpdates ? "Checking…" : "Check Now",
            onPress: { [appState] _ in
                Task {
                    await appState.checkForUpdatesManually()
                }
            }
        )
        checkButton.controlSize = .small
        checkButton.isEnabled = !appState.isCheckingForUpdates

        var rows = [
            settingRow(
                title: "Version \(appState.currentAppVersionDisplay)",
                subtitle: updateStatusText,
                subtitleColor: appState.updateCheckErrorMessage == nil ? .secondaryLabelColor : .systemRed,
                control: checkButton
            )
        ]

        if let update = appState.latestAvailableUpdate {
            let downloadButton = actionButton(
                title: "Download",
                symbolName: "arrow.down.circle",
                role: .prominent,
                onPress: { [weak self] _ in
                    self?.openUpdateRelease(update)
                }
            )
            downloadButton.controlSize = .small
            rows.append(settingRow(
                title: "\(update.displayVersion) is available",
                control: downloadButton
            ))
        }

        return section("Updates", views: [groupBox(rows: rows)])
    }
    #endif

    private func accountSection() -> NSView {
        // Demo mode holds no credentials, so there is nothing to revoke.
        let isDemoMode = appState.isDemoMode
        let disconnectButton = actionButton(
            title: isDemoMode ? "Exit Demo" : "Disconnect…",
            role: isDemoMode ? .standard : .destructive,
            onPress: { [weak self] _ in
                guard let self else { return }
                if isDemoMode {
                    self.appState.exitDemoMode()
                } else {
                    self.confirmDisconnect()
                }
            }
        )
        disconnectButton.controlSize = .small
        disconnectButton.isEnabled = appState.isSignedIn

        let title = label(accountTitle)
        title.lineBreakMode = .byTruncatingMiddle

        return section("Account", views: [
            groupBox(rows: [
                settingRow(titleView: title, control: disconnectButton)
            ])
        ])
    }

    // Guideline 3.1.1: donations must use In-App Purchase, so Mac App Store
    // builds drop this section.
    #if !APP_STORE_BUILD
    private func communitySection() -> NSView {
        let coffeeButton = actionButton(
            title: "Buy Me a Coffee",
            symbolName: "heart.fill",
            role: .prominent,
            onPress: { [coffeeURL] _ in
                NSWorkspace.shared.open(coffeeURL)
            }
        )

        return section("Support TaskMenu", views: [
            label(
                "TaskMenu is free and developed by one person. Tips keep it going.",
                font: .callout,
                color: .secondaryLabelColor,
                lines: 0
            ),
            centered(coffeeButton)
        ])
    }
    #endif

    private func aboutSection() -> NSView {
        let links = horizontalStack(spacing: 16)
        links.addArrangedSubview(linkButton(title: "GitHub", url: githubURL))
        links.addArrangedSubview(linkButton(title: "Discord", url: discordURL))
        links.addArrangedSubview(linkButton(title: "Support", url: supportURL))
        links.addArrangedSubview(linkButton(title: "Privacy", url: privacyURL))
        return section("About", views: [links])
    }

    private var accountTitle: String {
        if appState.isDemoMode { return "Demo mode — sample data" }
        guard appState.isSignedIn else { return "Not signed in" }
        return appState.googleAccountProfile?.displayEmail ?? "Google Account"
    }

    #if !APP_STORE_BUILD
    private var updateStatusText: String {
        if appState.isCheckingForUpdates {
            return "Checking for updates…"
        }

        if let errorMessage = appState.updateCheckErrorMessage {
            return "Update check failed: \(errorMessage)"
        }

        if let update = appState.latestAvailableUpdate {
            return "\(update.displayVersion) is available."
        }

        if let lastUpdateCheckDate = appState.lastUpdateCheckDate {
            return "Up to date · checked \(relativeDateString(for: lastUpdateCheckDate))"
        }

        return "Not checked yet"
    }
    #endif

    private func confirmDisconnect() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Disconnect Google Account?"
        alert.informativeText = "TaskMenu will clear its stored Google credentials and remove local task data from this Mac."
        if appState.requiresSignOutConfirmation {
            // Unsynced offline edits are part of that local data: say so.
            let content = PendingEditPresentation.signOutConfirmation(
                unsyncedChangeCount: appState.unsyncedChangeCount,
                action: "Disconnect"
            )
            alert.messageText = content.messageText
            alert.informativeText = content.informativeText + " " + alert.informativeText
        }
        alert.addButton(withTitle: "Disconnect")
        alert.addButton(withTitle: "Cancel")

        let disconnect: () -> Void = { [appState] in
            Task {
                await appState.disconnectGoogleAccount()
            }
        }

        if let window = view.window {
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn {
                    disconnect()
                }
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            disconnect()
        }
    }

    #if !APP_STORE_BUILD
    private func openUpdateRelease(_ release: AppUpdateRelease) {
        appState.markUpdateAlertShown(for: release)
        NSWorkspace.shared.open(release.releaseURL)
    }
    #endif

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try launchAtLoginService.register()
            } else {
                try launchAtLoginService.unregister()
            }

            // register() can return without throwing while the login item is
            // held at .requiresApproval; without a nudge the toggle silently
            // snaps back on the next render.
            if SettingsLaunchAtLogin.needsApprovalNotice(
                enabling: enabled,
                status: launchAtLoginService.status
            ) {
                presentLaunchAtLoginNotice(
                    style: .informational,
                    title: "Approval Needed for Launch at Login",
                    message: "macOS needs your approval before TaskMenu can launch at login. "
                        + "Approve TaskMenu under Login Items in System Settings."
                )
            }
        } catch {
            // macOS can reject the request (e.g. the login item was disabled
            // in System Settings); retrying from here fails identically, so
            // point the user at Login Items settings.
            presentLaunchAtLoginNotice(
                style: .warning,
                title: enabled
                    ? "Couldn't Enable Launch at Login"
                    : "Couldn't Disable Launch at Login",
                message: "\(error.localizedDescription)\n\n"
                    + "You can manage TaskMenu under Login Items in System Settings."
            )
        }

        // The toggle re-renders from the service's actual status.
        render()
    }

    private func presentLaunchAtLoginNotice(
        style: NSAlert.Style,
        title: String,
        message: String
    ) {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Open Login Items Settings")

        let openLoginItems: () -> Void = { [launchAtLoginService] in
            launchAtLoginService.openSystemSettingsLoginItems()
        }

        if let window = view.window {
            alert.beginSheetModal(for: window) { response in
                if response == .alertSecondButtonReturn {
                    openLoginItems()
                }
            }
        } else if alert.runModal() == .alertSecondButtonReturn {
            openLoginItems()
        }
    }

    private func relativeDateString(for date: Date) -> String {
        guard abs(date.timeIntervalSinceNow) >= 60 else { return "just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    private func section(_ title: String, views: [NSView]) -> NSView {
        let stack = verticalStack(spacing: 8)
        let titleLabel = label(title, font: .sectionTitle, color: .secondaryLabelColor)
        stack.addArrangedSubview(titleLabel)

        for view in views {
            if view is NSTextField {
                constrainToContentWidth(view)
            }
            stack.addArrangedSubview(view)
        }

        constrainToContentWidth(stack)
        return stack
    }

    /// A rounded inset box holding setting rows separated by hairlines,
    /// matching the meta group styling in the task detail screen.
    private func groupBox(rows: [NSView]) -> NSView {
        let box = SettingsGroupBoxView()
        let stack = verticalStack(spacing: 0)
        stack.alignment = .width
        for (index, row) in rows.enumerated() {
            if index > 0 {
                stack.addArrangedSubview(TaskMenuAppKit.separator())
            }
            stack.addArrangedSubview(row)
        }
        box.addSubview(stack)
        TaskMenuAppKit.pin(stack, to: box)
        constrainToContentWidth(box)
        return box
    }

    private func settingRow(
        title: String,
        subtitle: String? = nil,
        subtitleColor: NSColor = .secondaryLabelColor,
        control: NSView
    ) -> NSView {
        settingRow(titleView: label(title), subtitle: subtitle, subtitleColor: subtitleColor, control: control)
    }

    private func settingRow(
        titleView: NSTextField,
        subtitle: String? = nil,
        subtitleColor: NSColor = .secondaryLabelColor,
        control: NSView
    ) -> NSView {
        let titles = verticalStack(spacing: 2)
        titleView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titles.addArrangedSubview(titleView)
        if let subtitle {
            let subtitleLabel = label(subtitle, font: .callout, color: subtitleColor, lines: 0)
            subtitleLabel.preferredMaxLayoutWidth = SettingsLayout.contentWidth - 120
            titles.addArrangedSubview(subtitleLabel)
        }

        let row = horizontalStack(spacing: 8)
        row.addArrangedSubview(titles)
        row.addArrangedSubview(TaskMenuAppKit.spacer())
        row.addArrangedSubview(control)

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)
        TaskMenuAppKit.pin(
            row,
            to: container,
            insets: NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        )
        container.heightAnchor.constraint(greaterThanOrEqualToConstant: 38).isActive = true
        return container
    }

    private func switchRow(
        title: String,
        isOn: Bool,
        onChange: @escaping (Bool) -> Void
    ) -> NSView {
        let toggle = SettingsSwitch(onChange: onChange)
        toggle.controlSize = .small
        toggle.state = isOn ? .on : .off
        toggle.setAccessibilityLabel(title)
        return settingRow(title: title, control: toggle)
    }

    private func popUpRow(
        title: String,
        options: [String],
        selectedIndex: Int,
        onChange: @escaping (Int) -> Void
    ) -> NSView {
        let popUp = SettingsPopUpButton(options: options, selectedIndex: selectedIndex, onChange: onChange)
        popUp.controlSize = .small
        popUp.font = .callout
        popUp.setAccessibilityLabel(title)
        return settingRow(title: title, control: popUp)
    }

    private func linkButton(title: String, url: URL) -> NSButton {
        let button = SettingsButton(title: title) { _ in
            NSWorkspace.shared.open(url)
        }
        button.isBordered = false
        button.attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .foregroundColor: NSColor.linkColor,
                .font: NSFont.callout
            ]
        )
        return button
    }

    private func actionButton(
        title: String,
        symbolName: String? = nil,
        image: NSImage? = nil,
        role: SettingsButtonRole = .standard,
        onPress: @escaping (SettingsButton) -> Void
    ) -> SettingsButton {
        let button = SettingsButton(title: title, onPress: onPress)
        button.bezelStyle = .rounded
        button.controlSize = .regular
        button.imagePosition = .imageLeading

        if let symbolName {
            button.image = TaskMenuAppKit.symbol(symbolName, pointSize: 12)
        } else if let image {
            let buttonImage = image.copy() as? NSImage ?? image
            // Single-color asset icons follow the title color as templates.
            buttonImage.isTemplate = true
            buttonImage.size = NSSize(width: 14, height: 14)
            button.image = buttonImage
        }

        switch role {
        case .standard:
            break
        case .prominent:
            button.bezelColor = .controlAccentColor
            // bezelColor does not recolor the title or template image; do both.
            button.attributedTitle = NSAttributedString(
                string: title,
                attributes: [.foregroundColor: NSColor.white]
            )
            if let symbolName {
                button.image = TaskMenuAppKit.symbol(symbolName, pointSize: 12)?
                    .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [.white]))
            }
        case .destructive:
            button.hasDestructiveAction = true
            button.attributedTitle = NSAttributedString(
                string: title,
                attributes: [.foregroundColor: NSColor.systemRed]
            )
        }

        return button
    }

    private func centered(_ view: NSView) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            view.topAnchor.constraint(equalTo: container.topAnchor),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        constrainToContentWidth(container)
        return container
    }

    private func label(
        _ text: String,
        font: NSFont = .body,
        color: NSColor = .labelColor,
        lines: Int = 1
    ) -> NSTextField {
        let label = TaskMenuAppKit.label(text, font: font, color: color, lines: lines)
        label.preferredMaxLayoutWidth = SettingsLayout.contentWidth
        return label
    }

    private func verticalStack(spacing: CGFloat) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    private func horizontalStack(spacing: CGFloat) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    private func constrainToContentWidth(_ view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: SettingsLayout.contentWidth).isActive = true
    }
}

/// Pure decision logic for the "Launch at login" toggle, kept off the view
/// controller so unit tests can pin it without presenting alerts.
enum SettingsLaunchAtLogin {
    /// `SMAppService.register()` can return without throwing while the login
    /// item stays at `.requiresApproval` ("registered, but the user needs to
    /// take action in System Settings"). Surface a notice in that case so the
    /// toggle snapping back is explained.
    static func needsApprovalNotice(enabling: Bool, status: SMAppService.Status) -> Bool {
        enabling && status == .requiresApproval
    }
}

@MainActor
private enum SettingsButtonRole {
    case standard
    case prominent
    case destructive
}

/// Rounded inset background for a group of setting rows; reapplies its
/// layer colors on appearance changes so light/dark switches stay correct.
@MainActor
private final class SettingsGroupBoxView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        applyBackgroundColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBackgroundColors()
    }

    private func applyBackgroundColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.65).cgColor
            layer?.backgroundColor = NSColor.textBackgroundColor.withAlphaComponent(0.42).cgColor
        }
    }
}

@MainActor
private final class SettingsSwitch: NSSwitch {
    private let onChange: (Bool) -> Void

    init(onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)
        target = self
        action = #selector(changed)
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func changed() {
        onChange(state == .on)
    }
}

@MainActor
private final class SettingsPopUpButton: NSPopUpButton {
    private let onChange: (Int) -> Void

    init(options: [String], selectedIndex: Int, onChange: @escaping (Int) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero, pullsDown: false)
        addItems(withTitles: options)
        if itemArray.indices.contains(selectedIndex) {
            selectItem(at: selectedIndex)
        }
        target = self
        action = #selector(changed)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func changed() {
        onChange(indexOfSelectedItem)
    }
}

@MainActor
private final class SettingsButton: NSButton {
    private let onPress: (SettingsButton) -> Void

    init(
        title: String,
        onPress: @escaping (SettingsButton) -> Void
    ) {
        self.onPress = onPress
        super.init(frame: .zero)
        self.title = title
        target = self
        action = #selector(press)
        translatesAutoresizingMaskIntoConstraints = false
        setButtonType(.momentaryPushIn)
        isBordered = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func press() {
        onPress(self)
    }
}

@MainActor
private extension NSFont {
    static var body: NSFont {
        NSFont.systemFont(ofSize: NSFont.systemFontSize)
    }

    static var mediumBody: NSFont {
        NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
    }

    static var callout: NSFont {
        NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
    }

    static var sectionTitle: NSFont {
        NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
    }
}

/// Top-down coordinates for the Settings page, so scroll offsets count from
/// the top.
private final class SettingsDocumentView: NSView {
    override var isFlipped: Bool { true }
}
