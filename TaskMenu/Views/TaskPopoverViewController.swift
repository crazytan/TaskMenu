import AppKit

@MainActor
final class TaskPopoverViewController: NSViewController {
    private enum Mode: Equatable {
        case initialLoading
        case signedOut
        case disconnecting
        /// `isDemo` and `isSideBySide` are part of the mode so toggling either
        /// re-renders (the banner, or the number of panes and the width).
        case signedIn(isDemo: Bool, isSideBySide: Bool)
    }

    private let appState: AppState
    private let onRequestClose: () -> Void
    private let onContentSizeChanged: (NSSize) -> Void
    private let clearsWindowBackground: Bool
    private let backgroundView = AlertHostView()
    private let opaqueBackgroundView = NSBox()
    private let rootStack = NSStackView()
    private var widthConstraint: NSLayoutConstraint?
    private var currentMode: Mode?
    /// The second list while the popover shows one: it comes back as it was,
    /// with what is typed in it.
    private var hiddenSecondList: TaskListAppKitViewController?
    private var signedInContentHeightConstraint: NSLayoutConstraint?
    private var errorSeparator: NSView?
    private var errorStrip: NSView?
    private var syncSeparator: NSView?
    private var syncStrip: NSView?
    private var isReviewingConflicts = false
    private var isOnScreen = false
    /// What the question about another account's edits was asked for.
    private var otherAccountQuestion: (alertID: AlertService.ID, edits: OtherAccountEdits)?
    /// The settings sync's question on screen, if any.
    private var settingsSyncAlert: (alertID: AlertService.ID, alert: InAppAlert)?
    /// Asks what to do with one conflict: true for Keep Mine (or Try Again),
    /// false for Keep Google's (or Discard), nil for Later. Tests answer
    /// here, because an `NSAlert` would wait for a click.
    var askAboutConflict: @MainActor (PendingEditPresentation.ConflictAlert) -> Bool? =
        TaskPopoverViewController.runConflictAlert
    private var signInButton: NSButton?
    private var signInErrorLabel: NSTextField?
    private let appStateObserver = TaskMenuAppStateObserver()
    private var resizeHandles: [PopoverResizeHandle] = []
    /// While an edge is dragged: how it began, and the size so far.
    private var resizeStart: PopoverResizing.Start?
    private var resizedSize: NSSize?
    /// The middle of the menu bar icon and the part of its screen a popover
    /// may cover. nil outside the menu bar (`--testing-window`), where the
    /// window's own middle and screen are used.
    var resizeSurroundings: () -> (anchorX: CGFloat, screen: NSRect)? = { nil }
    /// Called with true when an edge drag begins and false when it ends.
    var onResizingChanged: (Bool) -> Void = { _ in }

    init(
        appState: AppState,
        onRequestClose: @escaping () -> Void,
        onContentSizeChanged: @escaping (NSSize) -> Void = { _ in },
        clearsWindowBackground: Bool = true
    ) {
        self.appState = appState
        self.onRequestClose = onRequestClose
        self.onContentSizeChanged = onContentSizeChanged
        self.clearsWindowBackground = clearsWindowBackground
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        backgroundView.material = .popover
        backgroundView.blendingMode = .behindWindow
        backgroundView.state = .active
        backgroundView.translatesAutoresizingMaskIntoConstraints = false
        view = backgroundView

        // A native color keeps light/dark appearance changes automatic. This
        // surface covers the visual effect without rebuilding task editors.
        opaqueBackgroundView.boxType = .custom
        opaqueBackgroundView.borderWidth = 0
        opaqueBackgroundView.titlePosition = .noTitle
        opaqueBackgroundView.cornerRadius = 0
        opaqueBackgroundView.fillColor = .windowBackgroundColor
        opaqueBackgroundView.translatesAutoresizingMaskIntoConstraints = false
        backgroundView.addSubview(opaqueBackgroundView)
        TaskMenuAppKit.pin(opaqueBackgroundView, to: backgroundView)

        rootStack.orientation = .vertical
        rootStack.alignment = .width
        rootStack.spacing = 0
        backgroundView.addSubview(rootStack)
        TaskMenuAppKit.pin(rootStack, to: backgroundView)
        let widthConstraint = backgroundView.widthAnchor.constraint(equalToConstant: TaskMenuMetrics.popoverWidth)
        widthConstraint.isActive = true
        self.widthConstraint = widthConstraint
        addResizeHandles()
    }

