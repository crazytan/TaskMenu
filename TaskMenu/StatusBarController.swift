import AppKit

@MainActor
final class StatusBarController: NSObject {
    private let statusItem: NSStatusItem
    /// The border macOS keeps around a popover's content. With less room than
    /// this, it takes the popover off its icon.
    private static let popoverMargin: CGFloat = 13
    private static let popoverArrowHeight: CGFloat = 14
    private let popover: NSPopover
    private var taskViewController: TaskPopoverViewController?
    private let contextMenu = NSMenu()
    private let menuPresentationRefreshTrigger: MenuPresentationRefreshTrigger
    private let appState: AppState
    private let appStateObserver = TaskMenuAppStateObserver()
    private let pinObserver = TaskMenuAppStateObserver()
    /// Lives for the process, like the controller itself; a `deinit` that
    /// removes it would need main-actor access the compiler will not grant.
    private var dayChangeObserver: (any NSObjectProtocol)?
    /// They live as long as the one above.
    private var windowInUseObservers: [any NSObjectProtocol] = []
    private var windowClickMonitor: Any?
    /// TaskMenu's window that was opened or clicked last.
    private weak var windowInUse: NSWindow?
    /// The window drawn over the pinned popover, and the level it goes back to.
    private var raisedWindow: (window: NSWindow, level: NSWindow.Level)?
    private var outsideClickMonitors: [Any] = []
    /// While this controller closes the popover itself, which nothing refuses.
    private var isClosingPopover = false
    /// From the start of the closing animation to its end; the popover still
    /// counts as shown.
    private var isPopoverClosing = false
    /// When the popover last began to close, in system uptime.
    private var closingBegan: TimeInterval = -.infinity
    /// Whether it closed with the pointer in the menu bar, and not for a click
    /// on the icon already handled: most likely for a press on the icon, whose
    /// click is still to come. The icon can belong to another process, so our
    /// own monitors may take that press for one outside.
    private var closedFromMenuBar = false
    private var isClosingForIconClick = false
    /// When the icon was last pressed, in system uptime.
    private var iconPressBegan: TimeInterval = -.infinity
    /// The icon was clicked while the popover was closing: it opens again
    /// once it has closed.
    private var reopensWhenClosed = false
    /// The app in front when the shortcut opened the popover. It gets the
    /// keyboard back once the popover has closed.
    private var appToReturnTo: NSRunningApplication?
    private var appInFrontObserver: (any NSObjectProtocol)?
    /// The shortcut is making TaskMenu the active app, not the user by going
    /// to one of its windows.
    private var isActivatingForShortcut = false
    /// The popover is closing for a click in another app.
    private var closesForAnotherApp = false
    /// Holds the popover while the icon can't be seen: macOS closes a popover
    /// at once in a hidden menu bar, and puts it in a corner for an icon left
    /// out of a full one.
    private var iconStandIn: NSWindow?
    /// When a press last landed just outside an edge, in system uptime.
    private var lastEdgeMiss: TimeInterval = -.infinity

    init(appState: AppState) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        popover = NSPopover()
        menuPresentationRefreshTrigger = MenuPresentationRefreshTrigger(appState: appState)
        self.appState = appState
        super.init()

