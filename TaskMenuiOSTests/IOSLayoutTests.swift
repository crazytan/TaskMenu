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

    func testDraggingTheDividerKeepsBothPanesUsable() {
        let split = PaneSplit(length: 1000, minFirst: 280, minSecond: 320)
        XCTAssertEqual(split.share(from: 0.4, draggedBy: 100), 0.5, accuracy: 0.001)
        XCTAssertEqual(split.share(from: 0.4, draggedBy: -900), 0.28, accuracy: 0.001)
        XCTAssertEqual(split.share(from: 0.4, draggedBy: 900), 0.68, accuracy: 0.001)
    }

    /// The share kept from a wide window can be too much for a narrow one.
    func testADragStartsWhereTheDividerIs() {
        let split = PaneSplit(length: 800, minFirst: 280, minSecond: 320)
        XCTAssertEqual(split.firstLength(0.68), 480)
        XCTAssertEqual(split.share(from: 0.68, draggedBy: -80), 0.5, accuracy: 0.001)
    }

    func testTheSidebarNeedsRoomBesideTheTasks() {
        func hasRoom(_ width: CGFloat, _ height: CGFloat, lists: Int = 1) -> Bool {
            MainLayout.hasRoomForSidebar(in: CGSize(width: width, height: height), sidebarWidth: 300, listCount: lists)
        }
        XCTAssertTrue(hasRoom(1180, 820))
        XCTAssertFalse(hasRoom(820, 1180), "upright")
        XCTAssertTrue(hasRoom(750, 650), "a small window")
        XCTAssertFalse(hasRoom(750, 650, lists: 2), "a small window with two lists")
        XCTAssertFalse(hasRoom(610, 500), "a tiny one")
        XCTAssertFalse(hasRoom(1024, 1366), "upright, also when wide")
    }

    func testTheDetailsGetAPanelWhereTheListKeepsItsWidth() {
        func hasRoom(_ width: CGFloat, sidebar: CGFloat = 0, lists: Int = 1, in layout: MainLayout = .panes) -> Bool {
            layout.hasRoomForDetailsPanel(
                in: CGSize(width: width, height: 800), sidebarWidth: sidebar, listCount: lists
            )
        }
        XCTAssertTrue(hasRoom(1180, sidebar: 320), "iPad")
        XCTAssertTrue(hasRoom(744), "the smallest iPad, upright")
        XCTAssertTrue(hasRoom(680), "just enough")
        XCTAssertFalse(hasRoom(679))
        XCTAssertFalse(hasRoom(999, sidebar: 320), "a window with the sidebar")
        XCTAssertTrue(hasRoom(999), "the same one without")
        XCTAssertFalse(hasRoom(1366, lists: 2), "two lists")
        XCTAssertFalse(hasRoom(932, in: .pair), "iPhone on its side")
        XCTAssertFalse(hasRoom(1180, in: .stack))
    }

    func testWithoutRoomForBothMinimumsThePanesShrinkAlike() {
        let split = PaneSplit(length: 300, minFirst: 280, minSecond: 320)
        XCTAssertEqual(split.firstLength(0.9), 140)
        XCTAssertEqual(PaneSplit(length: 0, minFirst: 280, minSecond: 320).firstLength(0.5), 0)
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
