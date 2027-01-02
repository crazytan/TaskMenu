import AppKit
import XCTest
@testable import TaskMenu

/// Accounts' short names, colors and icons: "111" is first@example.com,
/// "222" is second@example.com.
@MainActor
final class AccountAppearanceTests: SeveralAccountsTestCase {
    private var controller: SettingsWindowController?

    override func tearDown() async throws {
        controller?.window?.close()
        controller = nil
        try await super.tearDown()
    }

    private var saved: [String: AccountAppearance] { AccountAppearanceStore.load(from: userDefaults) }

    // MARK: Presets

    func testThePaletteHasEightDistinctColors() {
        XCTAssertEqual(AccountPalette.colors.count, 8)
        XCTAssertEqual(Set(AccountPalette.colors).count, 8)
        for color in AccountPalette.colors {
            XCTAssertEqual(NSColor(accountHex: color)?.accountHex, color)
        }
    }

    func testTheNextColorIsTheFirstUnused() {
        let colors = AccountPalette.colors
        XCTAssertEqual(AccountPalette.nextColor(used: []), colors[0])
        XCTAssertEqual(AccountPalette.nextColor(used: [colors[0], colors[2]]), colors[1])
        XCTAssertEqual(AccountPalette.nextColor(used: colors), colors[0], "Starts over once all are taken")
    }

    func testThereAreTwelveIconsStartingWithAPerson() {
        XCTAssertEqual(AccountIcon.presets.count, 12)
        XCTAssertEqual(AccountIcon.presets.first, AccountIcon.defaultName)
        for name in AccountIcon.presets {
            XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
            XCTAssertFalse(AccountIcon.label(name).contains("."), name)
        }
        XCTAssertEqual(AccountIcon.resolved("not.a.preset"), "person")
    }

    func testShortNamesAreTrimmedAndCutToTwelve() {
        XCTAssertEqual(AccountShortName.normalized("  Work "), "Work")
        XCTAssertEqual(AccountShortName.normalized("A name far too long"), "A name far t")
        XCTAssertNil(AccountShortName.normalized("   "))
    }

    // MARK: Saving

    func testEachAccountStartsWithItsOwnColorAndAPerson() async {
        let state = await makeLoadedState()

        XCTAssertEqual(state.accounts.map(\.colorHex), Array(AccountPalette.colors.prefix(2)))
        XCTAssertEqual(state.accounts.map(\.iconName), ["person", "person"])
        XCTAssertEqual(state.accounts.map(\.displayName), ["first@example.com", "second@example.com"])
        XCTAssertEqual(saved.count, 2, "Saved, so colors don't shift as accounts come and go")
    }

    func testChoicesAreKeptForTheNextLaunch() async {
        let state = await makeLoadedState()

        state.setAccountShortName("  Work  ", for: "222")
        state.setAccountColor("#ff375f", for: "222")
        state.setAccountIcon("briefcase", for: "222")

        for state in [state, makeAccountsState()] {
            XCTAssertEqual(state.accounts.last?.displayName, "Work")
            XCTAssertEqual(state.accounts.last?.email, "second@example.com")
            XCTAssertEqual(state.accounts.last?.colorHex, "#FF375F")
            XCTAssertEqual(state.accounts.last?.iconName, "briefcase")
            XCTAssertEqual(state.accounts.first?.displayName, "first@example.com")
        }

        state.setAccountShortName(" ", for: "222")
        XCTAssertEqual(state.accounts.last?.displayName, "second@example.com")
    }

    func testASingleAccountHasNoLook() async throws {
        try provider.removeAccount("222")
        let state = await makeLoadedState()

        state.setAccountShortName("Work", for: "111")

        XCTAssertEqual(state.accounts.map(\.displayName), ["first@example.com"])
        XCTAssertEqual(state.accounts.map(\.colorHex), [nil])
        XCTAssertNil(userDefaults.object(forKey: Constants.UserDefaults.accountAppearancesKey))
    }

    func testRemovingAnAccountForgetsItsLookAndHidesTheOthers() async {
        let state = await makeLoadedState()
        state.setAccountShortName("Home", for: "111")
        state.setAccountShortName("Work", for: "222")

        await state.removeAccount("222")

        XCTAssertEqual(Array(saved.keys), ["111"])
        XCTAssertEqual(state.accounts.map(\.displayName), ["first@example.com"])
    }

    func testSigningOutForgetsEveryLook() async {
        let state = await makeLoadedState()
        state.setAccountShortName("Work", for: "222")

        state.signOut()

        XCTAssertNil(userDefaults.object(forKey: Constants.UserDefaults.accountAppearancesKey))
    }

    func testAnExpiredSignInKeepsItsLook() async {
        let state = await makeLoadedState()
        state.setAccountShortName("Work", for: "222")

        await expireSecondAccount(state)

        XCTAssertEqual(state.accounts.last?.needsSignIn, true)
        XCTAssertEqual(state.accounts.last?.displayName, "Work")
    }

