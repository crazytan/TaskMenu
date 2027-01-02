import SwiftUI
import XCTest
@testable import TaskMenu

final class MainLayoutTests: XCTestCase {
    func testEachDeviceGetsItsLayout() {
        XCTAssertEqual(MainLayout(horizontal: .compact, vertical: .regular), .stack, "iPhone upright, narrow iPad window")
        XCTAssertEqual(MainLayout(horizontal: .compact, vertical: .compact), .pair, "iPhone on its side")
        XCTAssertEqual(MainLayout(horizontal: .regular, vertical: .compact), .pair, "large iPhone on its side")
        XCTAssertEqual(MainLayout(horizontal: .regular, vertical: .regular), .panes, "iPad")
    }

    func testTheSidebarNeedsRoomBesideTheTasks() {
        func hasRoom(_ width: CGFloat, _ height: CGFloat) -> Bool {
            MainLayout.hasRoomForSidebar(in: CGSize(width: width, height: height), sidebarWidth: 300)
        }
        XCTAssertTrue(hasRoom(1180, 820))
        XCTAssertFalse(hasRoom(820, 1180), "upright")
        XCTAssertTrue(hasRoom(750, 650), "a small window")
        XCTAssertFalse(hasRoom(610, 500), "a tiny one")
        XCTAssertFalse(hasRoom(1024, 1366), "upright, also when wide")
    }

    @MainActor
    func testTheLayoutWaitsForEverySheet() {
        let hold = LayoutHold()
        let first = UUID(), second = UUID()
        hold.set(true, for: first)
        hold.set(true, for: second)
        hold.set(false, for: first)
        XCTAssertTrue(hold.isHeld)
        hold.set(false, for: second)
        XCTAssertFalse(hold.isHeld)
    }

    @MainActor
    func testWhatAWidgetAsksForWaitsUntilTheSheetIsClosed() {
        let requests = OpenRequests()
        let target = OpenRequests.Target(selection: .list("l"))
        requests.target = target
        XCTAssertNil(requests.take(isHeld: true))
        XCTAssertEqual(requests.take(isHeld: false), target)
        XCTAssertNil(requests.take(isHeld: false), "only once")
    }
}

/// Long notes in the open task.
@MainActor
final class NotesCutTests: XCTestCase {
    private func height(of notes: CGFloat, limit: CGFloat?) -> CGFloat {
        let view = NotesCut(limit: limit) { Color.clear.frame(height: notes) }
        return UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: 300, height: 5000)).height
    }

    func testOnlyLongNotesAreCut() {
        XCTAssertEqual(height(of: 80, limit: 200), 80, accuracy: 1)
        XCTAssertEqual(height(of: 250, limit: 200), 250, accuracy: 1, "a little longer")
        XCTAssertEqual(height(of: 900, limit: 200), 200, accuracy: 1)
        XCTAssertEqual(height(of: 900, limit: nil), 900, accuracy: 1, "opened")
    }

    /// Typing in cut notes opens them, and they stay open for the next look.
    func testTheFieldTellsWhenTheTypingStarts() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let field = NotesTextView()
        var starts = 0
        field.onBegin = { starts += 1 }
        window.addSubview(field)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        XCTAssertTrue(field.becomeFirstResponder())
        XCTAssertEqual(starts, 1)
    }
}

final class BarShrinkTests: XCTestCase {
    private func small(_ offsets: [CGFloat], end: CGFloat = 1000, top: CGFloat = 0) -> Bool {
        var shrink = BarShrink()
        for offset in offsets { shrink.scroll(to: .init(offset: offset, top: top, end: end)) }
        return shrink.isSmall
    }

    func testScrollingDownShrinksTheBarAndUpBringsItBack() {
        XCTAssertFalse(small([0, 8]), "a resting finger")
        XCTAssertFalse(small([0, 40]), "less than the room of the bar")
        XCTAssertTrue(small([0, 40, 90]))
        XCTAssertTrue(small([0, 300, 295]), "a resting finger")
        XCTAssertFalse(small([0, 300, 295, 280]))
        XCTAssertTrue(small([0, 300, 280, 300]), "down again")
        XCTAssertFalse(small([0, 300, 0]), "at the top")
    }

    /// By a tap on the iPad's small title, or to search.
    func testABarBroughtBackByATapStaysUntilTheNextScroll() {
        XCTAssertFalse(small([300, 300, 305]))
        XCTAssertTrue(small([300, 300, 320]))
    }

    func testAListThatFitsKeepsTheBar() {
        XCTAssertFalse(small([0, 40], end: 0))
        XCTAssertFalse(small([0, 40], end: -200))
    }

    /// Else the bar would flicker at the end of the list.
    func testTheBounceAtTheEndAndTheNewEndAreNoScroll() {
        XCTAssertTrue(small([0, 1000, 1080, 1000]))
        var shrink = BarShrink()
        shrink.scroll(to: .init(offset: 0, top: 0, end: 1000))
        shrink.scroll(to: .init(offset: 1000, top: 0, end: 1000))
        shrink.scroll(to: .init(offset: 960, top: 0, end: 960))
        XCTAssertTrue(shrink.isSmall, "the smaller bar moved the end")
    }

    func testAListThatSettlesAtItsEndKeepsTheBarSmall() {
        var shrink = BarShrink()
        shrink.scroll(to: .init(offset: 0, top: 0, end: 300))
        shrink.scroll(to: .init(offset: 300, top: 0, end: 300))
        shrink.scroll(to: .init(offset: 270, top: 0, end: 300), byFinger: false)
        XCTAssertTrue(shrink.isSmall)
        shrink.scroll(to: .init(offset: 255, top: 0, end: 300))
        XCTAssertFalse(shrink.isSmall)
    }

    /// On iPad the bar is at the top, over the list.
    func testTheRoomLeftByABarAtTheTopIsNoScroll() {
        XCTAssertFalse(small([-116, -110], top: -116))
        var shrink = BarShrink()
        shrink.scroll(to: .init(offset: -116, top: -116, end: 1000))
        shrink.scroll(to: .init(offset: -30, top: -116, end: 1000))
        XCTAssertTrue(shrink.isSmall)
        shrink.scroll(to: .init(offset: -45, top: -50, end: 1000))
        XCTAssertTrue(shrink.isSmall, "the bar is gone")
        shrink.scroll(to: .init(offset: -50, top: -50, end: 1000))
        XCTAssertFalse(shrink.isSmall, "at the top")
    }

    /// The app hung: the bar came and went without end.
    func testTheBarSettlesWhereverTheScrollStops() {
        for end in stride(from: CGFloat(-80), through: 200, by: 5) {
            for offset in stride(from: CGFloat(-80), through: end, by: 5) {
                var shrink = BarShrink()
                shrink.scroll(to: .init(offset: -80, top: -80, end: end))
                var changes = 0
                for _ in 0..<20 {
                    let wasSmall = shrink.isSmall
                    shrink.scroll(to: .init(offset: offset, top: wasSmall ? -24 : -80, end: end))
                    if shrink.isSmall != wasSmall { changes += 1 }
                }
                XCTAssertLessThanOrEqual(changes, 1, "at \(offset) of \(end)")
            }
        }
    }
}
