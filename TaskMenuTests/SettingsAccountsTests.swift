import AppKit
import XCTest
@testable import TaskMenu

/// Settings > Account with several accounts.
@MainActor
final class SettingsAccountsTests: SeveralAccountsTestCase {
    private var controller: SettingsWindowController?

    override func tearDown() async throws {
        controller?.window?.close()
        controller = nil
        try await super.tearDown()
    }

    private func openAccountPane(_ state: AppState) throws -> NSView {
        let controller = SettingsWindowController(appState: state)
        self.controller = controller
        controller.select(.account)
        let content = try XCTUnwrap(controller.window?.contentViewController?.view)
        content.layoutSubtreeIfNeeded()
        return content
    }

    private func views<View: NSView>(of type: View.Type, in view: NSView) -> [View] {
        ((view as? View).map { [$0] } ?? []) + view.subviews.flatMap { views(of: type, in: $0) }
    }

    private func isShown(_ view: NSView) -> Bool { !view.isHiddenOrHasHiddenAncestor }

    private func rowTitles(in content: NSView) -> [String] {
        views(of: SettingsRowView.self, in: content).filter(isShown).map(\.title)
    }

    func testEveryAccountHasARowThatFits() async throws {
        let content = try openAccountPane(await makeLoadedState())

        let titles = rowTitles(in: content)
        XCTAssertEqual(
            titles,
            ["first@example.com", "second@example.com", "Add another Google account", "Disconnect all accounts"]
        )
        for row in views(of: SettingsRowView.self, in: content).filter(isShown) {
            let frame = row.convert(row.bounds, to: content)
            XCTAssertTrue(content.bounds.contains(frame), "\(row.title) is cut off")
        }
    }

    func testAnAccountsRowHasItsWholeEmailAsToolTip() async throws {
        let content = try openAccountPane(await makeLoadedState())

        let toolTips = views(of: SettingsRowView.self, in: content).filter(isShown).compactMap(\.titleToolTip)

        XCTAssertEqual(toolTips, ["first@example.com", "second@example.com"])
    }

    func testRemovingBackToOneAccountShowsTheSingleRow() async throws {
        let state = await makeLoadedState()
        let content = try openAccountPane(state)

        await state.removeAccount("222")
        await waitUntil { self.rowTitles(in: content).contains("second@example.com") == false }

        XCTAssertEqual(rowTitles(in: content), ["first@example.com", "Add another Google account"])
    }

    func testOneAccountOffersToAddAnother() async throws {
        try provider.removeAccount("222")
        let content = try openAccountPane(await makeLoadedState())

        XCTAssertEqual(rowTitles(in: content), ["first@example.com", "Add another Google account"])
    }

    func testAnExpiredAccountOffersToSignInAgain() async throws {
        let state = await makeLoadedState()
        await expireSecondAccount(state)
        let content = try openAccountPane(state)

        let buttons = views(of: SettingsButton.self, in: content).filter(isShown).map(\.title)

        XCTAssertEqual(buttons.filter { $0 == "Sign In Again…" }.count, 1)
    }

    func testActionsMenuMovesAnAccount() async throws {
        let state = await makeLoadedState()
        let content = try openAccountPane(state)
        let menu = try XCTUnwrap(views(of: SettingsActionsMenuButton.self, in: content).last?.menu)
        XCTAssertEqual(menu.items.map(\.title), ["", "Make Default", "Move Up", "Move Down", "", "Remove…"])
        XCTAssertFalse(try XCTUnwrap(menu.item(withTitle: "Move Down")).isEnabled)

        menu.performActionForItem(at: menu.indexOfItem(withTitle: "Move Up"))

        XCTAssertEqual(state.accounts.map(\.id), ["222", "111"])
    }

    func testDropIndexAccountsForTheRowLeaving() {
        XCTAssertEqual(SettingsAccountsListView.destinationIndex(from: 0, droppedAboveRow: 2), 1)
        XCTAssertEqual(SettingsAccountsListView.destinationIndex(from: 2, droppedAboveRow: 0), 0)
        XCTAssertEqual(SettingsAccountsListView.destinationIndex(from: 1, droppedAboveRow: 1), 1)
    }

    func testARowDroppedOntoAnotherTakesItsPlace() {
        for from in 0..<3 {
            for row in 0..<3 {
                let above = SettingsAccountsListView.dropRow(from: from, ontoRow: row)
                XCTAssertEqual(SettingsAccountsListView.destinationIndex(from: from, droppedAboveRow: above), row)
            }
        }
    }

    func testRemovalNamesWhatWouldBeLost() {
        XCTAssertFalse(AccountRemovalPresentation.message(unsyncedChangeCount: 0).contains("lost"))
        XCTAssertTrue(AccountRemovalPresentation.message(unsyncedChangeCount: 1).hasPrefix("1 change to it hasn’t"))
        XCTAssertTrue(AccountRemovalPresentation.message(unsyncedChangeCount: 3).hasPrefix("3 changes to it haven’t"))
    }
}