    // MARK: List picker

    func testThePickerShowsIconsAndShortNames() async throws {
        let state = await makeLoadedState()
        state.setAccountShortName("Office", for: "222")

        let items = try pickerItems(state)

        let header = try XCTUnwrap(items.first { $0.title == "Office" })
        XCTAssertNotNil(header.image)
        XCTAssertEqual(header.toolTip, "second@example.com")
        let newList = try XCTUnwrap(items.first { $0.title == "New List in Office…" })
        XCTAssertNotNil(newList.image)
        XCTAssertEqual(newList.toolTip, "second@example.com")
        XCTAssertNotNil(items.first { $0.title == "first@example.com" }?.image)
        let list = try XCTUnwrap(items.first { $0.title == "Projects" })
        XCTAssertNil(list.image)
        XCTAssertEqual(list.indentationLevel, 1, "In line with the account's name")
        XCTAssertEqual(
            TaskListPickerSection.newListPlaceholder(accountID: "222", accounts: state.accounts), "List in Office"
        )
    }

    func testThePickerOfASingleAccountHasNoIcons() async throws {
        try provider.removeAccount("222")
        let state = await makeLoadedState()

        let items = try pickerItems(state)

        XCTAssertNil(items.first { $0.title == "first@example.com" })
        XCTAssertNil(try XCTUnwrap(items.first { $0.title == "New List…" }).image)
        XCTAssertEqual(items.map(\.indentationLevel).max(), 0)
    }

    private func pickerItems(_ state: AppState) throws -> [NSMenuItem] {
        let header = TaskListHeaderView()
        header.render(
            listTitle: "Inbox", taskLists: state.taskLists, selectedListID: "list1", sortOrder: .myOrder,
            isLoading: false, accounts: state.accounts
        )
        return try XCTUnwrap(header.listPickerMenu?.items)
    }

    // MARK: Settings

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

    private func nameFields(in content: NSView) -> [NSTextField] {
        views(of: NSTextField.self, in: content).filter { $0.placeholderString == "Short name" }
    }

    func testSettingsChangesTheLookAndKeepsItsControls() async throws {
        let state = await makeLoadedState()
        let content = try openAccountPane(state)
        let fields = nameFields(in: content)
        let wells = views(of: NSColorWell.self, in: content)
        let icons = views(of: AccountIconButton.self, in: content)
        XCTAssertEqual([fields.count, wells.count, icons.count], [2, 2, 2])

        fields[1].stringValue = "  A name far too long"
        fields[1].sendAction(fields[1].action, to: fields[1].target)
        XCTAssertFalse(wells[1].supportsAlpha, "Opacity isn't saved")
        wells[1].color = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        wells[1].sendAction(wells[1].action, to: wells[1].target)
        let grid = icons[1].makePresetGrid()
        XCTAssertEqual(grid.presetButtons.compactMap(\.identifier?.rawValue), AccountIcon.presets)
        grid.presetButtons[1].performClick(nil)
        await waitUntil { icons[1].iconName == "briefcase" }

        XCTAssertEqual(fields[1].stringValue, "A name far t")
        XCTAssertEqual(state.accounts.last?.shortName, "A name far t")
        XCTAssertEqual(state.accounts.last?.colorHex, "#FF0000")
        XCTAssertEqual(state.accounts.last?.iconName, "briefcase")
        XCTAssertTrue(views(of: NSColorWell.self, in: content).last === wells[1], "The color panel is still its own")
        let titles = views(of: SettingsRowView.self, in: content).map(\.title)
        XCTAssertTrue(titles.contains("second@example.com"), "Settings goes on naming the account itself")
    }

    func testANameBeingTypedIsSavedWhenTheRowsChange() async throws {
        let state = await makeLoadedState()
        let content = try openAccountPane(state)
        let field = try XCTUnwrap(nameFields(in: content).last)
        XCTAssertTrue(try XCTUnwrap(content.window).makeFirstResponder(field))
        try XCTUnwrap(field.currentEditor()).insertText("Work")

        state.setDefaultAccount("222")
        await waitUntil { state.accounts.last?.shortName != nil }

        XCTAssertEqual(state.accounts.last?.shortName, "Work")
        await waitUntil { self.nameFields(in: content).last !== field }
        XCTAssertEqual(nameFields(in: content).last?.stringValue, "Work")
    }

    func testSettingsOffersNoLookForASingleAccount() async throws {
        try provider.removeAccount("222")
        let content = try openAccountPane(await makeLoadedState())

        XCTAssertTrue(nameFields(in: content).isEmpty)
        XCTAssertTrue(views(of: AccountIconButton.self, in: content).isEmpty)
    }
}
