import AppKit
import XCTest
@testable import TaskMenu

/// The settings sync in the running app: the hidden list, the views from it,
/// the Sync tab of Settings and the popover's two questions. The first
/// account is `SettingsCloud`.
@MainActor
final class SettingsSyncAppTests: SeveralAccountsTestCase {
    private var cloud: SettingsCloud!
    private var windows: [NSWindow] = []

    override func setUp() async throws {
        try await super.setUp()
        cloud = SettingsCloud()
        try provider.removeAccount("222")
    }

    override func tearDown() async throws {
        windows.forEach { $0.close() }
        windows = []
        cloud = nil
        try await super.tearDown()
    }

    // MARK: Helpers

    private func makeApp(_ defaults: UserDefaults? = nil) -> AppState {
        let defaults: UserDefaults = defaults ?? userDefaults
        return AppState(
            authService: GoogleAuthService(
                keychain: keychain,
                legacyKeychain: InMemoryKeychainService(),
                session: MockURLProtocol.mockSession()
            ),
            api: cloud,
            userDefaults: defaults,
            dueDateNotificationService: TestDueDateNotificationService(),
            widgetSnapshotPublisher: NoOpTaskWidgetSnapshotPublisher(),
            taskCacheStore: cacheStore,
            accountProvider: provider,
            settingsSync: SettingsSync(userDefaults: defaults, saveDelay: .milliseconds(10), secondLookDelay: .zero)
        )
    }

    /// Another device's preferences.
    private func makeDefaults() throws -> UserDefaults {
        let name = "SettingsSyncAppTests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return try XCTUnwrap(UserDefaults(suiteName: name))
    }

    private func restoreBothAccounts() throws {
        keychain = try twoAccountKeychain()
        provider = TestAccountProvider(keychain: keychain, apis: ["222": secondAPI])
    }

    private func turnOn(_ app: AppState) async {
        app.settingsSync.turnOn(accountID: "111")
        await app.settingsSync.sync()
    }

    private func view(_ name: String, lists: [String] = ["a-default"], sort: SavedViewSort = .dueDate) -> SavedView {
        SavedView(
            id: UUID(), name: name, members: [.init(accountID: "111", includesAllLists: false, listIDs: lists)],
            searchText: "", showsCompleted: false, sort: sort, defaultListID: nil
        )
    }

    private func show(_ controller: NSViewController) {
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        windows.append(window)
    }

    private func openSyncPane(_ app: AppState) throws -> NSView {
        let controller = SettingsWindowController(appState: app)
        windows.append(try XCTUnwrap(controller.window))
        controller.select(.sync)
        let content = try XCTUnwrap(controller.window?.contentViewController?.view)
        content.layoutSubtreeIfNeeded()
        return content
    }

