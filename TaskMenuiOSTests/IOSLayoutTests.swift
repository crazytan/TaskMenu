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