        configureStatusItem()
        configurePopover(appState: appState)
        configureContextMenu()
        updateStatusItemTitle()
        observeAppState()
        observeDayChanges()
        observeWindowInUse()
        observeAppInFront()
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }

        let image = NSImage(named: "MenuBarIcon")
            ?? NSImage(systemSymbolName: "checklist", accessibilityDescription: "TaskMenu")
        image?.isTemplate = true

        button.image = image
        button.imageHugsTitle = true
        button.toolTip = "TaskMenu"
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])

        // Where the click only arrives as the button is let go, whether the
        // popover was open is a matter of when it was pressed. For the
        // process's life.
        _ = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, event.window === self.statusItem.button?.window else { return }
                self.iconPressBegan = event.timestamp
            }
            return event
        }
    }

    /// Re-renders the pending count whenever the state it depends on changes.
    /// The count itself is kept fresh by `AppState` (background sweep and
    /// periodic loop); this only draws it.
    private func observeAppState() {
        appStateObserver.observe { [appState] in
            _ = appState.menuBarPendingCount
        } onChange: { [weak self] in
            self?.updateStatusItemTitle()
        }
    }

    /// A "Scheduled today" count rolls over at midnight without waiting for the
    /// next periodic tick.
    private func observeDayChanges() {
        dayChangeObserver = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.updateStatusItemTitle()
                // Today and the overdue tasks are others now.
                self?.appState.rebuildViews()
            }
        }
    }

    /// A pinned popover stays open while the user goes to other apps: the last
    /// one gets the keyboard back, not the one the shortcut was pressed in.
    private func observeAppInFront() {
        appInFrontObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isPinned, self.popover.isShown, !self.isPopoverClosing,
                      let app = NSWorkspace.shared.frontmostApplication,
                      app != .current, app.activationPolicy == .regular
                else { return }
                self.appToReturnTo = app
            }
        }
    }

    /// Clicks count too: once the popover has been opened over another app,
    /// AppKit has it and Settings both as key windows, and tells nobody when
    /// Settings is clicked.
    private func observeWindowInUse() {
        windowInUseObservers = [
            NSWindow.didBecomeKeyNotification,
            NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
        ].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let window = notification.object as? NSWindow
                let entersTaskMenu = notification.name == NSApplication.didBecomeActiveNotification
                MainActor.assumeIsolated {
                    if entersTaskMenu { self?.noteReturnToTaskMenu() }
                    self?.noteWindowInUse(window)
                }
            }
        }
        windowClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                if PopoverPinning.isWindowOfItsOwn(event.window) { self?.forgetAppInFront() }
                self?.noteWindowInUse(event.window)
            }
            return event
        }
    }

    /// The user came back to TaskMenu while the popover was open. If it was to
    /// Settings, as from Mission Control, closing the popover must not bring
    /// the other app in front of it.
    private func noteReturnToTaskMenu() {
        let isForShortcut = isActivatingForShortcut
        isActivatingForShortcut = false
        guard !isForShortcut, popover.isShown else { return }
        // Once AppKit has chosen the window that gets the keyboard.
        Task { @MainActor in
            if PopoverPinning.isWindowOfItsOwn(NSApp.keyWindow) { forgetAppInFront() }
        }
    }

    private func noteWindowInUse(_ window: NSWindow?) {
        if let window, window !== statusItem.button?.window { windowInUse = window }
        // Once the click or the switch to or from another app is done.
        Task { @MainActor in
            raiseWindowInUseOverPinnedPopover()
        }
    }

    /// The popover is above every other window, which only matters once it is
    /// pinned: Settings, or a question TaskMenu asks, would open under it. The
    /// one in use joins the popover's level, and goes back when another window
    /// or app is used.
    private func raiseWindowInUseOverPinnedPopover() {
        let window = PopoverPinning.windowToRaise(
            windowInUse: NSApp.isActive && windowInUse?.isVisible == true ? windowInUse : nil,
            popoverWindow: isPinned && popover.isShown ? popover.contentViewController?.view.window : nil
        )
        guard window !== raisedWindow?.window else { return }
        if let raisedWindow {
            raisedWindow.window.level = raisedWindow.level
        }
        raisedWindow = nil
        guard let window, let popoverWindow = popover.contentViewController?.view.window,
              window.level < popoverWindow.level
        else { return }
        raisedWindow = (window, window.level)
        window.level = popoverWindow.level
        window.orderFront(nil)
    }

    private func updateStatusItemTitle() {
        guard let button = statusItem.button else { return }
        let title = MenuBarCounterPresentation.title(forPendingCount: appState.menuBarPendingCount)
        MenuBarCounterPresentation.apply(title: title, to: button)
        statusItem.length = MenuBarCounterPresentation.statusItemLength(forTitle: title)
    }

    private func configurePopover(appState: AppState) {
        popover.behavior = PopoverPinning.behavior(isPinned: isPinned)
        // Also while it is open: unpinned, the next click elsewhere closes it.
        pinObserver.observe {
            _ = PopoverPinning.isPinned(appState)
        } onChange: { [weak self, popover] in
            popover.behavior = PopoverPinning.behavior(isPinned: PopoverPinning.isPinned(appState))
            self?.raiseWindowInUseOverPinnedPopover()
        }
        popover.delegate = self
        let controller = TaskPopoverViewController(
            appState: appState,
            onRequestClose: { [weak self] in
                self?.closePopoverUnlessPinned()
            }
        )
        controller.resizeSurroundings = { [weak self] in self?.popoverSurroundings() }
        // Animated, the popover would trail behind the pointer.
        controller.onResizingChanged = { [popover] isResizing in popover.animates = !isResizing }
        taskViewController = controller
        popover.contentViewController = controller
    }

    /// The middle of the icon, and the room for the popover's content on its
    /// screen: less the popover's arrow and border.
    private func popoverSurroundings() -> (anchorX: CGFloat, screen: NSRect)? {
        let standIn = iconStandIn.flatMap { $0.isVisible ? $0 : nil }
        guard let window = standIn ?? statusItem.button?.window, let screen = window.screen else { return nil }
        var room = screen.visibleFrame.insetBy(dx: Self.popoverMargin, dy: 0)
        room.origin.y += Self.popoverMargin
        room.size.height -= Self.popoverMargin + Self.popoverArrowHeight
        return (window.frame.midX, room)
    }

    private func configureContextMenu() {
        contextMenu.autoenablesItems = false

        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(openSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        contextMenu.addItem(settingsItem)

        contextMenu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit TaskMenu",
            action: #selector(quit),
            keyEquivalent: "q"
        )
        quitItem.target = self
        contextMenu.addItem(quitItem)
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if StatusItemClickRouting.shouldShowContextMenu(
            eventType: event?.type,
            modifierFlags: event?.modifierFlags ?? []
        ) {
            showContextMenu(from: sender)
        } else {
            togglePopover(from: sender)
        }
    }

    private func togglePopover(from button: NSStatusBarButton) {
        let closedByThisClick = PopoverPresentationDecision.clickClosedIt(
            closingBegan: closingBegan,
            closedFromMenuBar: closedFromMenuBar,
            pressBegan: iconPressBegan,
            now: ProcessInfo.processInfo.systemUptime
        )
        closedFromMenuBar = false
        iconPressBegan = -.infinity
        togglePopover(from: button, closedByThisClick: closedByThisClick)
    }

    /// The global shortcut: the same as a click on the icon, from any app. If
    /// Settings says so, the popover it opens stays open as if pinned.
    func togglePopoverFromAnyApp() {
        guard let button = statusItem.button else { return }
        if !popover.isShown || isPopoverClosing || isPopoverOnAnotherDesktop {
            // While another app is active, its windows keep the keyboard.
            rememberAppInFront()
            isActivatingForShortcut = !NSApp.isActive
            NSApp.activate(ignoringOtherApps: true)
        }
        let click = togglePopover(from: button, closedByThisClick: false)
        appState.isPopoverHeldOpen = appState.shortcutKeepsPopoverOpen && click.opensPopover
            && (popover.isShown || reopensWhenClosed)
    }

    @discardableResult
    private func togglePopover(
        from button: NSStatusBarButton, closedByThisClick: Bool
    ) -> PopoverPresentationDecision.IconClick {
        let click = PopoverPresentationDecision.iconClick(
            isShown: popover.isShown,
            isClosing: isPopoverClosing,
            reopensWhenClosed: reopensWhenClosed,
            closedByThisClick: closedByThisClick,
            isOnAnotherDesktop: isPopoverOnAnotherDesktop
        )
        switch click {
        case .open: presentPopover(from: button)
        case .bringHere: bringPopoverHere(from: button)
        case .close:
            isClosingForIconClick = true
            closePopover()
        case .reopenOnceClosed: reopenOnceClosed()
        case .stayClosed: reopensWhenClosed = false
        }
        return click
    }

    private func rememberAppInFront() {
        let app = NSWorkspace.shared.frontmostApplication
        // Ours while the popover is still closing: keep the one remembered.
        if app != .current { appToReturnTo = app }
    }

    /// Another window of TaskMenu takes over from the popover.
    func forgetAppInFront() {
        appToReturnTo = nil
    }

    /// The app clicked in takes over a moment after the click, and with Reduce
    /// Motion the popover has closed before that. Some clicks, such as one on
    /// another menu bar icon, may bring no app forward, so the keyboard still
    /// has to go back.
    private func returnToAppInFrontUnlessClickedAppTakesOver() {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, !self.popover.isShown else { return }
            self.returnToAppInFront()
        }
    }

    /// Unless the user has gone to another app meanwhile.
    private func returnToAppInFront() {
        defer { appToReturnTo = nil }
        guard let appToReturnTo, NSApp.isActive, !appToReturnTo.isTerminated else { return }
        NSApp.yieldActivation(to: appToReturnTo)
        appToReturnTo.activate(from: .current)
    }

    /// On any screen: each has its own copy of the icon.
    private var isPointerInMenuBar: Bool {
        let pointer = NSEvent.mouseLocation
        guard let barHeight = statusItem.button?.window?.frame.height,
              let screen = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) })
        else { return false }
        return pointer.y >= screen.frame.maxY - barHeight
    }

    /// A popover stays on the desktop, or beside the full-screen app, where it
    /// was opened.
    private var isPopoverOnAnotherDesktop: Bool {
        popover.isShown && taskViewController?.view.window?.isOnActiveSpace == false
    }

    /// Closes the popover where nobody sees it and opens it on this desktop.
    private func bringPopoverHere(from button: NSStatusBarButton) {
        isClosingForIconClick = true
        // It isn't done yet: that app gets the keyboard back after the next
        // closing.
        let app = appToReturnTo
        let isHeldOpen = appState.isPopoverHeldOpen
        forgetAppInFront()
        closePopover()
        appToReturnTo = app
        appState.isPopoverHeldOpen = isHeldOpen
        if popover.isShown {
            reopenOnceClosed()
        } else {
            presentPopover(from: button)
        }
    }

    private func reopenOnceClosed() {
        reopensWhenClosed = true
        setStatusItemHighlighted(true)
    }

    private func presentPopover(from button: NSStatusBarButton) {
        isClosingForIconClick = false
        reopensWhenClosed = false
        let anchor = standInForHiddenIcon(button) ?? button
        taskViewController?.fitToScreen()
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        setStatusItemHighlighted(true)
        startOutsideClickMonitoring()
    }

    /// An empty window where the icon would be; nil while the icon is visible.
    private func standInForHiddenIcon(_ button: NSStatusBarButton) -> NSView? {
        guard let iconWindow = button.window, let screen = iconWindow.screen ?? NSScreen.main ?? NSScreen.screens.first,
              let frame = PopoverPlacement.standInFrame(
                iconFrame: iconWindow.frame,
                isIconOnAScreen: iconWindow.screen != nil,
                isIconVisible: iconWindow.occlusionState.contains(.visible),
                screenFrame: screen.frame,
                visibleFrame: screen.visibleFrame,
                popoverWidth: max(popover.contentSize.width, TaskMenuMetrics.popoverWidth) + 2 * Self.popoverMargin
              )
        else {
            iconStandIn?.orderOut(nil)
            return nil
        }
        let window = iconStandIn ?? makeIconStandIn()
        iconStandIn = window
        window.level = iconWindow.level
        window.setFrame(frame, display: true)
        window.orderFrontRegardless()
        return window.contentView
    }

    private func makeIconStandIn() -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isExcludedFromWindowsMenu = true
        window.setAccessibilityElement(false)
        // Another app may be in full screen.
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return window
    }

    /// Idempotent: presents the popover if it is not already visible. Used by
    /// widget deep-link routing (see `TaskWidgetDeepLinkRouter`), where a
    /// second link arriving while the popover is already open must not
    /// toggle it closed. Reuses `presentPopover(from:)` — the same outside-
    /// click monitoring, highlighting, and `NSPopoverDelegate` behavior as a
    /// normal status-item click. The idempotency guard itself is
    /// `PopoverPresentationDecision.shouldPresent`, a pure predicate kept
    /// separate so it is unit-testable without a live status item.
    func showPopover() {
        if isPopoverClosing {
            reopenOnceClosed()
            return
        }
        guard let button = statusItem.button else { return }
        if isPopoverOnAnotherDesktop {
            bringPopoverHere(from: button)
            return
        }
        guard PopoverPresentationDecision.shouldPresent(isPopoverAlreadyShown: popover.isShown) else { return }
        presentPopover(from: button)
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        closePopoverUnlessPinned()

        statusItem.menu = contextMenu
        button.performClick(nil)
        statusItem.menu = nil
    }

    private func startOutsideClickMonitoring() {
        stopOutsideClickMonitoring()

        let eventMask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]

        if let localMonitor = NSEvent.addLocalMonitorForEvents(matching: eventMask, handler: { [weak self] event in
            MainActor.assumeIsolated {
                self?.closePopoverIfClickIsOutside(eventWindow: event.window)
            }
            return event
        }) {
            outsideClickMonitors.append(localMonitor)
        }

        if let globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: eventMask, handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard PopoverClickHandling.isInAnotherApp(windowNumber: event.windowNumber) else { return }
                // A right-click or Control-click.
                let opensMenu = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
                self?.closePopoverIfClickIsOutside(eventWindow: nil, opensMenu: opensMenu)
            }
        }) {
            outsideClickMonitors.append(globalMonitor)
        }
    }

    private func stopOutsideClickMonitoring() {
        for monitor in outsideClickMonitors {
            NSEvent.removeMonitor(monitor)
        }
        outsideClickMonitors = []
    }

    /// `eventWindow` is nil for a click in another app (the global monitor).
    private func closePopoverIfClickIsOutside(eventWindow: NSWindow?, opensMenu: Bool = false) {
        guard !isPinned else { return }
        if let content = popoverContentFrame, PopoverClickHandling.justMissesAnEdge(NSEvent.mouseLocation, of: content) {
            lastEdgeMiss = ProcessInfo.processInfo.systemUptime
            return
        }
        guard PopoverClickHandling.shouldClosePopover(
            eventWindow: eventWindow,
            popoverWindow: popover.contentViewController?.view.window,
            statusItemWindow: statusItem.button?.window
        ) else {
            return
        }

        if opensMenu {
            // Giving the keyboard back would close the menu.
            forgetAppInFront()
        } else if eventWindow == nil {
            closesForAnotherApp = true
        } else {
            // Another window of TaskMenu, such as Settings.
            forgetAppInFront()
        }
        closePopoverFromOutsideClick()
    }

    private func closePopoverFromOutsideClick() {
        guard popover.isShown else {
            stopOutsideClickMonitoring()
            setStatusItemHighlighted(false)
            return
        }

        closePopover()
    }

    /// The popover's content, in screen coordinates.
    private var popoverContentFrame: NSRect? {
        guard let view = popover.contentViewController?.view, let window = view.window else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }

    /// Asked every minute: whether the lists on screen are due for a check.
    func isShownRefreshDue() -> Bool {
        shownRefreshPacing.isDue(
            isShown: popover.isShown && !Self.isScreenOff,
            isLeftOpen: isPinned && !NSApp.isActive,
            now: Date()
        )
    }

    private var shownRefreshPacing = ShownRefreshPacing()

    /// The display sleeps, or the screen is locked.
    private static var isScreenOff: Bool {
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return true }
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    var isPopoverShown: Bool { popover.isShown }

    private var isPinned: Bool { PopoverPinning.isPinned(appState) }

    /// Opening Settings, Escape and the icon's right-click menu leave a pinned
    /// popover open. Clicking the icon closes it, pinned or not.
    private func closePopoverUnlessPinned() {
        guard !isPinned else { return }
        closePopover()
    }

    /// So that a window that opens and a pinned popover don't cover each
    /// other, where the screen has room for both.
    func moveOutFromUnderPinnedPopover(_ window: NSWindow) {
        guard isPinned, popover.isShown, let content = popoverContentFrame,
              let screen = window.screen, screen == popover.contentViewController?.view.window?.screen
        else { return }
        window.setFrameOrigin(PopoverPinning.origin(of: window.frame, beside: content, in: screen.visibleFrame))
    }

    private func closePopover() {
        reopensWhenClosed = false
        isClosingPopover = true
        popover.performClose(nil)
        isClosingPopover = false
        stopOutsideClickMonitoring()
        setStatusItemHighlighted(false)
    }

    private func setStatusItemHighlighted(_ isHighlighted: Bool) {
        StatusItemHighlighting.apply(isHighlighted, to: statusItem.button)
    }

    @objc private func openSettings() {
        closePopoverUnlessPinned()
        NSApp.activate(ignoringOtherApps: true)
        NSApp.sendAction(#selector(TaskMenuAppDelegate.showSettingsWindow(_:)), to: NSApp.delegate, from: nil)
    }

    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }
}