    // MARK: - Resizing

    private func addResizeHandles() {
        resizeHandles = PopoverResizeHandle.addAll(to: backgroundView)
        for handle in resizeHandles {
            handle.onBegin = { [weak self] in self?.beginResizing(at: $0) }
            handle.onDrag = { [weak self, edge = handle.edge] in self?.resize(edge, to: $0) }
            handle.onEnd = { [weak self] in self?.endResizing() }
            handle.isPinned = { [weak self, edge = handle.edge] in self?.isPinned(edge) ?? false }
        }
    }

    private func isPinned(_ edge: PopoverResizing.Edge) -> Bool {
        guard let window = view.window, let surroundings = resizeSurroundings() else { return false }
        let frame = window.convertToScreen(view.convert(view.bounds, to: nil))
        return PopoverResizing.isPinned(edge, frame: frame, anchorX: surroundings.anchorX)
    }

    private func beginResizing(at pointer: NSPoint) {
        guard case let .signedIn(_, isSideBySide) = currentMode, let window = view.window else { return }
        var frame = window.convertToScreen(view.convert(view.bounds, to: nil))
        // The demo banner's hairline makes the view a little taller than the
        // size it was given. Starting from that, it would grow with every drag.
        let height = signedInSize(sideBySide: isSideBySide).height
        frame.origin.y = frame.maxY - height
        frame.size.height = height
        let surroundings = resizeSurroundings()
        resizeStart = PopoverResizing.Start(
            frame: frame,
            pointer: pointer,
            anchorX: surroundings?.anchorX ?? frame.midX,
            screen: surroundings?.screen ?? window.screen?.visibleFrame ?? frame
        )
        onResizingChanged(true)
    }

    private func resize(_ edge: PopoverResizing.Edge, to pointer: NSPoint) {
        guard let resizeStart, case let .signedIn(_, isSideBySide) = currentMode else { return }
        resizedSize = PopoverResizing.size(
            dragging: edge,
            from: resizeStart,
            to: pointer,
            minimum: TaskMenuMetrics.minimumPopoverSize(sideBySide: isSideBySide)
        )
        applyContentSize()
    }

    private func endResizing() {
        guard resizeStart != nil else { return }
        if let resizedSize, case let .signedIn(_, isSideBySide) = currentMode {
            appState.setPopoverSize(resizedSize, sideBySide: isSideBySide)
        }
        resizeStart = nil
        resizedSize = nil
        onResizingChanged(false)
    }

    /// Before the popover opens, which may be on another screen than last time.
    func fitToScreen() {
        guard isViewLoaded else { return }
        applyContentSize()
    }

    /// The dragged size, no bigger than the screen; the usual one until then.
    private func signedInSize(sideBySide: Bool) -> NSSize {
        let minimum = TaskMenuMetrics.minimumPopoverSize(sideBySide: sideBySide)
        return PopoverResizing.clamped(
            resizedSize ?? appState.popoverSize(sideBySide: sideBySide) ?? minimum,
            minimum: minimum,
            maximum: resizeSurroundings()?.screen.size
        )
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        renderIfNeeded(force: true)
        observeAppState()
        appState.alerts.onChange = { [weak self] in
            self?.renderAlert()
            // After the answer, or once another question is out of the way.
            Task {
                self?.askAboutOtherAccountEdits()
                self?.askAboutSettingsSync()
            }
        }
        renderAlert()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        isOnScreen = true
        appState.updateSupportCard()
        askAboutOtherAccountEdits()
        askAboutSettingsSync()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if clearsWindowBackground {
            MenuBarWindowChrome.applyLiquidGlassSupport(to: view.window)
        }
    }

