import AppKit
import ServiceManagement

/// The tabs of the Settings window, in toolbar order. Add a case here and a
/// controller in `makeViewController` to add a pane.
enum SettingsPane: String, CaseIterable, Sendable {
    case general
    case tasks
    case account
    case sync
    case about

    var title: String {
        switch self {
        case .general: "General"
        case .tasks: "Tasks"
        case .account: "Account"
        case .sync: "Sync"
        case .about: "About"
        }
    }

    var symbolName: String {
        switch self {
        case .general: "gearshape"
        case .tasks: "checklist"
        case .account: "person.crop.circle"
        case .sync: "arrow.triangle.2.circlepath"
        case .about: "info.circle"
        }
    }

    @MainActor
    func makeViewController(
        appState: AppState,
        launchAtLoginService: any LaunchAtLoginServicing
    ) -> SettingsPaneViewController {
        switch self {
        case .general:
            GeneralSettingsViewController(appState: appState, launchAtLoginService: launchAtLoginService)
        case .tasks:
            TasksSettingsViewController(appState: appState)
        case .account:
            AccountSettingsViewController(appState: appState)
        case .sync:
            SyncSettingsViewController(appState: appState)
        case .about:
            AboutSettingsViewController(appState: appState)
        }
    }
}

/// Base for the panes: builds its rows once, then keeps them current. Every
/// row registers a refresh closure that copies state into its control; those
/// closures run inside observation tracking, so whatever state they read is
/// what the pane follows, with no separate list to keep in sync.
@MainActor
class SettingsPaneViewController: NSViewController {
    let appState: AppState
    /// Called when the pane's rows may have changed height.
    var onContentSizeChange: (() -> Void)?
    private let observer = TaskMenuAppStateObserver()
    private var refreshers: [() -> Void] = []
    private var formView: SettingsFormView?

    init(appState: AppState) {
        self.appState = appState
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The pane's sections, top to bottom. Called once.
    func makeSections() -> [NSView] { [] }

    override func loadView() {
        let form = SettingsFormView(sections: makeSections())
        formView = form
        view = form
        observer.observe({ [weak self] in self?.refresh() }, onChange: {})
        view.setFrameSize(form.contentSize)
    }

    var contentSize: NSSize {
        loadViewIfNeeded()
        return formView?.contentSize ?? view.fittingSize
    }

    /// Copies the current state into every row.
    func refresh() {
        refreshers.forEach { $0() }
        onContentSizeChange?()
    }

    func onRefresh(_ refresher: @escaping () -> Void) {
        refreshers.append(refresher)
    }

    // MARK: - Rows

    func switchRow(
        _ title: String,
        detail: String = "",
        isOn: @escaping () -> Bool,
        onChange: @escaping (Bool) -> Void
    ) -> SettingsRowView {
        let toggle = SettingsSwitch(title: title, help: detail, onChange: onChange)
        onRefresh { toggle.state = isOn() ? .on : .off }
        return SettingsRowView(title: title, detail: detail, control: toggle)
    }

    func popUpRow(
        _ title: String,
        detail: String = "",
        options: [String],
        selectedIndex: @escaping () -> Int?,
        onChange: @escaping (Int) -> Void
    ) -> SettingsRowView {
        let popUp = SettingsPopUpButton(title: title, help: detail, options: options, onChange: onChange)
        onRefresh { popUp.selectItem(at: selectedIndex() ?? 0) }
        return SettingsRowView(title: title, detail: detail, control: popUp)
    }

    /// Shows `alert` as a sheet on the Settings window.
    func present(_ alert: NSAlert, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window = view.window {
            alert.beginSheetModal(for: window, completionHandler: completion)
        } else {
            completion(alert.runModal())
        }
    }
}

// MARK: - General

@MainActor
private final class GeneralSettingsViewController: SettingsPaneViewController {
    private let launchAtLoginService: any LaunchAtLoginServicing

