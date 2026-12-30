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

    private func click(
        isShown: Bool, isClosing: Bool = false, reopensWhenClosed: Bool = false, closedByThisClick: Bool = false
    ) -> PopoverPresentationDecision.IconClick {
        PopoverPresentationDecision.iconClick(
            isShown: isShown, isClosing: isClosing, reopensWhenClosed: reopensWhenClosed, closedByThisClick: closedByThisClick
        )
    }
}