extension StatusBarController: DeepLinkPopoverPresenting {}

extension StatusBarController: ReminderTaskPresenting {
    func presentForReminder() { showPopover() }

    func openTask(_ taskID: String, inList listID: String) async {
        await taskViewController?.openTask(taskID, inList: listID)
    }
}

extension StatusBarController: NSPopoverDelegate {
    /// A `.transient` popover also closes on its own, right after the press
    /// the monitors saw. One that just missed an edge leaves it open.
    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        PopoverPinning.shouldClose(
            isPinned: isPinned,
            isClosingItself: isClosingPopover,
            justMissedAnEdge: ProcessInfo.processInfo.systemUptime - lastEdgeMiss <= 0.5
        )
    }

    func popoverDidShow(_ notification: Notification) {
        setStatusItemHighlighted(true)
        menuPresentationRefreshTrigger.menuDidOpen()
    }

    func popoverWillClose(_ notification: Notification) {
        isPopoverClosing = true
        // Only for this opening. The shortcut sets it again if it reopens it.
        appState.isPopoverHeldOpen = false
        closingBegan = ProcessInfo.processInfo.systemUptime
        closedFromMenuBar = !isClosingForIconClick && isPointerInMenuBar
        isClosingForIconClick = false
    }

    func popoverDidClose(_ notification: Notification) {
        isPopoverClosing = false
        raiseWindowInUseOverPinnedPopover()
        iconStandIn?.orderOut(nil)
        stopOutsideClickMonitoring()
        setStatusItemHighlighted(false)
        let closedForAnotherApp = closesForAnotherApp
        closesForAnotherApp = false
        guard reopensWhenClosed else {
            appState.isPopoverHeldOpen = false
            if closedForAnotherApp {
                returnToAppInFrontUnlessClickedAppTakesOver()
            } else {
                returnToAppInFront()
            }
            return
        }
        // Once AppKit is done closing.
        RunLoop.main.perform { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.reopensWhenClosed, let button = self.statusItem.button else { return }
                self.presentPopover(from: button)
            }
        }
    }
}