    init(appState: AppState, launchAtLoginService: any LaunchAtLoginServicing) {
        self.launchAtLoginService = launchAtLoginService
        super.init(appState: appState)
    }

    override func makeSections() -> [NSView] {
        var sections: [NSView] = [
            SettingsSectionView(rows: [
                switchRow(
                    "Launch at login",
                    isOn: { [launchAtLoginService] in launchAtLoginService.status == .enabled },
                    onChange: { [weak self] in self?.setLaunchAtLogin($0) }
                ),
                popUpRow(
                    "Show in menu bar",
                    detail: "The number of tasks next to the menu bar icon.",
                    options: MenuBarCounterMode.allCases.map(\.title),
                    selectedIndex: { [appState] in
                        MenuBarCounterMode.allCases.firstIndex(of: appState.menuBarCounterMode)
                    },
                    onChange: { [appState] index in
                        guard MenuBarCounterMode.allCases.indices.contains(index) else { return }
                        appState.menuBarCounterMode = MenuBarCounterMode.allCases[index]
                    }
                ),
                switchRow(
                    "Scheduled task notifications",
                    detail: "A reminder at 9 AM on the day a task is scheduled.",
                    isOn: { [appState] in appState.dueDateNotificationsEnabled },
                    onChange: { [appState] in appState.dueDateNotificationsEnabled = $0 }
                ),
                globalShortcutRow(),
                switchRow(
                    "Keep open when opened with the shortcut",
                    detail: "TaskMenu then stays open until you press the shortcut again, or click its icon or the pin.",
                    isOn: { [appState] in appState.shortcutKeepsPopoverOpen },
                    onChange: { [appState] in appState.shortcutKeepsPopoverOpen = $0 }
                )
            ])
        ]
        // Only the direct download updates itself (guideline 2.4.5(vii)).
        #if DIRECT_DOWNLOAD_BUILD
        sections.append(updatesSection())
        #endif
        #if DEBUG
        sections.append(debugSection())
        #endif
        return sections
    }

    #if DEBUG
    /// For trying offline mode on a real account; no released version has it.
    private func debugSection() -> NSView {
        let section = SettingsSectionView(title: "Debug", rows: [
            switchRow(
                "Force Offline",
                detail: "Act as if the network were down. Off again at the next launch.",
                isOn: { [appState] in appState.forcesOffline },
                onChange: { [appState] in appState.forcesOffline = $0 }
            )
        ])
        // The demo never talks to Google.
        onRefresh { [appState] in section.isHidden = appState.isDemoMode }
        return section
    }
    #endif

    private func globalShortcutRow() -> SettingsRowView {
        let title = "Keyboard shortcut"
        let recorder = ShortcutRecorderButton(title: title)
        recorder.onChange = { [appState] in appState.setGlobalShortcut($0) }
        let row = SettingsRowView(title: title, control: recorder)
        let updateDetail = { [appState, weak recorder, weak row] in
            guard let recorder, let row else { return }
            let refusal = recorder.isRecording ? nil : appState.globalShortcutRefusal
            row.isDetailAnError = refusal != nil
            row.detailText = refusal?.message ?? (recorder.isRecording
                ? "Press the new shortcut. Delete removes it, Escape cancels."
                : "Opens and closes TaskMenu from any app.")
            recorder.setAccessibilityHelp(row.detailText)
        }
        recorder.onRecordingChange = { [weak self, appState] isRecording in
            appState.setGlobalShortcutPaused(isRecording)
            updateDetail()
            self?.onContentSizeChange?()
        }
        onRefresh { [appState, weak recorder] in
            recorder?.shortcut = appState.globalShortcut
            _ = appState.globalShortcutRefusal
            updateDetail()
        }
        return row
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try launchAtLoginService.register()
            } else {
                try launchAtLoginService.unregister()
            }

            // register() can return without throwing while the login item is
            // held at .requiresApproval; without a nudge the toggle silently
            // snaps back on the refresh below.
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

        // The switch follows the service's actual status.
        refresh()
    }

