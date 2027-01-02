import XCTest
@testable import TaskMenu

/// Covers the idempotency guard behind `StatusBarController.showPopover()`.
///
/// `showPopover()` itself is not driven end to end here: `StatusBarController`
/// keeps its `NSStatusItem`/`NSPopover` `private` (no existing test in this
/// suite constructs a live `StatusBarController`, precisely because doing so
/// depends on real menu-bar/window-server presentation state that is not
/// reliable inside a test host). The file already extracts pure decision
/// helpers for exactly this reason — `StatusItemClickRouting`,
/// `PopoverClickHandling`, `StatusItemHighlighting` — and `showPopover()`'s
/// idempotency guard, `PopoverPresentationDecision.shouldPresent`, follows
/// the same pattern: this is the actual predicate `showPopover()` evaluates,
/// not a re-implementation of it.
final class StatusBarControllerPopoverTests: XCTestCase {
    func testShowPopoverPresentsWhenNotAlreadyShown() {
        XCTAssertTrue(PopoverPresentationDecision.shouldPresent(isPopoverAlreadyShown: false))
    }

    func testShowPopoverDoesNothingWhenAlreadyShown() {
        // This is the idempotency guarantee: a second `showPopover()` call
        // while the popover is visible must not toggle it closed.
        XCTAssertFalse(PopoverPresentationDecision.shouldPresent(isPopoverAlreadyShown: true))
    }

    func testAnIconClickOpensAndCloses() {
        XCTAssertEqual(click(isShown: false), .open)
        XCTAssertEqual(click(isShown: true), .close)
    }

    func testAnIconClickWhileClosingReopensAndTheNextTakesItBack() {
        XCTAssertEqual(click(isShown: true, isClosing: true), .reopenOnceClosed)
        XCTAssertEqual(click(isShown: true, isClosing: true, reopensWhenClosed: true), .stayClosed)
    }

    /// Transient behaviour closes it as the button goes down; the button may
    /// be let go during the animation or long after.
    func testTheClickThatClosedItDoesNotReopenIt() {
        XCTAssertEqual(click(isShown: true, isClosing: true, closedByThisClick: true), .stayClosed)
        XCTAssertEqual(click(isShown: false, closedByThisClick: true), .stayClosed)
    }

    func testWhichClickClosedIt() {
        func closed(fromMenuBar: Bool = false, press: TimeInterval, now: TimeInterval) -> Bool {
            PopoverPresentationDecision.clickClosedIt(
                closingBegan: 10, closedFromMenuBar: fromMenuBar, pressBegan: press, now: now
            )
        }
        XCTAssertTrue(closed(press: 9.98, now: 12), "pressed, closed, let go much later")
        XCTAssertTrue(closed(fromMenuBar: true, press: 10.02, now: 10.02), "the press is reported after the closing")
        XCTAssertFalse(closed(press: 10.15, now: 10.2), "closed before: the next click")
        XCTAssertFalse(closed(fromMenuBar: true, press: 11, now: 11), "Escape, with the pointer up there, then a click")
        XCTAssertFalse(closed(press: -.infinity, now: 10.1), "pressed by VoiceOver")
        XCTAssertFalse(PopoverPresentationDecision.clickClosedIt(
            closingBegan: -.infinity, closedFromMenuBar: false, pressBegan: -.infinity, now: 5
        ), "never closed")
    }

    func testAnIconClickBringsThePopoverFromAnotherDesktop() {
        XCTAssertEqual(click(isShown: true, isOnAnotherDesktop: true), .bringHere)
        XCTAssertEqual(click(isShown: true, isClosing: true, isOnAnotherDesktop: true), .reopenOnceClosed)
    }

    func testWhichPressesOpenThePopover() {
        XCTAssertTrue(click(isShown: false).opensPopover)
        XCTAssertFalse(click(isShown: true).opensPopover)
        XCTAssertTrue(click(isShown: true, isOnAnotherDesktop: true).opensPopover)
        XCTAssertTrue(click(isShown: true, isClosing: true).opensPopover)
        XCTAssertFalse(click(isShown: true, isClosing: true, reopensWhenClosed: true).opensPopover)
    }

    // MARK: - Pinning