    /// A question does not outlive the popover it was asked in; dropping it
    /// opens or deletes nothing.
    override func viewDidDisappear() {
        super.viewDidDisappear()
        isOnScreen = false
        appState.alerts.dismissCurrent()
    }

    /// Unlike the others this question comes back each time the popover opens
    /// until it is answered: a sign-in waits for it.
    private func askAboutOtherAccountEdits() {
        if appState.alerts.current == nil { otherAccountQuestion = nil }
        let edits = appState.otherAccountEdits
        if let asked = otherAccountQuestion, asked.edits != edits {
            otherAccountQuestion = nil
            appState.alerts.dismiss(asked.alertID)
        }
        guard isOnScreen, otherAccountQuestion == nil, let edits else { return }
        let alertID = appState.alerts.present(PendingEditPresentation.otherAccountAlert(for: edits)) { [appState] button in
            appState.resolveOtherAccountEdits(deleting: button.role == .destructive)
        }
        otherAccountQuestion = alertID.map { ($0, edits) }
    }

    /// The settings sync's questions: a new device's, and which of two views
    /// with one name to keep. Closing the popover answers neither.
    private func askAboutSettingsSync() {
        let sync = appState.settingsSync
        let clash = sync.clashToAskAbout
        let offer = SettingsSyncPresentation.offer(in: appState)
        let question = clash.map { SettingsSyncPresentation.question(about: $0, in: appState) }
        let alert = offer?.alert ?? question?.alert
        if let asked = settingsSyncAlert {
            if appState.alerts.current != asked.alert {
                settingsSyncAlert = nil
            } else if asked.alert != alert {
                settingsSyncAlert = nil
                appState.alerts.dismiss(asked.alertID)
            }
        }
        guard isOnScreen, settingsSyncAlert == nil, let alert else { return }
        let alertID = appState.alerts.present(alert) { button in
            if offer != nil {
                sync.answerOffer(syncing: button.role != .cancel)
            } else if let clash, let question {
                if let choice = SettingsSyncViewClash.Choice.allCases.first(where: {
                    question.buttonTitle($0) == button.title
                }) {
                    sync.settle(clash, choice)
                } else {
                    sync.askLater(about: clash)
                }
            }
        }
        settingsSyncAlert = alertID.map { ($0, alert) }
    }

    /// Over everything in the popover, so both panes, the task editor and the
    /// demo banner are blocked until the question is answered.
    private func renderAlert() {
        backgroundView.show(appState.alerts.current) { [appState] button in
            appState.alerts.answer(button)
        }
    }

    private var desiredMode: Mode {
        if appState.isDisconnecting {
            return .disconnecting
        } else if appState.isShowingInitialTaskLoad {
            return .initialLoading
        } else if !appState.isSignedIn {
            return .signedOut
        } else {
            return .signedIn(isDemo: appState.isDemoMode, isSideBySide: appState.sideBySideListsEnabled)
        }
    }

    private func renderIfNeeded(force: Bool = false) {
        opaqueBackgroundView.isHidden = !appState.reduceTransparency
        let mode = desiredMode
        if force || currentMode != mode {
            // What it asked about (a list, a task's link) is going away.
            if currentMode != nil { appState.alerts.dismissCurrent() }
            render(mode)
        } else {
            updateSignedOutState()
            updateErrorStrip()
        }
        applyContentSize()
    }

    private func applyContentSize() {
        guard let currentMode else { return }
        let contentSize = contentSize(for: currentMode)
        signedInContentHeightConstraint?.constant = signedInContentHeight()
        // The popover animates to the new preferred size; the testing window
        // follows through `onContentSizeChanged`.
        widthConstraint?.constant = contentSize.width
        preferredContentSize = contentSize
        onContentSizeChanged(contentSize)
    }