    private func presentLaunchAtLoginNotice(style: NSAlert.Style, title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Open Login Items Settings")
        present(alert) { [launchAtLoginService] response in
            if response == .alertSecondButtonReturn {
                launchAtLoginService.openSystemSettingsLoginItems()
            }
        }
    }

    #if DIRECT_DOWNLOAD_BUILD
    /// Sparkle shows the result of a check, and the update itself, in its own
    /// window.
    private func updatesSection() -> NSView {
        let updates = SoftwareUpdateService.shared
        let checkButton = SettingsButton(title: "Check Now") { updates.checkForUpdates() }
        onRefresh { checkButton.isEnabled = updates.canCheckForUpdates }
        return SettingsSectionView(title: "Updates", rows: [
            switchRow(
                "Automatically check for updates",
                isOn: { updates.automaticallyChecksForUpdates },
                onChange: { updates.automaticallyChecksForUpdates = $0 }
            ),
            SettingsRowView(title: "Version \(appState.currentAppVersionDisplay)", control: checkButton)
        ])
    }
    #endif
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

// MARK: - Tasks

@MainActor
private final class TasksSettingsViewController: SettingsPaneViewController {
    override func makeSections() -> [NSView] {
        [
            SettingsSectionView(title: "Appearance", rows: [
                switchRow(
                    "Reduce transparency",
                    detail: "Uses a solid background behind your tasks.",
                    isOn: { [appState] in appState.reduceTransparency },
                    onChange: { [appState] in appState.reduceTransparency = $0 }
                ),
                popUpRow(
                    "Text size",
                    detail: "For tasks and the task editor. Press ⌘+, ⌘− or ⌘0 in the popover to change it there.",
                    options: TaskTextSize.steps.map(TaskTextSize.percentLabel),
                    selectedIndex: { [appState] in TaskTextSize.steps.firstIndex(of: appState.taskTextScale) },
                    onChange: { [appState] index in
                        guard TaskTextSize.steps.indices.contains(index) else { return }
                        appState.setTextSize(TaskTextSize.steps[index])
                    }
                ),
                popoverSizeRow()
            ]),
            SettingsSectionView(title: "Notes", rows: [
                switchRow(
                    "Show notes in the task list",
                    detail: "A task's notes under its title, with more lines in a wide popover.",
                    isOn: { [appState] in appState.notesPreviewEnabled },
                    onChange: { [appState] in appState.notesPreviewEnabled = $0 }
                ),
                switchRow(
                    "Format notes as Markdown",
                    detail: "Shows headings, lists, links and code with formatting.",
                    isOn: { [appState] in appState.markdownNotesEnabled },
                    onChange: { [appState] in appState.markdownNotesEnabled = $0 }
                )
            ])
        ]
    }

    private func popoverSizeRow() -> SettingsRowView {
        let title = "Popover size"
        let detail = "Drag the sides, the bottom or a bottom corner to make it bigger."
        let button = SettingsButton(title: "Reset") { [appState] in appState.resetPopoverSizes() }
        button.setAccessibilityLabel("Reset popover size")
        button.setAccessibilityHelp(detail)
        onRefresh { [appState] in button.isEnabled = appState.hasCustomPopoverSize }
        return SettingsRowView(title: title, detail: detail, control: button)
    }
}

// MARK: - Account

@MainActor
private final class AccountSettingsViewController: SettingsPaneViewController {
    /// Holds the accounts' section, built again when they change.
    private let accountList = NSStackView()
    private var shownAccounts: [SignedInAccount] = []
    /// The icon, color and short name of each account shown.
    private var lookViews: [String: SettingsAccountLookView] = [:]
    private var isShowingBusyAccounts = false

    override func makeSections() -> [NSView] {
        let single = SettingsSectionView(title: "Google Account", rows: [singleAccountRow()])
        accountList.orientation = .vertical
        accountList.spacing = 0
        let more = moreSection()
        onRefresh { [weak self] in
            guard let self else { return }
            single.isHidden = appState.hasSeveralAccounts
            accountList.isHidden = !appState.hasSeveralAccounts
            more.isHidden = !appState.canAddAccount
            refreshAccountList()
        }
        return [single, accountList, more]
    }