@MainActor
final class MenuPresentationRefreshTrigger {
    private let refresh: @MainActor () async -> Void

    init(appState: AppState) {
        refresh = { [appState] in
            await appState.refreshForMenuPresentation()
        }
    }

    init(refresh: @escaping @MainActor () async -> Void) {
        self.refresh = refresh
    }

    @discardableResult
    func menuDidOpen() -> Task<Void, Never> {
        Task { @MainActor in
            await refresh()
        }
    }
}

/// The idempotency guard behind `StatusBarController.showPopover()`, pulled
/// out as a pure predicate for the same reason as `StatusItemClickRouting`/
/// `PopoverClickHandling` below: it is unit-testable without a live
/// `NSStatusItem`/`NSPopover`.
enum PopoverPresentationDecision {
    /// Whether calling `showPopover()` should actually present the popover.
    /// A popover already shown must never be toggled closed by a second call
    /// — that is what makes `showPopover()` idempotent rather than a toggle.
    static func shouldPresent(isPopoverAlreadyShown: Bool) -> Bool {
        !isPopoverAlreadyShown
    }

    enum IconClick: Equatable {
        case open, close, bringHere, reopenOnceClosed, stayClosed

        /// Whether the popover is open here afterwards.
        var opensPopover: Bool {
            switch self {
            case .open, .bringHere, .reopenOnceClosed: true
            case .close, .stayClosed: false
            }
        }
    }