    func testAPinnedPopoverIsClosedOnlyByTaskMenu() {
        XCTAssertEqual(PopoverPinning.behavior(isPinned: false), .transient)
        XCTAssertEqual(PopoverPinning.behavior(isPinned: true), .applicationDefined)

        XCTAssertTrue(PopoverPinning.shouldClose(isPinned: false, isClosingItself: false, justMissedAnEdge: false))
        XCTAssertFalse(PopoverPinning.shouldClose(isPinned: false, isClosingItself: false, justMissedAnEdge: true))
        XCTAssertFalse(PopoverPinning.shouldClose(isPinned: true, isClosingItself: false, justMissedAnEdge: false))
        XCTAssertTrue(PopoverPinning.shouldClose(isPinned: true, isClosingItself: true, justMissedAnEdge: true))
    }

    func testSettingsOpensBesideAPinnedPopover() {
        let screen = NSRect(x: 0, y: 0, width: 1280, height: 770)
        let settings = NSRect(x: 390, y: 300, width: 500, height: 330)
        func x(_ popover: NSRect) -> CGFloat {
            let origin = PopoverPinning.origin(of: settings, beside: popover, in: screen)
            XCTAssertEqual(origin.y, settings.minY)
            return origin.x
        }

        XCTAssertEqual(x(NSRect(x: 900, y: 280, width: 320, height: 480)), 390, "not touching")
        XCTAssertEqual(x(NSRect(x: 626, y: 280, width: 640, height: 480)), 114, "to its left")
        XCTAssertEqual(x(NSRect(x: 100, y: 280, width: 320, height: 480)), 432, "to its right")
        XCTAssertEqual(x(NSRect(x: 400, y: 280, width: 860, height: 480)), 0, "no room: at the screen's edge")
    }

    /// Checks in `minutes` of a popover open all along.
    private func checks(
        in minutes: Int, isShown: (Int) -> Bool = { _ in true }, isLeftOpen: (Int) -> Bool
    ) -> [Int] {
        var pacing = ShownRefreshPacing()
        let start = Date(timeIntervalSinceReferenceDate: 0)
        return (1...minutes).filter { minute in
            // Each sleep ends a little late.
            pacing.isDue(
                isShown: isShown(minute), isLeftOpen: isLeftOpen(minute),
                now: start.addingTimeInterval(Double(minute) * 60.3)
            )
        }
    }

    func testAPinnedPopoverLeftOpenIsCheckedEveryFiveMinutes() {
        XCTAssertEqual(checks(in: 60) { _ in false }.count, 60, "in use: every minute")
        XCTAssertEqual(checks(in: 20) { $0 > 2 }, [1, 2, 3, 4, 5, 10, 15, 20])
        XCTAssertEqual(checks(in: 480) { _ in true }.count, 98, "eight hours")
        XCTAssertEqual(checks(in: 14) { !(12...13).contains($0) }, [1, 2, 3, 8, 12, 13, 14], "in use again at 12")
    }

    func testNothingIsCheckedWhileTheScreenIsOff() {
        let minutes = checks(in: 70, isShown: { !(10...60).contains($0) }) { _ in true }
        XCTAssertFalse(minutes.contains { (10...60).contains($0) })
        XCTAssertTrue(minutes.contains(61), "at once when it is back")
    }

    @MainActor
    func testTheWindowInUseIsDrawnOverAPinnedPopover() {
        func makeWindow() -> NSWindow {
            let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            return window
        }
        let popover = makeWindow()
        let settings = makeWindow()
        XCTAssertTrue(PopoverPinning.windowToRaise(windowInUse: settings, popoverWindow: popover) === settings)
        XCTAssertNil(PopoverPinning.windowToRaise(windowInUse: settings, popoverWindow: nil), "not pinned, or closed")
        XCTAssertNil(PopoverPinning.windowToRaise(windowInUse: popover, popoverWindow: popover), "clicked in again")
        XCTAssertNil(PopoverPinning.windowToRaise(windowInUse: nil, popoverWindow: popover), "another app is in use")

        let child = makeWindow()
        popover.addChildWindow(child, ordered: .above)
        XCTAssertNil(PopoverPinning.windowToRaise(windowInUse: child, popoverWindow: popover))
        popover.removeChildWindow(child)
    }

    /// Opens the popover with the shortcut. Skips where there is no menu bar.
    @MainActor
    private func openWithShortcut(_ state: AppState) async throws -> StatusBarController {
        state.isSignedIn = true
        let controller = StatusBarController(appState: state)
        // A new icon takes a moment to get its place in the menu bar.
        for _ in 0..<5 where !controller.isPopoverShown {
            try await Task.sleep(for: .milliseconds(500))
            controller.togglePopoverFromAnyApp()
            try await Task.sleep(for: .milliseconds(500))
        }
        try XCTSkipUnless(controller.isPopoverShown, "no menu bar to open it from")
        return controller
    }