    // MARK: One account

    private func singleAccountRow() -> SettingsRowView {
        let button = SettingsButton(title: "") { [weak self] in
            guard let self else { return }
            // Demo mode holds no credentials, so there is nothing to revoke.
            if appState.isDemoMode {
                appState.exitDemoMode()
            } else {
                confirmDisconnect()
            }
        }
        let row = SettingsRowView(
            title: "",
            image: TaskMenuAppKit.symbol("person.crop.circle.fill", pointSize: 28),
            control: button
        )
        onRefresh { [appState] in
            row.titleToolTip = appState.isDemoMode ? nil : appState.googleAccountProfile?.displayEmail
            if appState.isDemoMode {
                row.title = "Demo mode"
                row.detailText = "Sample data. Nothing is saved or sent to Google."
            } else if appState.isSignedIn {
                row.title = appState.googleAccountProfile?.displayEmail ?? "Google Account"
                row.detailText = "Connected to Google Tasks"
            } else {
                row.title = "Not signed in"
                row.detailText = "Click the menu bar icon to sign in with Google."
            }
            button.title = appState.isDemoMode
                ? "Exit Demo"
                : appState.isDisconnecting ? "Disconnecting…" : "Disconnect…"
            button.hasDestructiveAction = !appState.isDemoMode
            button.isHidden = !appState.isSignedIn
            button.isEnabled = !appState.isDisconnecting && !appState.isAddingAccount
        }
        return row
    }

    // MARK: Several accounts

    private var isBusy: Bool { appState.isAddingAccount || appState.isDisconnecting }

    /// The accounts whose rows to show.
    private var accountsToShow: [SignedInAccount] { appState.hasSeveralAccounts ? appState.accounts : [] }

    private func refreshAccountList() {
        guard accountsToShow != shownAccounts || isBusy != isShowingBusyAccounts else { return }
        if isBusy == isShowingBusyAccounts, accountsToShow.map(\.withoutLook) == shownAccounts.map(\.withoutLook) {
            // In place: the color panel stays with its color well, and the
            // keyboard where it is.
            shownAccounts = accountsToShow
            for account in shownAccounts { lookViews[account.id]?.show(account) }
            return
        }
        // New rows would lose a name still being typed.
        saveTypedName()
        let accounts = accountsToShow
        shownAccounts = accounts
        isShowingBusyAccounts = isBusy
        lookViews = [:]
        guard !accounts.isEmpty else {
            accountList.setViews([], in: .top)
            return
        }
        let table = SettingsAccountsListView(
            accounts: accounts,
            makeRow: { [weak self] in self?.accountRow($0) ?? NSView() },
            onMove: { [appState] in appState.moveAccount($0, to: $1) }
        )
        let section = SettingsSectionView(
            title: "Google Accounts",
            content: table,
            footer: "Drag to change the order of the list picker. New tasks in Today, Scheduled and All go to the default account."
        )
        accountList.setViews([section], in: .top)
        section.widthAnchor.constraint(equalTo: accountList.widthAnchor).isActive = true
    }

    /// Ends typing in a short name, which saves it.
    private func saveTypedName() {
        guard lookViews.values.contains(where: \.isEditingName) else { return }
        view.window?.makeFirstResponder(nil)
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        saveTypedName()
    }