    /// Whether the popover closed for the very press this click belongs to,
    /// before the click itself. The click comes when the button is let go,
    /// or, on recent systems, at once with a press stamped a few hundredths
    /// of a second later than the closing: there, only a closing with the
    /// pointer in the menu bar tells.
    static func clickClosedIt(
        closingBegan: TimeInterval, closedFromMenuBar: Bool, pressBegan: TimeInterval, now: TimeInterval
    ) -> Bool {
        if pressBegan > -.infinity, closingBegan > pressBegan { return true }
        return closedFromMenuBar && now - closingBegan < 0.3
    }

    /// What a click on the icon does. The popover closes with an animation,
    /// and counts as shown until that ends: a click meanwhile reopens it, and
    /// one more takes that back. `closedByThisClick` is when the popover
    /// closed by itself as the button went down, which is all the click is
    /// for, however long the button is held. One open on another desktop
    /// comes to this one.
    static func iconClick(
        isShown: Bool,
        isClosing: Bool,
        reopensWhenClosed: Bool,
        closedByThisClick: Bool,
        isOnAnotherDesktop: Bool
    ) -> IconClick {
        if closedByThisClick { return .stayClosed }
        if isClosing { return reopensWhenClosed ? .stayClosed : .reopenOnceClosed }
        guard isShown else { return .open }
        return isOnAnotherDesktop ? .bringHere : .close
    }
}

