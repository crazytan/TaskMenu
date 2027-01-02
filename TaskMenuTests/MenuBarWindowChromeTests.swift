import AppKit
import XCTest
@testable import TaskMenu

@MainActor
final class MenuBarWindowChromeTests: XCTestCase {
    func testReduceTransparencySettingPersistsAndUpdatesPopoverInPlace() async throws {
        let suiteName = "dev.crazytan.TaskMenu.tests.transparency.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        func makeState() -> AppState {
            AppState(
                authService: GoogleAuthService(keychain: InMemoryKeychainService()),
                userDefaults: defaults,
                dueDateNotificationService: TestDueDateNotificationService()
            )
        }
        let state = makeState()
        XCTAssertFalse(state.reduceTransparency)
        let popover = TaskPopoverViewController(appState: state, onRequestClose: {})
        let surface = try XCTUnwrap(popover.view.subviews.compactMap { $0 as? NSBox }.first)
        let signInButton = try XCTUnwrap(findButton(withTitle: "Sign in with Google", in: popover.view))
        XCTAssertTrue(surface.isHidden)

        let settings = SettingsWindowController(appState: state)
        defer { settings.window?.close() }
        settings.select(.tasks)
        let settingsView = try XCTUnwrap(settings.window?.contentViewController?.view)
        let toggle = try XCTUnwrap(transparencySwitch(in: settingsView))
        XCTAssertEqual(toggle.state, .off)
        toggle.state = .on
        XCTAssertTrue(toggle.sendAction(toggle.action, to: toggle.target))
        await drainMainActorTasks()

        XCTAssertTrue(state.reduceTransparency)
        XCTAssertTrue(makeState().reduceTransparency)
        XCTAssertFalse(surface.isHidden)
        XCTAssertEqual(surface.fillColor, .windowBackgroundColor)
        XCTAssertTrue(findButton(withTitle: "Sign in with Google", in: popover.view) === signInButton)