    @MainActor
    private func waitUntilClosed(_ controller: StatusBarController) async throws {
        for _ in 0..<60 where controller.isPopoverShown { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(controller.isPopoverShown)
    }

    /// A click on the icon from any app, pinned or not.
    @MainActor
    func testTheShortcutClosesAPinnedPopoverAndLeavesThePinOn() async throws {
        let state = AppState(api: DemoTasksAPI(), userDefaults: try makeDefaults())
        state.isPopoverPinned = true
        let controller = try await openWithShortcut(state)
        controller.togglePopoverFromAnyApp()
        try await waitUntilClosed(controller)
        XCTAssertTrue(state.isPopoverPinned)
    }

    @MainActor
    func testTheShortcutLeavesThePinAloneUnlessSettingsSaysSo() async throws {
        let defaults = try makeDefaults()
        let state = AppState(api: DemoTasksAPI(), userDefaults: defaults)
        XCTAssertFalse(state.shortcutKeepsPopoverOpen)
        let controller = try await openWithShortcut(state)
        XCTAssertFalse(PopoverPinning.isPinned(state))
        controller.togglePopoverFromAnyApp()
        try await waitUntilClosed(controller)
        XCTAssertNil(defaults.object(forKey: Constants.UserDefaults.popoverPinnedKey))
    }

    /// As if pinned, for that opening only.
    @MainActor
    func testWithTheSettingThePopoverStaysOpenUntilTheShortcutIsPressedAgain() async throws {
        let defaults = try makeDefaults()
        let state = AppState(api: DemoTasksAPI(), userDefaults: defaults)
        state.shortcutKeepsPopoverOpen = true
        let controller = try await openWithShortcut(state)
        XCTAssertTrue(PopoverPinning.isPinned(state))
        XCTAssertFalse(state.isPopoverPinned)

        controller.togglePopoverFromAnyApp()
        try await waitUntilClosed(controller)
        XCTAssertFalse(PopoverPinning.isPinned(state), "an icon click opens it as usual")

        controller.showPopover()
        for _ in 0..<20 where !controller.isPopoverShown { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(controller.isPopoverShown)
        XCTAssertFalse(PopoverPinning.isPinned(state), "nor does a widget or a reminder keep it open")
        controller.togglePopoverFromAnyApp()
        try await waitUntilClosed(controller)
        XCTAssertFalse(PopoverPinning.isPinned(state))
        XCTAssertNil(defaults.object(forKey: Constants.UserDefaults.popoverPinnedKey), "the pin was never touched")
    }

    /// The shortcut, then the shortcut twice while it is closing.
    @MainActor
    func testAPopoverReopenedWhileItClosesStaysOpenToo() async throws {
        let state = AppState(api: DemoTasksAPI(), userDefaults: try makeDefaults())
        state.shortcutKeepsPopoverOpen = true
        let controller = try await openWithShortcut(state)
        controller.togglePopoverFromAnyApp()
        XCTAssertFalse(state.isPopoverHeldOpen)
        controller.togglePopoverFromAnyApp()
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(controller.isPopoverShown)
        XCTAssertTrue(state.isPopoverHeldOpen)
        controller.togglePopoverFromAnyApp()
        try await waitUntilClosed(controller)
        XCTAssertFalse(state.isPopoverHeldOpen)
    }

    /// The pin looks pressed while the shortcut keeps the popover open.
    /// Pressing it lets the next click elsewhere close it, and saves nothing.
    @MainActor
    func testThePinLetsGoOfAPopoverTheShortcutKeepsOpen() async throws {
        let defaults = try makeDefaults()
        let state = AppState(api: nil, userDefaults: defaults)
        let list = makeList(state)
        state.isPopoverHeldOpen = true
        for _ in 0..<20 where !list.isPinShownOn { await Task.yield() }
        XCTAssertTrue(list.isPinShownOn)

        list.pressPin()
        XCTAssertFalse(state.popoverStaysOpen)
        XCTAssertNil(defaults.object(forKey: Constants.UserDefaults.popoverPinnedKey))
        for _ in 0..<20 where list.isPinShownOn { await Task.yield() }
        XCTAssertFalse(list.isPinShownOn)

        list.pressPin()
        XCTAssertTrue(state.isPopoverPinned, "a pin of its own again")

        state.isPopoverHeldOpen = true
        list.pressPin()
        XCTAssertFalse(state.popoverStaysOpen, "both at once")
        XCTAssertFalse(state.isPopoverPinned)
    }

    /// Going back to Settings keeps the last app from coming in front of it.
    @MainActor
    func testSettingsIsAWindowOfItsOwnAndThePopoverIsNot() {
        func makeWindow(_ style: NSWindow.StyleMask) -> NSWindow {
            let window = NSWindow(contentRect: .zero, styleMask: style, backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            return window
        }
        XCTAssertTrue(PopoverPinning.isWindowOfItsOwn(makeWindow([.titled, .closable])))
        XCTAssertFalse(PopoverPinning.isWindowOfItsOwn(makeWindow([.borderless])))
        XCTAssertFalse(PopoverPinning.isWindowOfItsOwn(nil))
    }

    @MainActor
    func testThePinIsOffAtFirstAndRemembered() throws {
        let defaults = try makeDefaults()
        let state = AppState(api: nil, userDefaults: defaults)
        XCTAssertFalse(state.isPopoverPinned)

        state.isPopoverPinned = true
        XCTAssertTrue(AppState(api: nil, userDefaults: defaults).isPopoverPinned)
    }

    @MainActor
    func testTheSignInScreenIgnoresThePin() throws {
        let state = AppState(api: nil, userDefaults: try makeDefaults())
        state.isPopoverPinned = true
        XCTAssertFalse(PopoverPinning.isPinned(state))

        state.isSignedIn = true
        XCTAssertTrue(PopoverPinning.isPinned(state))
        state.isPopoverPinned = false
        XCTAssertFalse(PopoverPinning.isPinned(state))
    }

    @MainActor
    func testTheHeadersPinTurnsItOnAndOff() async throws {
        let state = AppState(api: nil, userDefaults: try makeDefaults())
        let list = makeList(state)
        XCTAssertFalse(list.isPinShownOn)

        list.pressPin()
        XCTAssertTrue(state.isPopoverPinned)
        for _ in 0..<20 where !list.isPinShownOn { await Task.yield() }
        XCTAssertTrue(list.isPinShownOn)

        list.pressPin()
        XCTAssertFalse(state.isPopoverPinned)
    }

    @MainActor
    private func makeList(_ state: AppState) -> TaskListAppKitViewController {
        let list = TaskListAppKitViewController(
            appState: state, pane: state.primaryPane, onOpenSettings: {}, onRequestClose: {}
        )
        _ = list.view
        return list
    }

    private func makeDefaults() throws -> UserDefaults {
        let name = "dev.crazytan.TaskMenu.tests.pin.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return defaults
    }

    func testThePopoverOpensFromTheIconWhileItIsVisible() {
        XCTAssertNil(standInFrame(icon: NSRect(x: 1012, y: 770, width: 38, height: 30), isVisible: true))
    }

    func testInAHiddenMenuBarThePopoverOpensWhereTheIconWouldBe() {
        let icon = NSRect(x: 1012, y: 770, width: 38, height: 30)
        XCTAssertEqual(standInFrame(icon: icon, isVisible: false), icon)
    }

    func testWithoutRoomForTheIconThePopoverOpensAtTheRightEndOfTheMenuBar() {
        let icon = NSRect(x: 0, y: -30, width: 38, height: 30)
        let expected = NSRect(x: 1280 - 173 - 19, y: 770, width: 38, height: 30)
        XCTAssertEqual(standInFrame(icon: icon, isOnAScreen: false, isVisible: false), expected)
        XCTAssertEqual(
            standInFrame(icon: icon, isOnAScreen: false, isVisible: false, menuBarHeight: 0), expected,
            "a menu bar that is hidden as well"
        )
    }

    private func standInFrame(
        icon: NSRect, isOnAScreen: Bool = true, isVisible: Bool, menuBarHeight: CGFloat = 30
    ) -> NSRect? {
        PopoverPlacement.standInFrame(
            iconFrame: icon,
            isIconOnAScreen: isOnAScreen,
            isIconVisible: isVisible,
            screenFrame: NSRect(x: 0, y: 0, width: 1280, height: 800),
            visibleFrame: NSRect(x: 0, y: 0, width: 1280, height: 800 - menuBarHeight),
            popoverWidth: 346
        )
    }

    private func click(
        isShown: Bool, isClosing: Bool = false, reopensWhenClosed: Bool = false, closedByThisClick: Bool = false,
        isOnAnotherDesktop: Bool = false
    ) -> PopoverPresentationDecision.IconClick {
        PopoverPresentationDecision.iconClick(
            isShown: isShown, isClosing: isClosing, reopensWhenClosed: reopensWhenClosed, closedByThisClick: closedByThisClick,
            isOnAnotherDesktop: isOnAnotherDesktop
        )
    }
}