/// How often the lists on screen are checked. Every minute, but a pinned
/// popover can stay open all day: once TaskMenu hasn't been the active app for
/// a few minutes, every five.
struct ShownRefreshPacing {
    private static let settlingTime: TimeInterval = 3 * 60
    /// A little under five minutes, as the minutes are not exact.
    private static let slowInterval: TimeInterval = 5 * 60 - 20

    private var leftOpenSince: Date?
    private var lastCheck: Date?

    mutating func isDue(isShown: Bool, isLeftOpen: Bool, now: Date) -> Bool {
        leftOpenSince = isLeftOpen ? leftOpenSince ?? now : nil
        guard isShown else { return false }
        if let leftOpenSince, let lastCheck,
           now.timeIntervalSince(leftOpenSince) >= Self.settlingTime,
           (0..<Self.slowInterval).contains(now.timeIntervalSince(lastCheck)) {
            return false
        }
        lastCheck = now
        return true
    }
}

/// What the pin in the popover's header changes.
enum PopoverPinning {
    /// The sign-in screen has no pin to turn off, so it ignores a remembered
    /// one. The demo counts as signed in.
    @MainActor
    static func isPinned(_ appState: AppState) -> Bool {
        appState.popoverStaysOpen && appState.isSignedIn
    }

    /// Settings, Support or a question, and not the popover, one of its menus
    /// or the icon: those have no title bar.
    @MainActor
    static func isWindowOfItsOwn(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        return (window.sheetParent ?? window).styleMask.contains(.titled)
    }