    private func accountRow(_ account: SignedInAccount) -> NSView {
        let menu = SettingsActionsMenuButton(
            accessibilityLabel: "Actions for \(account.emailName)",
            actions: accountActions(account)
        )
        menu.isEnabled = !isBusy
        var controls: [NSView] = [menu]
        if account.needsSignIn {
            let signIn = SettingsButton(title: "Sign In Again…") { [appState] in
                Task { await appState.addAccount(signingInAgainTo: account.id) }
            }
            signIn.isEnabled = !isBusy
            controls.insert(signIn, at: 0)
        }
        let look = SettingsAccountLookView(
            account: account,
            onChooseIcon: { [appState] in appState.setAccountIcon($0, for: account.id) },
            onChooseColor: { [appState] in appState.setAccountColor($0, for: account.id) },
            onNameChange: { [appState] in appState.setAccountShortName($0, for: account.id) }
        )
        lookViews[account.id] = look
        let row = SettingsRowView(
            title: account.emailName,
            detail: account.needsSignIn
                ? "Its lists are hidden until you sign in again"
                : account.isDefault ? "Default" : "Connected to Google Tasks",
            image: TaskMenuAppKit.symbol("line.3.horizontal", pointSize: 11),
            control: NSStackView(views: controls),
            accessory: look
        )
        row.titleToolTip = account.email
        row.isDetailAnError = account.needsSignIn
        row.showsSeparator = account.id != shownAccounts.first?.id
        return row
    }

    private func accountActions(_ account: SignedInAccount) -> [SettingsActionsMenuButton.Action?] {
        let index = shownAccounts.firstIndex(of: account) ?? 0
        return [
            .init(title: "Make Default", isEnabled: !account.isDefault) { [appState] in
                appState.setDefaultAccount(account.id)
            },
            .init(title: "Move Up", isEnabled: index > 0) { [appState] in
                appState.moveAccount(account.id, to: index - 1)
            },
            .init(title: "Move Down", isEnabled: index < shownAccounts.count - 1) { [appState] in
                appState.moveAccount(account.id, to: index + 1)
            },
            nil,
            .init(title: "Remove…", isDestructive: true) { [weak self] in
                self?.confirmRemove(account)
            }
        ]
    }

    // MARK: Add and disconnect

    private func moreSection() -> SettingsSectionView {
        let addButton = SettingsButton(title: "") { [appState] in
            Task { await appState.addAccount() }
        }
        let addRow = SettingsRowView(title: "Add another Google account", control: addButton)
        let disconnectButton = SettingsButton(title: "") { [weak self] in self?.confirmDisconnect() }
        disconnectButton.hasDestructiveAction = true
        let disconnectRow = SettingsRowView(title: "Disconnect all accounts", control: disconnectButton)
        onRefresh { [appState] in
            addButton.title = appState.isAddingAccount ? "Waiting for Google…" : "Add Account…"
            addButton.isEnabled = !appState.isAddingAccount && !appState.isDisconnecting
            addRow.detailText = appState.accountErrorMessage ?? "See its lists next to the ones you have."
            addRow.isDetailAnError = appState.accountErrorMessage != nil
            disconnectButton.title = appState.isDisconnecting ? "Disconnecting…" : "Disconnect All…"
            disconnectButton.isEnabled = !appState.isAddingAccount && !appState.isDisconnecting
            disconnectRow.isHidden = !appState.hasSeveralAccounts
        }
        return SettingsSectionView(rows: [addRow, disconnectRow])
    }

    private func confirmRemove(_ account: SignedInAccount) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Remove \(account.emailName)?"
        alert.informativeText = AccountRemovalPresentation.message(
            unsyncedChangeCount: appState.unsyncedChangeCount(forAccount: account.id)
        )
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        present(alert) { [appState] response in
            guard response == .alertFirstButtonReturn else { return }
            Task { await appState.removeAccount(account.id) }
        }
    }