    private func render(_ mode: Mode) {
        // The dragged size belongs to the mode that goes away.
        endResizing()
        let keptLists = listsToKeep(for: mode)
        keptLists.forEach { $0.rememberFocus() }
        currentMode = mode
        if case .signedIn = mode {
            resizeHandles.forEach { $0.isHidden = false }
        } else {
            resizeHandles.forEach { $0.isHidden = true }
        }
        // A list that stays may hold it itself.
        signedInContentHeightConstraint?.isActive = false
        signedInContentHeightConstraint = nil
        hiddenSecondList = nil
        signInButton = nil
        signInErrorLabel = nil
        // The stack is emptied below; forget its strips so `updateErrorStrip`
        // does not ask the stack to remove them a second time, which
        // NSStackView raises on.
        errorStrip = nil
        errorSeparator = nil
        syncStrip = nil
        syncSeparator = nil
        children.forEach { child in
            child.view.removeFromSuperview()
            child.removeFromParent()
        }
        rootStack.arrangedSubviews.forEach { view in
            rootStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        switch mode {
        case .initialLoading:
            rootStack.addArrangedSubview(loadingView("Loading tasks…"))
        case .disconnecting:
            rootStack.addArrangedSubview(loadingView("Disconnecting…"))
        case .signedOut:
            rootStack.addArrangedSubview(signInView())
        case let .signedIn(isDemo, isSideBySide):
            // The banner and the error strip live in the root stack, so they
            // span the full width above and below the pane row.
            if isDemo {
                rootStack.addArrangedSubview(demoBanner())
                rootStack.addArrangedSubview(TaskMenuAppKit.separator())
            }
            let panes = isSideBySide ? [appState.primaryPane, appState.secondaryPane] : [appState.primaryPane]
            let controllers = panes.map { pane in
                keptLists.first { $0.paneID == pane.id } ?? makeListController(for: pane)
            }
            hiddenSecondList = keptLists.first { !controllers.contains($0) }
            controllers.forEach(addChild)
            let paneRow = makePaneRow(controllers.map(\.view))
            rootStack.addArrangedSubview(paneRow)
            // The stack's `.width` alignment gives way to a pane's own fitting
            // width, so the row is held to the popover's.
            paneRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
            let heightConstraint = paneRow.heightAnchor.constraint(equalToConstant: signedInContentHeight())
            heightConstraint.isActive = true
            signedInContentHeightConstraint = heightConstraint
            updateErrorStrip()
        }
    }

    /// Between one list and two, the lists stay as they are, with their open
    /// editor and what is typed in them. Anything else, such as signing out,
    /// makes new ones.
    private func listsToKeep(for mode: Mode) -> [TaskListAppKitViewController] {
        guard case let .signedIn(wasDemo, wasSideBySide) = currentMode,
              case let .signedIn(isDemo, isSideBySide) = mode,
              wasDemo == isDemo, wasSideBySide != isSideBySide
        else { return [] }
        return children.compactMap { $0 as? TaskListAppKitViewController } + [hiddenSecondList].compactMap { $0 }
    }

    private func makeListController(for pane: TaskListPane) -> TaskListAppKitViewController {
        TaskListAppKitViewController(
            appState: appState,
            pane: pane,
            onOpenSettings: { [weak self] in
                self?.openSettings()
            },
            onOpenSupport: { [weak self] in
                self?.openSupport()
            },
            onRequestClose: { [weak self] in
                self?.onRequestClose()
            }
        )
    }

    /// Opens a task from a clicked reminder: where it is already listed,
    /// otherwise in the first list, switched to the task's list.
    func openTask(_ taskID: String, inList listID: String) async {
        let lists = children.compactMap { $0 as? TaskListAppKitViewController }
        guard let list = lists.first(where: { $0.shows(taskID, inList: listID) }) ?? lists.first else { return }
        if list.openEditor?.taskID == taskID { return }
        guard await list.leaveOpenEditor() else { return }
        if !list.shows(taskID, inList: listID) {
            list.showList(listID)
            if list.shows(taskID, inList: listID) {
                // Known already: opened at once, and refreshed meanwhile.
                Task { await list.refresh() }
            } else {
                await list.refresh()
            }
        }
        list.openTask(withID: taskID)
    }

    /// One pane is used as is. Two panes sit side by side, each with half of
    /// the width, with a full-height hairline between them. Explicit
    /// constraints (not a stack view) keep the row's height constraint and the
    /// divider's stretch unambiguous.
    private func makePaneRow(_ paneViews: [NSView]) -> NSView {
        guard paneViews.count == 2, let leading = paneViews.first, let trailing = paneViews.last else {
            return paneViews.first ?? NSView()
        }
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        // `NSBox.separator` follows appearance changes on its own.
        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false

        for view in [leading, divider, trailing] {
            view.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: container.topAnchor),
                view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
        }
        NSLayoutConstraint.activate([
            leading.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            divider.leadingAnchor.constraint(equalTo: leading.trailingAnchor),
            divider.widthAnchor.constraint(equalToConstant: TaskMenuMetrics.paneDividerWidth),
            trailing.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            trailing.widthAnchor.constraint(equalTo: leading.widthAnchor),
            trailing.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        ])
        return container
    }