    /// macOS closes a transient popover on the next click elsewhere. A pinned
    /// one only closes when TaskMenu says so.
    static func behavior(isPinned: Bool) -> NSPopover.Behavior {
        isPinned ? .applicationDefined : .transient
    }

    /// Whether a closing goes ahead. `isClosingItself` is for one TaskMenu
    /// asked for, such as a click on the icon, which nothing refuses.
    static func shouldClose(isPinned: Bool, isClosingItself: Bool, justMissedAnEdge: Bool) -> Bool {
        isClosingItself || (!isPinned && !justMissedAnEdge)
    }

    /// The window to draw over the popover, whose window is nil unless it is
    /// pinned and open: the one in use, or the one its sheet is on, unless
    /// that is the popover or something it shows.
    @MainActor
    static func windowToRaise(windowInUse: NSWindow?, popoverWindow: NSWindow?) -> NSWindow? {
        guard let popoverWindow, let windowInUse else { return nil }
        let window = windowInUse.sheetParent ?? windowInUse
        guard window !== popoverWindow, window.parent !== popoverWindow else { return nil }
        return window
    }

    /// Where `window` goes so that `popover` does not cover it: where it is if
    /// they don't touch, else to the side with more room, and never off
    /// `screen`. All in screen coordinates.
    static func origin(of window: NSRect, beside popover: NSRect, in screen: NSRect) -> NSPoint {
        guard window.intersects(popover) else { return window.origin }
        let gap: CGFloat = 12
        let isMoreRoomOnTheLeft = popover.minX - screen.minX >= screen.maxX - popover.maxX
        let x = isMoreRoomOnTheLeft
            ? max(popover.minX - gap - window.width, screen.minX)
            : min(popover.maxX + gap, screen.maxX - window.width)
        return NSPoint(x: x, y: window.minY)
    }
}