    private func confirmDisconnect() {
        if appState.requiresSignOutConfirmation {
            // Unsynced edits would be lost: offer to sync them first.
            UnsyncedSignOutPrompt.run(appState: appState, disconnecting: true)
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = appState.hasSeveralAccounts
            ? "Disconnect All Google Accounts?"
            : "Disconnect Google Account?"
        alert.informativeText = "TaskMenu will clear its stored Google credentials and remove local task data from this Mac."
        alert.addButton(withTitle: "Disconnect")
        alert.addButton(withTitle: "Cancel")
        present(alert) { [appState] response in
            guard response == .alertFirstButtonReturn else { return }
            Task { await appState.disconnectGoogleAccount() }
        }
    }
}

// MARK: - Sync

/// Taking the settings to other devices.
@MainActor
private final class SyncSettingsViewController: SettingsPaneViewController {
    private let syncStatus = NSStackView()
    /// The titles and colors `syncStatus` was last built from.
    private var shownSyncStatus: [String]?

    /// A switch, the account that holds the list when there are several, how
    /// the sync is going, and deleting the list.
    override func makeSections() -> [NSView] {
        let sync = appState.settingsSync
        let toggle = SettingsSwitch(title: "Sync settings between devices", help: "") { [appState] isOn in
            if isOn, let account = appState.settingsSyncAccounts.first {
                sync.turnOn(accountID: account.id)
            } else {
                sync.turnOff()
            }
        }
        let accountPopUp = SettingsPopUpButton(title: "Keep them in", help: "", options: []) { [appState] index in
            let accounts = appState.settingsSyncAccounts
            guard accounts.indices.contains(index) else { return }
            sync.turnOn(accountID: accounts[index].id)
        }
        let accountRow = SettingsRowView(title: "Keep them in", control: accountPopUp)
        syncStatus.orientation = .vertical
        syncStatus.alignment = .leading
        syncStatus.spacing = 6
        onRefresh { [weak self, appState] in
            let accounts = appState.settingsSyncAccounts
            toggle.state = sync.isOn ? .on : .off
            toggle.isEnabled = sync.isOn || !accounts.isEmpty
            let names = accounts.map(\.emailName)
            if accountPopUp.itemTitles != names {
                accountPopUp.removeAllItems()
                accountPopUp.addItems(withTitles: names)
            }
            accountPopUp.selectItem(at: accounts.firstIndex { $0.id == sync.accountID } ?? -1)
            accountRow.isHidden = !sync.isOn || accounts.count < 2
            self?.showSyncStatus()
        }
        return [SettingsSectionView(title: "Settings Sync", rows: [
            SettingsRowView(title: "Sync settings between devices", control: toggle),
            accountRow,
            SettingsCustomRowView(syncStatus)
        ])]
    }

    private func showSyncStatus() {
        let sync = appState.settingsSync
        let accounts = appState.settingsSyncAccounts
        let needsSignIn = accounts.isEmpty && !sync.isOn
        let lines: [(text: String, color: NSColor)] = [
            (SettingsSyncPresentation.status(of: sync), NSColor.secondaryLabelColor),
            (needsSignIn ? "Sign in with Google to turn this on." : nil, NSColor.secondaryLabelColor),
            (SettingsSyncPresentation.mistakes(of: sync), NSColor.systemRed),
            (SettingsSyncPresentation.clashes(of: sync), NSColor.systemRed)
        ].compactMap { text, color in text.map { ($0, color) } }
        let hasClashes = !sync.viewClashes.isEmpty
        let deletable = accounts.filter { SettingsSyncPresentation.canDeleteList(of: $0.id, in: sync) }

        // Rebuilt only when it says something else, so the keyboard stays
        // where it is.
        let shown = lines.map(\.text) + ["\(hasClashes)", "\(accounts.count > 1)"]
            + deletable.map { "\($0.id) \($0.emailName)" }
        guard shown != shownSyncStatus else { return }
        shownSyncStatus = shown
        syncStatus.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (text, color) in lines {
            let line = SettingsRowView.detailLabel(text)
            line.textColor = color
            line.preferredMaxLayoutWidth = SettingsFormMetrics.groupWidth - 2 * SettingsFormMetrics.rowInset
            syncStatus.addArrangedSubview(line)
        }
        if hasClashes {
            syncStatus.addArrangedSubview(SettingsButton(title: "Choose…") { [weak self] in
                guard let self else { return }
                chooseBetweenViews(appState.settingsSync.viewClashes)
            })
        }
        for account in deletable {
            let name = accounts.count > 1 ? " from \(account.emailName)" : ""
            let button = SettingsButton(title: "Delete Synced Settings\(name)…") { [weak self] in
                self?.confirmDeleteSettingsList(accountID: account.id)
            }
            button.hasDestructiveAction = true
            syncStatus.addArrangedSubview(button)
        }
    }