    private func all<View: NSView>(_ type: View.Type, in view: NSView) -> [View] {
        ((view as? View).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    private func texts(in view: NSView) -> [String] {
        all(NSTextField.self, in: view).filter { !$0.isHiddenOrHasHiddenAncestor }.map(\.stringValue)
    }

    private func buttonTitles(in view: NSView) -> [String] { all(SettingsButton.self, in: view).map(\.title) }

    private func syncSwitch(in view: NSView) throws -> SettingsSwitch {
        try XCTUnwrap(all(SettingsSwitch.self, in: view).first {
            $0.accessibilityLabel() == "Sync settings between devices"
        })
    }

    // MARK: The list

    func testTheAppHidesTheListWithTheSyncOnOrOff() async throws {
        await turnOn(makeApp(try makeDefaults()))
        await cloud.addList("z-groceries", title: "Groceries")
        let app = makeApp()
        await app.loadTaskLists()

        XCTAssertEqual(app.taskLists.map(\.title), ["My Tasks", "Groceries"])
        XCTAssertFalse(app.settingsSync.isOn)
        XCTAssertEqual(app.settingsSyncAccounts.map(\.id), ["111"])
    }

    func testTheAppHidesAListSavedByAnOlderVersion() {
        cacheStore.save(TaskCacheSnapshot(
            accountEmail: "first@example.com", savedAt: Date(),
            taskLists: [Self.list("a-default", "My Tasks"), Self.list("settings", "TaskMenu settings")],
            tasksByListID: ["a-default": []]
        ))
        XCTAssertEqual(makeApp().taskLists.map(\.title), ["My Tasks"])
    }

    func testAListCannotTakeTheName() async {
        let app = makeApp()
        await app.loadTaskLists()
        let made = await app.createTaskList(title: " TaskMenu settings ")

        XCTAssertNil(made)
        XCTAssertTrue(app.errorMessage?.contains("Choose another name") == true)
        let count = await cloud.lists.count
        XCTAssertEqual(count, 1)
    }

    // MARK: Showing the list

    /// The settings list is the second account's, and not last on Google.
    private func makeAppWithASettingsList(
        notifications: TestDueDateNotificationService = TestDueDateNotificationService()
    ) throws -> AppState {
        secondAPI = ServerTasksAPI(
            taskLists: [
                Self.list("list3", "Projects"), Self.list("settings", "TaskMenu settings"), Self.list("list4", "Team"),
            ],
            tasksByListID: [
                "list3": [Self.task("p1", "Draft plan")],
                "settings": [Self.task("s1", "Settings for all devices"), Self.task("s2", "Notes", position: 1)],
                "list4": [Self.task("m1", "Plan offsite")],
            ]
        )
        try restoreBothAccounts()
        return makeAccountsState(notifications: notifications)
    }

    private let ordinaryIDs = ["list1", "list2", "list3", "list4"]
    private let allIDs = ["list1", "list2", "list3", "list4", "settings"]

    func testTheSwitchShowsTheListLastInItsAccountAndHidesItAgain() async throws {
        let app = try makeAppWithASettingsList()
        await app.loadTaskLists()
        XCTAssertFalse(app.settingsSync.showsList)
        XCTAssertEqual(app.taskLists.map(\.id), ordinaryIDs)

        app.settingsSync.showsList = true
        XCTAssertEqual(app.taskLists.map(\.id), allIDs)
        XCTAssertEqual(app.taskLists.last?.accountID, "222")
        XCTAssertEqual(app.ordinaryLists.map(\.id), ordinaryIDs)
        await app.loadTaskLists()
        XCTAssertEqual(app.taskLists.map(\.id), allIDs)
        await app.selectList("settings")
        await app.waitForTaskCacheSave()

        // From the saved copy, before Google answers.
        let relaunched = makeAccountsState()
        XCTAssertTrue(relaunched.settingsSync.showsList)
        XCTAssertEqual(relaunched.taskLists.map(\.id), allIDs)
        XCTAssertEqual(relaunched.ordinaryLists.map(\.id), ordinaryIDs)

        app.settingsSync.showsList = false
        XCTAssertEqual(app.taskLists.map(\.id), ordinaryIDs)
        XCTAssertEqual(app.primaryPane.selectedListId, "list1")
        XCTAssertFalse(makeAccountsState().settingsSync.showsList)
    }

    func testAShownListStaysOutOfEverythingElse() async throws {
        let notifications = TestDueDateNotificationService()
        let widget = RecordingTaskWidgetSnapshotPublisher()
        widgetPublisher = widget
        let app = try makeAppWithASettingsList(notifications: notifications)
        app.remindsAboutEveryList = true
        app.settingsSync.showsList = true
        app.menuBarCounterMode = .openTasks
        await app.loadTaskLists()
        await app.selectList("settings")
        XCTAssertEqual(app.tasks.map(\.id), ["s1", "s2"])

        XCTAssertNil(app.openTaskCount(ofListID: "settings"))
        await waitUntil { app.pendingTaskCount(for: .openTasks) == 7 }
        XCTAssertEqual(app.pendingTaskCount(for: .openTasks), 7)
        XCTAssertFalse(app.canManageTaskList("settings"))
        XCTAssertFalse(app.canDeleteTaskList("settings"))

        await app.selectList("list3")
        let task = try XCTUnwrap(app.tasks.first)
        XCTAssertEqual(app.moveDestinationLists(for: task, in: app.primaryPane).map(\.id), ["list4"])
        XCTAssertEqual(app.moveDestinationLists(for: [task], in: app.primaryPane).map(\.id), ["list4"])
        await app.moveTask(task, toList: "settings")
        XCTAssertEqual(app.tasks.map(\.id), ["p1"])

        await app.selectView(FixedView.all.id)
        XCTAssertFalse(app.tasks.isEmpty)
        XCTAssertFalse(app.tasks.contains { $0.id == "s1" })

        await app.selectList("settings")
        await app.refreshTasks()
        let reminded = await notifications.syncCalls.map(\.list.id)
        XCTAssertFalse(reminded.isEmpty)
        XCTAssertFalse(reminded.contains("settings"))
        XCTAssertFalse(widget.calls.isEmpty)
        for call in widget.calls {
            switch call {
            case .catalog(_, let listIDs, let defaultListID):
                XCTAssertFalse(listIDs.contains("settings"))
                XCTAssertNotEqual(defaultListID, "settings")
            case .list(let id, _, _, _): XCTAssertNotEqual(id, "settings")
            case .defaultListID(let id): XCTAssertNotEqual(id, "settings")
            case .clear: break
            }
        }
    }

    func testTheSecondPaneNeverOpensOnTheSettingsList() async throws {
        let app = try makeAppWithASettingsList()
        app.settingsSync.showsList = true
        await app.loadTaskLists()
        await app.selectList("list4")
        app.sideBySideListsEnabled = true
        await app.loadTaskLists()
        XCTAssertEqual(app.secondaryPane.selectedListId, "list1")
    }

    /// The editor stays open on the task, and saves through its pane.
    func testAnEditorLeftOpenOnAHiddenListSavesToIt() async throws {
        let app = try makeAppWithASettingsList()
        app.settingsSync.showsList = true
        await app.loadTaskLists()
        await app.selectList("settings")
        let task = try XCTUnwrap(app.tasks.first { $0.id == "s2" })
        app.settingsSync.showsList = false
        XCTAssertEqual(app.primaryPane.selectedListId, "list1")

        var edited = task
        edited.notes = "Typed while hidden"
        let outcome = await app.updateTask(edited, openedAs: task, openedInListID: "settings")
        XCTAssertEqual(outcome, .saved)
        XCTAssertNil(app.errorMessage)
        let saved = await secondAPI.serverTasks(in: "settings")
        XCTAssertEqual(saved.first { $0.id == "s2" }?.notes, "Typed while hidden")
        let otherWrites = await api.writes
        XCTAssertEqual(otherWrites, [])
    }

    func testAnEditInTheListTakesEffectHereByItself() async throws {
        let app = makeApp()
        // An untouched setting is not in the list.
        app.notesPreviewEnabled = false
        await turnOn(app)
        app.settingsSync.showsList = true
        await app.loadTaskLists()
        let listID = try XCTUnwrap(app.taskLists.last?.id)
        await app.selectList(listID)
        let line = "Show notes in the task list: "
        let page = try XCTUnwrap(app.tasks.first { $0.notes?.contains(line + "off") == true })
        var edited = page
        edited.notes = page.notes?.replacingOccurrences(of: line + "off", with: line + "on")
        await app.updateTask(edited, openedAs: page, openedInListID: listID)
        await waitUntil { app.notesPreviewEnabled }
        XCTAssertTrue(app.notesPreviewEnabled)

        // And the other way: a setting changed here shows in the open list.
        app.notesPreviewEnabled = false
        await waitUntil { app.tasks.contains { $0.notes?.contains(line + "off") == true } }
        XCTAssertTrue(app.tasks.contains { $0.notes?.contains(line + "off") == true })
    }

    func testTheSwitchInSettingsFollowsTheList() async throws {
        let app = makeApp()
        let content = try openSyncPane(app)
        let toggle = try XCTUnwrap(all(SettingsSwitch.self, in: content).first {
            $0.accessibilityLabel() == "Show settings list"
        })
        XCTAssertEqual(toggle.state, .off)
        XCTAssertTrue(texts(in: content).contains { $0.hasPrefix("No account has") })

        toggle.performClick(nil)
        XCTAssertTrue(app.settingsSync.showsList)
        await app.loadTaskLists()
        // The list the sync makes appears at once, and goes when it's deleted.
        await turnOn(app)
        XCTAssertEqual(app.taskLists.map(\.title), ["My Tasks", "TaskMenu settings"])
        await waitUntil { !self.texts(in: content).contains { $0.hasPrefix("No account has") } }
        XCTAssertTrue(texts(in: content).contains { $0.hasPrefix("Adds") })
        let isDeleted = await app.settingsSync.deleteList(accountID: "111")
        XCTAssertTrue(isDeleted)
        XCTAssertEqual(app.taskLists.map(\.title), ["My Tasks"])
    }

    // MARK: The settings

    func testAChangeInTheAppIsSavedByItselfAndReachesAnother() async throws {
        let first = makeApp(), second = makeApp(try makeDefaults())
        for app in [first, second] { await turnOn(app) }
        first.notesPreviewEnabled = false
        first.saveView(view("Week"))
        await waitUntil { await self.cloud.notes("View: Week") != nil }
        await waitUntil { !first.settingsSync.hasChangesToSave }
        // Again, to see that the app still watches after the first change.
        first.setTextSize(1.3)
        await waitUntil { await self.cloud.notes("Settings for Macs")?.contains("Text size: 130%") == true }

        await second.refreshTasks()
        await waitUntil { second.savedViews.map(\.name) == ["Week"] }
        XCTAssertFalse(second.notesPreviewEnabled)
        XCTAssertEqual(second.taskTextScale, 1.3)
        XCTAssertEqual(second.savedViews, first.savedViews)
    }

    func testTheSyncGoesOnAfterARelaunch() async {
        let app = makeApp()
        await turnOn(app)
        app.saveView(view("Week"))
        await app.settingsSync.sync()
        let relaunched = makeApp()

        XCTAssertEqual(relaunched.settingsSync.record, app.settingsSync.record)
        XCTAssertEqual(relaunched.savedViews, app.savedViews)
        XCTAssertFalse(relaunched.settingsSync.hasChangesToSave)
    }

    func testSigningOutKeepsTheRecordForTheSameAccount() async {
        let app = makeApp()
        await turnOn(app)
        app.signOut()
        XCTAssertTrue(app.settingsSync.isOn)
        await cloud.forgetWrites()
        await app.settingsSync.sync()
        let writes = await cloud.writes
        XCTAssertEqual(writes, [])
    }

    func testRemovingItsAccountTurnsTheSyncOff() async throws {
        try restoreBothAccounts()
        let app = makeAccountsState()
        await app.loadTaskLists()
        app.settingsSync.turnOn(accountID: "222")
        await app.settingsSync.sync()
        await app.removeAccount("222")

        XCTAssertFalse(app.settingsSync.isOn)
        XCTAssertTrue(app.settingsSync.note?.contains("account was removed") == true)
    }

    // MARK: Views from the list

    func testAViewFromTheListIsInThePickerBelowTheFixedOnes() async throws {
        await cloud.addList("z-groceries", title: "Groceries")
        let app = makeApp()
        await app.loadTaskLists()
        let week = view("Week", lists: ["z-groceries", "a-default"])
        app.saveView(week)
        let page = TaskListAppKitViewController(
            appState: app, pane: app.primaryPane, onOpenSettings: {}, onRequestClose: {}
        )
        show(page)

        let titles = try XCTUnwrap(page.listPickerMenu).items.prefix(6).map(\.title)
        XCTAssertEqual(titles, ["Today", "Scheduled", "All", "Completed", "Week", ""])
        let item = try XCTUnwrap(page.listPickerMenu?.items[4])
        _ = item.target?.perform(try XCTUnwrap(item.action), with: item)
        await waitUntil { app.primaryPane.selectedViewID == week.id }
        await waitUntil { page.quickAddPlaceholder == "Add a task to My Tasks" }
        XCTAssertEqual(page.quickAddPlaceholder, "Add a task to My Tasks", "The first of its lists")
        XCTAssertFalse(page.isQuickAddHidden)
        XCTAssertEqual(app.paneTitle(app.primaryPane), "Week")
    }

    func testAViewShowsTheTasksOfItsListsWithTheirNames() async throws {
        _ = try await cloud.createTask(listId: "a-default", title: "Call Sam", notes: nil, due: nil, parentId: nil)
        await cloud.addList("z-groceries", title: "Groceries")
        _ = try await cloud.createTask(listId: "z-groceries", title: "Buy milk", notes: nil, due: nil, parentId: nil)
        let app = makeApp()
        await app.loadTaskLists()
        let both = view("Both", lists: ["a-default", "z-groceries"], sort: .title)
        app.saveView(both)
        await app.selectView(both.id)

        let roots = app.rootTasks(in: app.primaryPane)
        XCTAssertEqual(roots.map(\.title), ["Buy milk", "Call Sam"])
        XCTAssertEqual(roots.map { app.listTag(for: $0, in: app.primaryPane) }, ["Groceries", "My Tasks"])
        XCTAssertTrue(roots.allSatisfy { app.namesListInRow(of: $0, in: app.primaryPane) })
        XCTAssertEqual(app.openTaskCount(of: both), 2)

        // Changed on another device while it is on screen.
        var changed = both
        changed.members[0].listIDs = ["z-groceries"]
        app.saveView(changed)
        XCTAssertEqual(app.rootTasks(in: app.primaryPane).map(\.title), ["Buy milk"])

        // Deleted on another device.
        app.deleteView(both.id)
        XCTAssertNil(app.primaryPane.selectedViewID)
        XCTAssertEqual(app.primaryPane.selectedListId, "a-default")
        XCTAssertEqual(app.rootTasks(in: app.primaryPane).map(\.title), ["Call Sam"])
    }

    func testAViewWithNoListHereTakesNoTasks() async {
        let app = makeApp()
        await app.loadTaskLists()
        let elsewhere = view("Elsewhere", lists: ["gone"])
        app.saveView(elsewhere)
        await app.selectView(elsewhere.id)
        let page = TaskListAppKitViewController(
            appState: app, pane: app.primaryPane, onOpenSettings: {}, onRequestClose: {}
        )
        show(page)
        XCTAssertTrue(page.isQuickAddHidden)
    }

    /// So an update can change them for everyone who didn't.
    func testWhatNobodyChangedIsNotStoredOrSynced() async {
        let app = makeApp()
        XCTAssertEqual(app.allViews.map(\.name), ["Today", "Scheduled", "All", "Completed"])
        await turnOn(app)
        XCTAssertEqual(app.savedViews, [])
        let titles = await cloud.settingsTasks.map(\.title)
        XCTAssertEqual(titles, ["About this list", "Defaults"])
        XCTAssertEqual(app.untouchedSettings, [
            "notesPreviewEnabled", "markdownNotesEnabled", "menuBarCounter", "reduceTransparency", "textScale"
        ])

        // Chosen, although it is the default.
        app.setTextSize(1)
        await app.settingsSync.sync()
        let notes = await cloud.notes("Settings for Macs")
        XCTAssertEqual(notes, "Text size: 100%")
    }

    func testAChangedFixedViewIsKeptInItsPlaceAndDeletingItBringsTheDefaultBack() async throws {
        let defaults = try makeDefaults()
        let app = makeApp(defaults)
        await app.loadTaskLists()
        var today = FixedView.today.view
        today.name = "My day"
        today.sort = .title
        app.saveView(today)
        await app.selectView(today.id)
        XCTAssertEqual(app.paneTitle(app.primaryPane), "My day")
        // Its headings go by day, which this order no longer does.
        XCTAssertNil(app.viewWithHeadings(in: app.primaryPane))
        XCTAssertEqual(app.addTargetList(in: app.primaryPane)?.title, "My Tasks")

        // As after an update: what was changed stays.
        let next = makeApp(defaults)
        XCTAssertEqual(next.allViews.map(\.name), ["My day", "Scheduled", "All", "Completed"])
        XCTAssertEqual(next.view(withID: today.id)?.sort, .title)

        app.deleteView(today.id)
        XCTAssertEqual(app.primaryPane.selectedViewID, today.id)
        XCTAssertEqual(app.paneTitle(app.primaryPane), "Today")
        XCTAssertEqual(app.viewWithHeadings(in: app.primaryPane), .today)
    }

    // MARK: Settings

    func testTheSwitchDrivesTheSyncAndTheTabFollowsIt() async throws {
        let app = makeApp()
        let content = try openSyncPane(app)
        let toggle = try syncSwitch(in: content)
        XCTAssertTrue(toggle.isEnabled)
        XCTAssertFalse(texts(in: content).contains { $0.hasPrefix("Last synced") })

        toggle.performClick(nil)
        XCTAssertEqual(app.settingsSync.accountID, "111")
        await app.settingsSync.sync()
        await waitUntil { self.texts(in: content).contains { $0.hasPrefix("Last synced") } }
        XCTAssertTrue(texts(in: content).contains { $0.hasPrefix("Last synced") })
        XCTAssertTrue(buttonTitles(in: content).contains("Delete Synced Settings…"))
        XCTAssertFalse(texts(in: content).contains("Keep them in"), "Only with several accounts")

        toggle.performClick(nil)
        XCTAssertFalse(app.settingsSync.isOn)
    }

    func testTheSwitchNeedsASignIn() throws {
        let app = AppState(
            authService: GoogleAuthService(keychain: InMemoryKeychainService(), legacyKeychain: InMemoryKeychainService()),
            api: cloud, userDefaults: userDefaults,
            dueDateNotificationService: TestDueDateNotificationService()
        )
        let content = try openSyncPane(app)
        XCTAssertFalse(try syncSwitch(in: content).isEnabled)
        XCTAssertTrue(texts(in: content).contains("Sign in with Google to turn this on."))
    }

    func testSeveralAccountsChooseWhereTheListIs() async throws {
        try restoreBothAccounts()
        let app = makeAccountsState()
        await app.loadTaskLists()
        let content = try openSyncPane(app)
        try syncSwitch(in: content).performClick(nil)
        await waitUntil { self.texts(in: content).contains("Keep them in") }

        let popUp = try XCTUnwrap(all(SettingsPopUpButton.self, in: content).first)
        XCTAssertEqual(popUp.itemTitles, ["first@example.com", "second@example.com"])
        XCTAssertEqual(popUp.indexOfSelectedItem, 0)
    }

    // MARK: Questions

    func testANewDeviceIsAskedOnceInThePopover() async throws {
        // First launched signed out: that launch is what counts.
        let empty = InMemoryKeychainService()
        _ = AppState(
            authService: GoogleAuthService(keychain: empty, legacyKeychain: InMemoryKeychainService()),
            api: cloud, userDefaults: userDefaults,
            dueDateNotificationService: TestDueDateNotificationService(),
            accountProvider: TestAccountProvider(keychain: empty, apis: [:])
        )
        let app = makeApp()
        show(TaskPopoverViewController(appState: app, onRequestClose: {}))
        await app.loadTaskLists()
        await waitUntil { app.alerts.current != nil }

        let alert = try XCTUnwrap(app.alerts.current)
        XCTAssertEqual(alert.title, "Keep your settings the same on all your devices?")
        XCTAssertEqual(alert.buttons.map(\.title), ["Not Now", "Sync Settings"])
        app.alerts.answer(alert.buttons[1])
        XCTAssertEqual(app.settingsSync.accountID, "111")
        await app.settingsSync.sync()
        XCTAssertNil(app.alerts.current)
    }

    func testADeviceInUseBeforeIsNotAsked() async {
        let app = makeApp()
        await app.loadTaskLists()
        await app.settingsSync.decideIfNew()
        XCTAssertNil(SettingsSyncPresentation.offer(in: app))
    }

    func testTwoViewsWithOneNameAreAskedAboutAndNamedInSettings() async throws {
        let other = makeApp(try makeDefaults())
        other.saveView(view("Week"))
        await turnOn(other)
        let app = makeApp()
        app.saveView(view("Week", sort: .title))
        await app.loadTaskLists()
        show(TaskPopoverViewController(appState: app, onRequestClose: {}))
        let content = try openSyncPane(app)
        await turnOn(app)
        await waitUntil { app.alerts.current != nil }

        let alert = try XCTUnwrap(app.alerts.current)
        XCTAssertEqual(alert.title, "Two views are named “Week”")
        XCTAssertEqual(alert.buttons.map(\.title), ["Keep This Device’s", "Keep the Synced One", "Keep Both", "Later"])
        app.alerts.cancel()
        await app.settingsSync.sync()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(app.alerts.current, "Later is asked once")
        XCTAssertTrue(buttonTitles(in: content).contains("Choose…"))

        app.settingsSync.settle(try XCTUnwrap(app.settingsSync.viewClashes.first), .synced)
        await app.settingsSync.sync()
        await waitUntil { !self.buttonTitles(in: content).contains("Choose…") }
        XCTAssertFalse(buttonTitles(in: content).contains("Choose…"))
        XCTAssertEqual(app.savedViews, other.savedViews)
    }

    func testTheQuestionSaysWhatEachViewShows() async throws {
        let app = makeApp()
        await app.loadTaskLists()
        let first = view("Week")
        var second = view("Week")
        func question() throws -> SettingsSyncPresentation.ClashQuestion {
            let values = [first, second].map { SettingsText.syncValues(of: AppSettings(views: [$0])) }
            let clash = try XCTUnwrap(SettingsSyncViewClash.find(base: [:], local: values[0], remote: values[1]).first)
            return SettingsSyncPresentation.question(about: clash, in: app)
        }
        XCTAssertTrue(try question().message.hasPrefix("Both show the same: 1 list, sorted by scheduled date."))
        second.sort = .title
        XCTAssertTrue(try question().message.hasPrefix("""
            This device’s: 1 list, sorted by scheduled date.
            The synced one: 1 list, sorted by title.
            """))
    }
}