/// Where the popover goes while its icon can't be seen.
enum PopoverPlacement {
    /// The frame to open the popover from instead of the icon, in screen
    /// coordinates; nil while the icon is visible. In a hidden menu bar the
    /// icon keeps its place. An icon left out of a full menu bar has none, so
    /// the popover goes to the right end, where menu bar icons are.
    /// `popoverWidth` includes the popover's border.
    static func standInFrame(
        iconFrame: NSRect,
        isIconOnAScreen: Bool,
        isIconVisible: Bool,
        screenFrame: NSRect,
        visibleFrame: NSRect,
        popoverWidth: CGFloat
    ) -> NSRect? {
        if isIconOnAScreen { return isIconVisible ? nil : iconFrame }
        return NSRect(
            x: max(visibleFrame.maxX - popoverWidth / 2, visibleFrame.midX) - iconFrame.width / 2,
            y: min(visibleFrame.maxY, screenFrame.maxY - iconFrame.height),
            width: iconFrame.width,
            height: iconFrame.height
        )
    }
}

enum StatusItemClickRouting {
    /// Right-clicks and Control+left-clicks (the standard secondary-click
    /// equivalent) open the context menu; plain left-clicks toggle the popover.
    static func shouldShowContextMenu(
        eventType: NSEvent.EventType?,
        modifierFlags: NSEvent.ModifierFlags
    ) -> Bool {
        if eventType == .rightMouseUp { return true }
        return eventType == .leftMouseUp && modifierFlags.contains(.control)
    }
}

enum PopoverClickHandling {
    /// How far outside an edge a press still counts as meant for that edge.
    static let edgeMargin: CGFloat = 4

    /// Whether `pointer` is just outside a side or the bottom of `content`,
    /// where someone reaching for the edge to drag it may press. Both are in
    /// screen coordinates.
    static func justMissesAnEdge(_ pointer: NSPoint, of content: NSRect) -> Bool {
        let reach = NSRect(
            x: content.minX - edgeMargin,
            y: content.minY - edgeMargin,
            width: content.width + 2 * edgeMargin,
            height: content.height + edgeMargin
        )
        return NSMouseInRect(pointer, reach, false) && !NSMouseInRect(pointer, content, false)
    }

    /// Whether a click the global monitor reports really is in another app.
    /// Once TaskMenu has given the keyboard back to the app in front, macOS
    /// reports clicks in our own windows there too, after the local monitor
    /// has already judged them.
    @MainActor
    static func isInAnotherApp(windowNumber: Int) -> Bool {
        NSApp.window(withWindowNumber: windowNumber) == nil
    }

    static func shouldClosePopover(
        eventWindow: NSWindow?,
        popoverWindow: NSWindow?,
        statusItemWindow: NSWindow?
    ) -> Bool {
        guard let eventWindow else { return true }
        if let popoverWindow, eventWindow === popoverWindow { return false }
        if let statusItemWindow, eventWindow === statusItemWindow { return false }
        return true
    }
}

@MainActor
enum StatusItemHighlighting {
    static func apply(_ isHighlighted: Bool, to button: NSButton?) {
        button?.highlight(isHighlighted)
    }
}

/// Renders the pending count next to the status item icon: title + image
/// when there is something to show, icon only otherwise. No animation —
/// nothing here should move, with or without Reduce Motion.
@MainActor
enum MenuBarCounterPresentation {
    /// nil when nothing should be shown (count <= 0).
    static func title(forPendingCount count: Int) -> String? {
        count > 0 ? String(count) : nil
    }

    static func apply(title: String?, to button: NSButton) {
        if let title {
            button.title = title
            button.imagePosition = .imageLeading
        } else {
            button.title = ""
            button.imagePosition = .imageOnly
        }
    }

    static func statusItemLength(forTitle title: String?) -> CGFloat {
        title == nil ? NSStatusItem.squareLength : NSStatusItem.variableLength
    }
}