    /// One question after the other; Later ends them.
    private func chooseBetweenViews(_ clashes: [SettingsSyncViewClash]) {
        guard let clash = clashes.first else { return }
        let question = SettingsSyncPresentation.question(about: clash, in: appState)
        let choices = SettingsSyncViewClash.Choice.allCases
        let alert = NSAlert()
        alert.messageText = question.title
        alert.informativeText = question.message
        for choice in choices { alert.addButton(withTitle: question.buttonTitle(choice)) }
        // Escape is the last one, which changes nothing.
        alert.addButton(withTitle: question.laterTitle).keyEquivalent = "\u{1b}"
        present(alert) { [weak self] response in
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            guard let self, choices.indices.contains(index) else { return }
            appState.settingsSync.settle(clash, choices[index])
            chooseBetweenViews(Array(clashes.dropFirst()))
        }
    }

    private func confirmDeleteSettingsList(accountID: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = SettingsSyncPresentation.deleteQuestion
        alert.informativeText = SettingsSyncPresentation.deleteExplanation
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        present(alert) { [appState] response in
            guard response == .alertFirstButtonReturn else { return }
            Task { await appState.settingsSync.deleteList(accountID: accountID) }
        }
    }
}

// MARK: - About

@MainActor
private final class AboutSettingsViewController: SettingsPaneViewController {
    private let discordURL = URL(string: "https://discord.gg/2QaR8xVJJm")!
    private let githubURL = URL(string: "https://github.com/crazytan/TaskMenu")!

    override func makeSections() -> [NSView] {
        [
            identityView(),
            SettingsSectionView(rows: [
                SettingsRowView(
                    title: "Support TaskMenu",
                    detail: "TaskMenu is free and open source, built with help from its contributors. Tips help keep it going.",
                    control: SettingsButton(title: "Leave a Tip…") {
                        NSApp.sendAction(
                            #selector(TaskMenuAppDelegate.showSupportWindow(_:)),
                            to: NSApp.delegate,
                            from: nil
                        )
                    }
                )
            ])
        ]
    }

    private func identityView() -> NSView {
        let icon = NSImageView(image: NSApplication.shared.applicationIconImage)
        icon.setAccessibilityElement(false)
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 72),
            icon.heightAnchor.constraint(equalToConstant: 72)
        ])
        let name = TaskMenuAppKit.label("TaskMenu", font: .systemFont(ofSize: 20, weight: .semibold))
        // Selectable, so the version can be pasted into a bug report.
        let version = TaskMenuAppKit.label(
            "Version \(appState.currentAppVersionDisplay)",
            color: .secondaryLabelColor
        )
        version.isSelectable = true

        let stack = NSStackView(views: [icon, name, version])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 4
        stack.setCustomSpacing(8, after: icon)
        #if APP_STORE_BUILD
        let updates = SettingsRowView.detailLabel("Updates are delivered through the Mac App Store.")
        stack.addArrangedSubview(updates)
        #endif

        let links = NSStackView(views: [
            SettingsButton(link: "Support", symbolName: "questionmark.circle", url: Constants.supportURL),
            SettingsButton(link: "Discord", symbolName: "bubble.left.and.bubble.right", url: discordURL),
            SettingsButton(link: "GitHub", symbolName: "chevron.left.forwardslash.chevron.right", url: githubURL),
            SettingsButton(link: "Privacy", symbolName: "hand.raised", url: Constants.privacyURL)
        ])
        links.spacing = 20
        if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(16, after: last) }
        stack.addArrangedSubview(links)
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }
}
