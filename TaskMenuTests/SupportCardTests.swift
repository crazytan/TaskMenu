import XCTest
@testable import TaskMenu

/// When the one-time thank-you card shows, and that it never comes back.
@MainActor
final class SupportCardTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName = ""
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        suiteName = "SupportCardTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func days(_ count: Double) -> Date { start.addingTimeInterval(count * 86_400) }

    private func complete(_ count: Int, in card: SupportCard) {
        for _ in 0..<count { card.taskToggled(isCompleted: true) }
    }

    func testNeedsBothFiftyCompletionsAndTwoWeeks() {
        let card = SupportCard(userDefaults: defaults)
        card.popoverOpened(at: start)
        complete(49, in: card)
        card.popoverOpened(at: days(30))
        XCTAssertFalse(card.isShown, "49 completions")

        complete(1, in: card)
        XCTAssertFalse(card.isShown, "never appears while the popover is open")
        card.popoverOpened(at: days(13.9))
        XCTAssertFalse(card.isShown, "under two weeks")
        card.popoverOpened(at: days(14))
        XCTAssertTrue(card.isShown)
    }

    /// Someone who used TaskMenu for years starts from zero with the update.
    func testExistingUsersStartCountingWithTheUpdate() {
        let card = SupportCard(userDefaults: defaults)
        complete(500, in: card)
        card.popoverOpened(at: start)
        XCTAssertFalse(card.isShown)
        card.popoverOpened(at: days(1))
        XCTAssertFalse(card.isShown)
    }

    func testUndoingACompletionTakesItBack() {
        let card = SupportCard(userDefaults: defaults)
        card.popoverOpened(at: start)
        card.taskToggled(isCompleted: false)
        for _ in 0..<60 {
            card.taskToggled(isCompleted: true)
            card.taskToggled(isCompleted: false)
        }
        complete(49, in: card)
        card.popoverOpened(at: days(20))
        XCTAssertFalse(card.isShown)
        complete(1, in: card)
        card.popoverOpened(at: days(20))
        XCTAssertTrue(card.isShown)
    }

    func testStaysUntilAnsweredThenNeverReturns() {
        let card = SupportCard(userDefaults: defaults)
        card.popoverOpened(at: start)
        complete(50, in: card)

        let relaunched = SupportCard(userDefaults: defaults)
        relaunched.popoverOpened(at: days(15))
        XCTAssertTrue(relaunched.isShown)
        relaunched.popoverOpened(at: days(16))
        XCTAssertTrue(relaunched.isShown)

        relaunched.answer()
        XCTAssertFalse(relaunched.isShown)
        complete(200, in: relaunched)
        relaunched.popoverOpened(at: days(400))
        XCTAssertFalse(relaunched.isShown)

        let later = SupportCard(userDefaults: defaults)
        later.popoverOpened(at: days(500))
        XCTAssertFalse(later.isShown)
        XCTAssertEqual(defaults.integer(forKey: Constants.UserDefaults.supportCardCompletionsKey), 0)
    }

    // MARK: - AppState

    private func makeState(now: Date) -> AppState {
        AppState(
            authService: GoogleAuthService(keychain: InMemoryKeychainService()),
            api: DemoTasksAPI(),
            userDefaults: defaults,
            dueDateNotificationService: TestDueDateNotificationService(),
            currentDate: { now }
        )
    }

    private func makeDue() {
        defaults.set(start, forKey: Constants.UserDefaults.supportCardFirstUseKey)
        defaults.set(50, forKey: Constants.UserDefaults.supportCardCompletionsKey)
    }

    func testCompletingATaskCountsAndUndoingItDoesNot() async throws {
        let state = makeState(now: start)
        state.isSignedIn = true
        await state.loadTaskLists()
        let task = try XCTUnwrap(state.tasks.first { !$0.isCompleted })
        await state.toggleTask(task)
        XCTAssertEqual(defaults.integer(forKey: Constants.UserDefaults.supportCardCompletionsKey), 1)
        await state.toggleTask(try XCTUnwrap(state.tasks.first { $0.id == task.id }))
        XCTAssertEqual(defaults.integer(forKey: Constants.UserDefaults.supportCardCompletionsKey), 0)
    }

    func testDemoModeNeverShowsOrCounts() async throws {
        makeDue()
        let state = makeState(now: days(30))
        state.enterDemoMode()
        state.updateSupportCard()
        XCTAssertFalse(state.showsSupportCard)
        for _ in 0..<200 where state.tasks.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        await state.toggleTask(try XCTUnwrap(state.tasks.first { !$0.isCompleted }))
        XCTAssertEqual(defaults.integer(forKey: Constants.UserDefaults.supportCardCompletionsKey), 50)
    }

    func testSignedOutNeverShows() {
        makeDue()
        let state = makeState(now: days(30))
        state.updateSupportCard()
        XCTAssertFalse(state.showsSupportCard)
    }

    // MARK: - The card in the list

    private func cards(in view: NSView) -> [SupportCardView] {
        view.subviews.flatMap { ($0 as? SupportCardView).map { [$0] } ?? cards(in: $0) }
    }

    private func button(_ title: String, in view: NSView) -> NSButton? {
        for subview in view.subviews {
            if let button = subview as? NSButton, button.title == title { return button }
            if let found = button(title, in: subview) { return found }
        }
        return nil
    }

    private func makePane(_ state: AppState, _ pane: TaskListPane, onOpenSupport: @escaping () -> Void = {})
        -> TaskListAppKitViewController {
        let controller = TaskListAppKitViewController(
            appState: state, pane: pane, onOpenSettings: {}, onOpenSupport: onOpenSupport, onRequestClose: {}
        )
        controller.loadViewIfNeeded()
        return controller
    }

    private func waitForCardToLeave(_ controller: TaskListAppKitViewController) async {
        for _ in 0..<100 where !cards(in: controller.view).isEmpty {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    func testTheCardKeepsThePaneAtFullWidth() {
        makeDue()
        let state = makeState(now: days(30))
        state.isSignedIn = true
        state.updateSupportCard()
        let pane = makePane(state, state.primaryPane)
        pane.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(cards(in: pane.view).first?.frame.width, TaskMenuMetrics.popoverWidth)
    }

    func testTheCardFollowsABiggerPopover() throws {
        makeDue()
        let state = makeState(now: days(30))
        state.isSignedIn = true
        state.hasCompletedInitialTaskLoad = true
        state.setPopoverSize(CGSize(width: 520, height: 640), sideBySide: false)
        state.updateSupportCard()
        let popover = TaskPopoverViewController(appState: state, onRequestClose: {})
        popover.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(popover.view.frame.width, 520, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(cards(in: popover.view).first).frame.width, 520, accuracy: 0.5)
        for width in [420, 320] as [CGFloat] {
            state.setPopoverSize(CGSize(width: width, height: 640), sideBySide: false)
            popover.fitToScreen()
            popover.view.layoutSubtreeIfNeeded()
            XCTAssertEqual(try XCTUnwrap(cards(in: popover.view).first).frame.width, width, accuracy: 0.5)
        }
    }

    func testOnlyTheFirstPaneShowsTheCard() {
        makeDue()
        let state = makeState(now: days(30))
        state.isSignedIn = true
        state.updateSupportCard()
        XCTAssertEqual(cards(in: makePane(state, state.primaryPane).view).count, 1)
        XCTAssertEqual(cards(in: makePane(state, state.secondaryPane).view).count, 0)
    }

    func testBothAnswersRemoveTheCardAndOnlyLeaveATipOpensTheWindow() async throws {
        for (title, opens) in [("Leave a Tip", 1), ("No Thanks", 0)] {
            defaults.removePersistentDomain(forName: suiteName)
            makeDue()
            let state = makeState(now: days(30))
            state.isSignedIn = true
            state.updateSupportCard()
            var opened = 0
            let controller = makePane(state, state.primaryPane) { opened += 1 }
            try XCTUnwrap(button(title, in: controller.view)).performClick(nil)
            await waitForCardToLeave(controller)
            XCTAssertTrue(cards(in: controller.view).isEmpty, title)
            XCTAssertEqual(opened, opens, title)
            state.updateSupportCard()
            XCTAssertFalse(state.showsSupportCard, title)
        }
    }
}