        state.reduceTransparency = false
        await drainMainActorTasks()
        XCTAssertTrue(surface.isHidden)
        XCTAssertFalse(makeState().reduceTransparency)
        XCTAssertEqual(try XCTUnwrap(transparencySwitch(in: settingsView)).state, .off)
    }

    private func transparencySwitch(in view: NSView) -> NSSwitch? {
        if let toggle = view as? NSSwitch, toggle.accessibilityLabel() == "Reduce transparency" {
            return toggle
        }
        for subview in view.subviews {
            if let found = transparencySwitch(in: subview) { return found }
        }
        return nil
    }

    func testLiquidGlassAvailabilityMatchesPlatformAvailability() {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            XCTAssertTrue(MenuBarWindowChrome.supportsLiquidGlass)
        } else {
            XCTAssertFalse(MenuBarWindowChrome.supportsLiquidGlass)
        }
        #else
        XCTAssertFalse(MenuBarWindowChrome.supportsLiquidGlass)
        #endif
    }

    func testApplyingLiquidGlassSupportClearsSupportedWindowBackground() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 480),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = true
        window.backgroundColor = .windowBackgroundColor

        MenuBarWindowChrome.applyLiquidGlassSupport(to: window)

        if MenuBarWindowChrome.supportsLiquidGlass {
            XCTAssertFalse(window.isOpaque)
            XCTAssertEqual(window.backgroundColor, .clear)
        } else {
            XCTAssertTrue(window.isOpaque)
            XCTAssertEqual(window.backgroundColor, .windowBackgroundColor)
        }
    }

    func testTestingWindowKeepsAnOpaqueTitleBarAndThePopoverContentSize() throws {
        let appState = TaskMenuAppDelegate.makeTestingWindowAppState(arguments: ["TaskMenu", "--signed-out"])
        let controller = TestingWindowController(appState: appState)
        let window = try XCTUnwrap(controller.window)
        // Closing the window would quit the test host.
        window.delegate = nil
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        window.contentViewController?.viewDidAppear()

        XCTAssertTrue(window.styleMask.contains(.titled))
        XCTAssertTrue(window.isMovable)
        XCTAssertTrue(window.isOpaque)
        XCTAssertNotEqual(window.backgroundColor, .clear)
        XCTAssertEqual(window.contentLayoutRect.size, window.contentViewController?.preferredContentSize)
    }

    func testTestingWindowTitleNamesTheTestCopy() {
        XCTAssertEqual(TestingWindowController.title(bundleName: "TaskMenuTest-pr46"), "TaskMenuTest-pr46")
        XCTAssertEqual(TestingWindowController.title(bundleName: "TaskMenu"), "TaskMenu Testing")
        XCTAssertEqual(TestingWindowController.title(bundleName: nil), "TaskMenu Testing")
    }

    func testPopoverClickHandlingKeepsPopoverClicksOpen() {
        let popoverWindow = NSWindow()
        let statusWindow = NSWindow()

        XCTAssertFalse(PopoverClickHandling.shouldClosePopover(
            eventWindow: popoverWindow,
            popoverWindow: popoverWindow,
            statusItemWindow: statusWindow
        ))
    }

    func testPopoverClickHandlingKeepsStatusItemClicksOpen() {
        let popoverWindow = NSWindow()
        let statusWindow = NSWindow()

        XCTAssertFalse(PopoverClickHandling.shouldClosePopover(
            eventWindow: statusWindow,
            popoverWindow: popoverWindow,
            statusItemWindow: statusWindow
        ))
    }

    func testPopoverClickHandlingClosesForOtherWindowsAndGlobalEvents() {
        let popoverWindow = NSWindow()
        let statusWindow = NSWindow()
        let otherWindow = NSWindow()

        XCTAssertTrue(PopoverClickHandling.shouldClosePopover(
            eventWindow: otherWindow,
            popoverWindow: popoverWindow,
            statusItemWindow: statusWindow
        ))
        XCTAssertTrue(PopoverClickHandling.shouldClosePopover(
            eventWindow: nil,
            popoverWindow: popoverWindow,
            statusItemWindow: statusWindow
        ))
    }

    /// The global monitor can report clicks in the popover too, which must
    /// not close it.
    func testOnlyClicksOutsideOurWindowsAreInAnotherApp() {
        let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }

        XCTAssertGreaterThan(window.windowNumber, 0)
        XCTAssertFalse(PopoverClickHandling.isInAnotherApp(windowNumber: window.windowNumber))
        XCTAssertTrue(PopoverClickHandling.isInAnotherApp(windowNumber: 0))
    }

    /// A press meant for an edge, to drag it, may land a little outside it.
    func testAPressJustOutsideAnEdgeCountsAsMissingIt() {
        let content = NSRect(x: 100, y: 200, width: 320, height: 480)
        for (x, y) in [(98, 400), (422, 400), (250, 198), (98, 198), (422, 198)] as [(CGFloat, CGFloat)] {
            XCTAssertTrue(PopoverClickHandling.justMissesAnEdge(NSPoint(x: x, y: y), of: content), "\(x), \(y)")
        }
        // 10 pt away, above the top, where there is no edge to drag, and inside.
        for (x, y) in [(90, 400), (430, 400), (250, 190), (250, 682), (250, 400)] as [(CGFloat, CGFloat)] {
            XCTAssertFalse(PopoverClickHandling.justMissesAnEdge(NSPoint(x: x, y: y), of: content), "\(x), \(y)")
        }
    }

    func testStatusItemClickRoutingShowsContextMenuForRightAndControlClicks() {
        XCTAssertTrue(StatusItemClickRouting.shouldShowContextMenu(
            eventType: .rightMouseUp,
            modifierFlags: []
        ))
        XCTAssertTrue(StatusItemClickRouting.shouldShowContextMenu(
            eventType: .leftMouseUp,
            modifierFlags: .control
        ))
    }

    func testStatusItemClickRoutingTogglesPopoverForPlainLeftClicks() {
        XCTAssertFalse(StatusItemClickRouting.shouldShowContextMenu(
            eventType: .leftMouseUp,
            modifierFlags: []
        ))
        XCTAssertFalse(StatusItemClickRouting.shouldShowContextMenu(
            eventType: .leftMouseUp,
            modifierFlags: .option
        ))
        XCTAssertFalse(StatusItemClickRouting.shouldShowContextMenu(
            eventType: nil,
            modifierFlags: .control
        ))
    }

    func testSignedOutPopoverUpdatesSignInButtonAndErrorInPlace() async throws {
        let state = AppState()
        let controller = TaskPopoverViewController(appState: state, onRequestClose: {})
        _ = controller.view

        let button = try XCTUnwrap(findButton(withTitle: "Sign in with Google", in: controller.view))
        XCTAssertTrue(button.isEnabled)

        // Sign-in starts: the mode stays signed-out, so the controls must
        // update in place rather than through a full re-render.
        state.isLoading = true
        await drainMainActorTasks()
        XCTAssertEqual(button.title, "Signing in…")
        XCTAssertFalse(button.isEnabled)

        // Sign-in fails (e.g. user cancels the browser flow): the button
        // recovers and the error becomes visible.
        state.isLoading = false
        state.errorMessage = "Sign in failed: cancelled"
        await drainMainActorTasks()
        XCTAssertEqual(button.title, "Sign in with Google")
        XCTAssertTrue(button.isEnabled)

        let errorLabel = try XCTUnwrap(
            findTextField(withValue: "Sign in failed: cancelled", in: controller.view)
        )
        XCTAssertFalse(errorLabel.isHidden)

        // Dismissing the error hides the label again.
        state.errorMessage = nil
        await drainMainActorTasks()
        XCTAssertTrue(errorLabel.isHidden)
    }

    /// The signed-in popover renders one pane controller per visible pane and
    /// widens to two panes plus the divider while the setting is on.
    func testSignedInPopoverRendersTwoPanesAndWidensWhenEnabled() async throws {
        let suiteName = "dev.crazytan.TaskMenu.tests.popover.\(UUID().uuidString)"
        let userDefaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        userDefaults.removePersistentDomain(forName: suiteName)
        defer { userDefaults.removePersistentDomain(forName: suiteName) }
        let state = AppState(
            authService: GoogleAuthService(keychain: InMemoryKeychainService()),
            api: DemoTasksAPI(),
            userDefaults: userDefaults
        )
        state.isSignedIn = true
        state.hasCompletedInitialTaskLoad = true
        state.taskLists = [
            TaskList(id: "one", title: "One", selfLink: nil, updated: nil),
            TaskList(id: "two", title: "Two", selfLink: nil, updated: nil)
        ]
        state.selectedListId = "one"

        var reportedSizes: [NSSize] = []
        let controller = TaskPopoverViewController(
            appState: state,
            onRequestClose: {},
            onContentSizeChanged: { reportedSizes.append($0) }
        )
        _ = controller.view

        XCTAssertEqual(paneControllers(of: controller).count, 1)
        XCTAssertEqual(controller.preferredContentSize.width, TaskMenuMetrics.popoverWidth)
        XCTAssertNil(paneDivider(in: controller.view))

        state.sideBySideListsEnabled = true
        await drainMainActorTasks()

        let paneViews = paneControllers(of: controller).map(\.view)
        XCTAssertEqual(paneViews.count, 2)
        XCTAssertEqual(controller.preferredContentSize.width, TaskMenuMetrics.sideBySidePopoverWidth)
        XCTAssertEqual(controller.preferredContentSize.height, TaskMenuMetrics.signedInPopoverHeight)
        XCTAssertEqual(reportedSizes.last?.width, TaskMenuMetrics.sideBySidePopoverWidth)
        let divider = try XCTUnwrap(paneDivider(in: controller.view))
        // Both panes and the divider share one row container.
        XCTAssertTrue(paneViews.allSatisfy { $0.superview === divider.superview })
        controller.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(paneViews[0].frame.width, TaskMenuMetrics.popoverWidth)
        XCTAssertEqual(paneViews[1].frame.width, TaskMenuMetrics.popoverWidth)
        // The box's frame carries AppKit's alignment insets; the laid-out
        // hairline (and the gap between the panes) is the divider width.
        XCTAssertEqual(divider.alignmentRect(forFrame: divider.frame).width, TaskMenuMetrics.paneDividerWidth)
        XCTAssertEqual(paneViews[1].frame.minX - paneViews[0].frame.maxX, TaskMenuMetrics.paneDividerWidth)

        state.sideBySideListsEnabled = false
        await drainMainActorTasks()

        XCTAssertEqual(paneControllers(of: controller).count, 1)
        XCTAssertEqual(controller.preferredContentSize.width, TaskMenuMetrics.popoverWidth)
        XCTAssertNil(paneDivider(in: controller.view))
    }

    private func paneControllers(of controller: NSViewController) -> [TaskListAppKitViewController] {
        controller.children.compactMap { $0 as? TaskListAppKitViewController }
    }

    /// The hairline between the panes: a separator `NSBox` that is a direct
    /// sibling of the pane controllers' views (every other separator in the
    /// popover is an arranged subview of some `NSStackView`).
    private func paneDivider(in view: NSView) -> NSBox? {
        if let box = view as? NSBox, box.boxType == .separator, !(box.superview is NSStackView) {
            return box
        }
        for subview in view.subviews {
            if let found = paneDivider(in: subview) {
                return found
            }
        }
        return nil
    }

    private func drainMainActorTasks() async {
        for _ in 0..<20 {
            await Task.yield()
        }
    }

    private func findButton(withTitle title: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == title {
            return button
        }
        for subview in view.subviews {
            if let found = findButton(withTitle: title, in: subview) {
                return found
            }
        }
        return nil
    }

    private func findTextField(withValue value: String, in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.stringValue == value {
            return field
        }
        for subview in view.subviews {
            if let found = findTextField(withValue: value, in: subview) {
                return found
            }
        }
        return nil
    }

    func testStatusItemHighlightingFollowsPopoverVisibility() {
        let button = NSButton(frame: .zero)

        StatusItemHighlighting.apply(true, to: button)
        XCTAssertTrue(button.isHighlighted)

        StatusItemHighlighting.apply(false, to: button)
        XCTAssertFalse(button.isHighlighted)
    }

    func testMenuPresentationRefreshTriggerRunsRefreshEveryTimeMenuOpens() async {
        var refreshCount = 0
        let refreshTrigger = MenuPresentationRefreshTrigger {
            refreshCount += 1
        }

        await refreshTrigger.menuDidOpen().value
        await refreshTrigger.menuDidOpen().value

        XCTAssertEqual(refreshCount, 2)
    }

    func testTestingWindowShortensALongNameBesideTheNetworkButton() {
        XCTAssertEqual(TestingWindowController.title(bundleName: "TaskMenuTest-offline-final"), "TaskMenuTest-offline-final")
        XCTAssertEqual(
            TestingWindowController.title(bundleName: "TaskMenuTest-offline-final", besideNetworkButton: true),
            "offline-final"
        )
        XCTAssertEqual(
            TestingWindowController.title(bundleName: "TaskMenuTest-pr40", besideNetworkButton: true),
            "TaskMenuTest-pr40"
        )
    }

    /// `withAlphaComponent` replaces a color's alpha, so using it on the
    /// already faint separator color drew these outlines nearly black.
    func testBoxOutlinesStayAsFaintAsSeparators() throws {
        for (name, view) in [
            ("quick add", TaskQuickAddView() as NSView),
            ("filter", TaskSearchBarView()),
            ("detail panel", TaskDetailGroupBoxView())
        ] {
            for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
                view.appearance = NSAppearance(named: appearanceName)
                view.viewDidChangeEffectiveAppearance()
                let outlined = ([view] + view.subviews).compactMap(\.layer).filter { $0.borderWidth > 0 }
                let border = try XCTUnwrap(outlined.first?.borderColor, "\(name) has no outline")
                XCTAssertLessThan(border.alpha, 0.5, "\(name) in \(appearanceName.rawValue)")
            }
        }
    }
}