    private func loadingView(_ message: String) -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: TaskMenuMetrics.loadingPopoverHeight)
        ])

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])

        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        stack.addArrangedSubview(spinner)
        stack.addArrangedSubview(TaskMenuAppKit.label(
            message,
            font: .systemFont(ofSize: NSFont.systemFontSize),
            color: .secondaryLabelColor
        ))
        return container
    }

    private func signInView() -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: TaskMenuMetrics.signedOutPopoverHeight)
        ])

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 16
        container.addSubview(stack)
        TaskMenuAppKit.pin(
            stack,
            to: container,
            insets: NSEdgeInsets(top: 24, left: 24, bottom: 24, right: 24)
        )

        let icon = NSImageView(image: TaskMenuAppKit.symbol("checklist", pointSize: 40, weight: .thin) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        stack.addArrangedSubview(icon)
        stack.addArrangedSubview(TaskMenuAppKit.label(
            "TaskMenu",
            font: .boldSystemFont(ofSize: 18)
        ))

        let message = TaskMenuAppKit.label(
            "Sign in with Google to access your tasks, or explore the demo with sample data.",
            font: .systemFont(ofSize: NSFont.systemFontSize),
            color: .secondaryLabelColor,
            lines: 3
        )
        message.alignment = .center
        stack.addArrangedSubview(message)

        let signInButton = NSButton(
            title: "Sign in with Google",
            target: self,
            action: #selector(signIn)
        )
        signInButton.bezelStyle = .rounded
        signInButton.controlSize = .large
        stack.addArrangedSubview(signInButton)
        signInButton.widthAnchor.constraint(equalToConstant: 250).isActive = true
        self.signInButton = signInButton

        let demoButton = NSButton(
            title: "Explore the Demo",
            target: self,
            action: #selector(enterDemoMode)
        )
        demoButton.bezelStyle = .rounded
        stack.addArrangedSubview(demoButton)
        demoButton.widthAnchor.constraint(equalToConstant: 250).isActive = true

        let quitButton = NSButton(title: "Quit TaskMenu", target: self, action: #selector(quit))
        quitButton.isBordered = false
        quitButton.controlSize = .small
        stack.addArrangedSubview(quitButton)

        let error = TaskMenuAppKit.label(
            "",
            font: .systemFont(ofSize: NSFont.smallSystemFontSize),
            color: .systemRed,
            lines: 3
        )
        stack.addArrangedSubview(error)
        signInErrorLabel = error

        updateSignedOutState()
        return container
    }

    /// Marks the sample data as such, and keeps a way back to sign-in visible.
    private func demoBanner() -> NSView {
        let banner = NSView()
        banner.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            banner.heightAnchor.constraint(equalToConstant: TaskMenuMetrics.demoBannerHeight)
        ])

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        banner.addSubview(stack)
        TaskMenuAppKit.pin(
            stack,
            to: banner,
            insets: NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 10)
        )

        let icon = NSImageView(image: TaskMenuAppKit.symbol("wand.and.stars", pointSize: 11) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        stack.addArrangedSubview(icon)
        stack.addArrangedSubview(TaskMenuAppKit.label(
            "Demo mode — sample data",
            font: .systemFont(ofSize: NSFont.smallSystemFontSize),
            color: .secondaryLabelColor
        ))
        stack.addArrangedSubview(TaskMenuAppKit.spacer())

        let exitButton = NSButton(title: "Exit Demo", target: self, action: #selector(exitDemoMode))
        exitButton.bezelStyle = .rounded
        exitButton.controlSize = .small
        stack.addArrangedSubview(exitButton)

        return banner
    }

    /// Refreshes the signed-out controls in place. Sign-in progress and
    /// failures happen while the mode stays `.signedOut`, so a full re-render
    /// never runs; the button and error label must update from state directly.
    private func updateSignedOutState() {
        guard currentMode == .signedOut else { return }
        signInButton?.title = appState.isLoading ? "Signing in…" : "Sign in with Google"
        signInButton?.isEnabled = !appState.isLoading
        if let errorMessage = appState.errorMessage {
            signInErrorLabel?.stringValue = errorMessage
            signInErrorLabel?.isHidden = false
        } else {
            signInErrorLabel?.stringValue = ""
            signInErrorLabel?.isHidden = true
        }
    }

    private func updateErrorStrip() {
        guard case .signedIn = currentMode else { return }

        signedInContentHeightConstraint?.constant = signedInContentHeight()

        if let errorStrip {
            rootStack.removeArrangedSubview(errorStrip)
            errorStrip.removeFromSuperview()
            self.errorStrip = nil
        }
        if let errorSeparator {
            rootStack.removeArrangedSubview(errorSeparator)
            errorSeparator.removeFromSuperview()
            self.errorSeparator = nil
        }
        for view in [syncSeparator, syncStrip].compactMap({ $0 }) {
            rootStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        syncSeparator = nil
        syncStrip = nil
        defer { addSyncStripIfNeeded() }

        guard let error = appState.errorMessage else { return }

        let separator = NSBox()
        separator.boxType = .separator
        rootStack.addArrangedSubview(separator)
        errorSeparator = separator

        let strip = NSView()
        strip.translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 4
        strip.addSubview(stack)
        TaskMenuAppKit.pin(
            stack,
            to: strip,
            insets: NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        )

        let icon = NSImageView(image: TaskMenuAppKit.symbol("exclamationmark.triangle.fill", pointSize: 11) ?? NSImage())
        icon.contentTintColor = .systemRed
        stack.addArrangedSubview(icon)
        // Room for both ends of an email after "Sign in again in Settings:".
        let label = TaskMenuAppKit.label(
            error.withEmailsShortened(to: 17),
            font: .systemFont(ofSize: NSFont.smallSystemFontSize),
            color: .systemRed
        )
        label.toolTip = error
        stack.addArrangedSubview(label)
        stack.addArrangedSubview(TaskMenuAppKit.spacer())

        let clearButton = TaskMenuActionButton(
            symbolName: "xmark.circle.fill",
            pointSize: 11,
            accessibilityDescription: "Dismiss error"
        ) { [weak self] in
            self?.appState.errorMessage = nil
        }
        clearButton.contentTintColor = .systemRed
        stack.addArrangedSubview(clearButton)

        rootStack.addArrangedSubview(strip)
        self.errorStrip = strip
    }

    private var syncStripStyle: PendingEditPresentation.StripStyle? {
        guard !appState.isDemoMode else { return nil }
        return PendingEditPresentation.stripStyle(
            progress: appState.pendingEditSyncProgress,
            isOffline: appState.isOffline,
            queuedCount: appState.pendingEditCount,
            conflictCount: appState.pendingEditConflicts.count,
            isSignOutWaiting: appState.pendingSignOut != nil
        )
    }

    /// The offline edit queue's strip, under the error strip: changes waiting
    /// while offline, a determinate bar while they sync, or conflicts to
    /// review.
    private func addSyncStripIfNeeded() {
        guard let style = syncStripStyle, let message = appState.pendingEditStatusMessage else { return }

        let separator = NSBox()
        separator.boxType = .separator
        rootStack.addArrangedSubview(separator)
        syncSeparator = separator

        let strip = NSView()
        strip.translatesAutoresizingMaskIntoConstraints = false
        strip.heightAnchor.constraint(equalToConstant: TaskMenuMetrics.syncStripHeight).isActive = true
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        strip.addSubview(stack)
        TaskMenuAppKit.pin(stack, to: strip, insets: NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 10))

        let symbolName: String
        let tint: NSColor
        switch style {
        case .offline:
            symbolName = "icloud.slash"
            tint = .secondaryLabelColor
        case .waiting:
            symbolName = "icloud.and.arrow.up"
            tint = .secondaryLabelColor
        case .syncing:
            symbolName = "arrow.triangle.2.circlepath"
            tint = .secondaryLabelColor
        case .conflicts:
            symbolName = "exclamationmark.triangle.fill"
            tint = .systemOrange
        }
        let icon = NSImageView(image: TaskMenuAppKit.symbol(symbolName, pointSize: 11) ?? NSImage())
        icon.contentTintColor = tint
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)
        stack.addArrangedSubview(icon)

        let label = TaskMenuAppKit.label(
            message,
            font: .systemFont(ofSize: NSFont.smallSystemFontSize),
            color: style == .conflicts ? .labelColor : .secondaryLabelColor,
            lines: 2
        )
        label.toolTip = message
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stack.addArrangedSubview(label)
        stack.addArrangedSubview(TaskMenuAppKit.spacer())

        var isSyncing = false
        if case let .syncing(fraction) = style {
            isSyncing = true
            let bar = NSProgressIndicator()
            bar.style = .bar
            bar.isIndeterminate = false
            bar.controlSize = .small
            bar.minValue = 0
            bar.maxValue = 1
            bar.doubleValue = fraction
            bar.translatesAutoresizingMaskIntoConstraints = false
            bar.widthAnchor.constraint(equalToConstant: 64).isActive = true
            bar.setAccessibilityLabel("Sync progress")
            stack.addArrangedSubview(bar)
        }
        if let pendingSignOut = appState.pendingSignOut {
            // "Sync and Sign Out" (or "… Disconnect") is waiting on this queue.
            let title = pendingSignOut == .disconnect ? "Cancel Disconnect" : "Cancel Sign Out"
            let cancel = NSButton(title: title, target: self, action: #selector(cancelPendingSignOut))
            cancel.bezelStyle = .rounded
            cancel.controlSize = .small
            cancel.setContentCompressionResistancePriority(.required, for: .horizontal)
            stack.addArrangedSubview(cancel)
        } else if !isSyncing, !appState.pendingEditConflicts.isEmpty {
            let review = NSButton(title: "Review", target: self, action: #selector(reviewConflicts))
            review.bezelStyle = .rounded
            review.controlSize = .small
            review.setContentCompressionResistancePriority(.required, for: .horizontal)
            stack.addArrangedSubview(review)
        }

        rootStack.addArrangedSubview(strip)
        syncStrip = strip
    }

    @objc private func cancelPendingSignOut() {
        appState.cancelPendingSignOut()
    }

    /// Shows the conflicts one alert at a time, oldest first, until the user
    /// picks Later or none are left.
    @objc private func reviewConflicts() {
        guard !isReviewingConflicts else { return }
        isReviewingConflicts = true
        Task { [weak self] in
            await self?.reviewNextConflict()
            self?.isReviewingConflicts = false
        }
    }

    private func reviewNextConflict() async {
        while let conflict = appState.pendingEditConflicts.first {
            let content = PendingEditPresentation.conflictAlert(for: conflict)
            guard let keepingMine = askAboutConflict(content) else { return }
            await appState.resolveConflict(conflict.id, keepingMine: keepingMine)
            // A failed Keep Mine leaves the conflict in place: stop rather
            // than show the same alert again.
            if appState.pendingEditConflicts.first?.id == conflict.id { return }
        }
    }

    private static func runConflictAlert(_ content: PendingEditPresentation.ConflictAlert) -> Bool? {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = content.messageText
        alert.informativeText = content.informativeText
        var choices: [Bool?] = []
        if let keepMine = content.keepMineTitle {
            alert.addButton(withTitle: keepMine)
            choices.append(true)
        }
        alert.addButton(withTitle: content.keepGooglesTitle)
        choices.append(false)
        alert.addButton(withTitle: content.laterTitle)
        choices.append(nil)

        NSApp.activate(ignoringOtherApps: true)
        let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return choices.indices.contains(index) ? choices[index] : nil
    }

    /// The popover's total is the user's, so each strip around the list takes its
    /// space out of the list.
    private func signedInContentHeight() -> CGFloat {
        guard case let .signedIn(_, isSideBySide) = currentMode else { return TaskMenuMetrics.signedInPopoverHeight }
        var height = signedInSize(sideBySide: isSideBySide).height
        if appState.errorMessage != nil {
            height -= TaskMenuMetrics.errorStripHeight
        }
        if syncStripStyle != nil, appState.pendingEditStatusMessage != nil {
            height -= TaskMenuMetrics.syncStripHeight
        }
        if appState.isDemoMode {
            height -= TaskMenuMetrics.demoBannerHeight
        }
        return height
    }

    private func contentSize(for mode: Mode) -> NSSize {
        switch mode {
        case .initialLoading, .disconnecting:
            return NSSize(width: TaskMenuMetrics.popoverWidth, height: TaskMenuMetrics.loadingPopoverHeight)
        case .signedOut:
            return NSSize(width: TaskMenuMetrics.popoverWidth, height: TaskMenuMetrics.signedOutPopoverHeight)
        case let .signedIn(_, isSideBySide):
            return signedInSize(sideBySide: isSideBySide)
        }
    }

    private func openSettings() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.sendAction(#selector(TaskMenuAppDelegate.showSettingsWindow(_:)), to: NSApp.delegate, from: nil)
        onRequestClose()
    }

    private func openSupport() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.sendAction(#selector(TaskMenuAppDelegate.showSupportWindow(_:)), to: NSApp.delegate, from: nil)
        onRequestClose()
    }

    private func observeAppState() {
        appStateObserver.observe { [appState] in
            _ = appState.isShowingInitialTaskLoad
            _ = appState.isSignedIn
            _ = appState.isDisconnecting
            _ = appState.isDemoMode
            _ = appState.sideBySideListsEnabled
            _ = appState.reduceTransparency
            _ = appState.hasCustomPopoverSize
            _ = appState.isLoading
            _ = appState.errorMessage
            _ = appState.pendingEditStatusMessage
            _ = appState.pendingEditSyncProgress
            _ = appState.pendingEditConflicts.count
            _ = appState.pendingSignOut
            _ = appState.otherAccountEdits
            _ = appState.settingsSync.offeredAccountIDs
            _ = appState.settingsSync.clashToAskAbout
        } onChange: { [weak self] in
            self?.renderIfNeeded()
            self?.askAboutOtherAccountEdits()
            self?.askAboutSettingsSync()
        }
    }

    // MARK: - Text Size (⌘+ ⌘− ⌘0)

    @objc func increaseTextSize(_ sender: Any?) {
        guard canChangeTextSize else { return }
        appState.increaseTextSize()
    }

    @objc func decreaseTextSize(_ sender: Any?) {
        guard canChangeTextSize else { return }
        appState.decreaseTextSize()
    }

    @objc func resetTextSize(_ sender: Any?) {
        guard canChangeTextSize else { return }
        appState.resetTextSize()
    }

    /// Only while there are tasks to resize, not on the sign-in screen.
    private var canChangeTextSize: Bool {
        if case .signedIn = currentMode { return true }
        return false
    }

    @objc private func signIn() {
        appState.signIn()
    }

    @objc private func enterDemoMode() {
        appState.enterDemoMode()
    }

    @objc private func exitDemoMode() {
        appState.exitDemoMode()
    }

    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }
}

extension TaskPopoverViewController: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(increaseTextSize(_:)):
            canChangeTextSize && appState.canIncreaseTextSize
        case #selector(decreaseTextSize(_:)):
            canChangeTextSize && appState.canDecreaseTextSize
        case #selector(resetTextSize(_:)):
            canChangeTextSize && !appState.isTextSizeNormal
        default:
            true
        }
    }
}
