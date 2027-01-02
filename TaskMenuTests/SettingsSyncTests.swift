@testable import TaskMenu
import XCTest

/// Google Tasks for the settings sync: one account that several devices
/// use, answering 404 for what is gone.
actor SettingsCloud: TasksAPIProtocol {
    private(set) var lists = [TaskList(id: "a-default", title: "My Tasks", selfLink: nil, updated: nil)]
    private var tasks: [String: [TaskItem]] = ["a-default": []]
    private(set) var writes: [String] = []
    private var nextID = 0
    private var isOffline = false
    private var writesLeft: Int?

    func setOffline(_ value: Bool) { isOffline = value }
    /// The connection drops after that many more writes.
    func dropConnection(afterWrites count: Int?) { writesLeft = count }
    func forgetWrites() { writes = [] }

    private(set) var reads = 0
    /// Requests wait until `resume()`.
    private var isPaused = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    var isHoldingARequest: Bool { !waiting.isEmpty }
    func pause() { isPaused = true }
    func resume() {
        isPaused = false
        waiting.forEach { $0.resume() }
        waiting = []
    }
    private func hold() async {
        if isPaused { await withCheckedContinuation { waiting.append($0) } }
    }
    /// The next listings lack this task, as when Google lags.
    private var unlisted: (title: String, times: Int)?
    func leaveOut(_ title: String, times: Int) { unlisted = (title, times) }

    private func read() throws {
        reads += 1
        if isOffline { throw APIError.networkError(URLError(.notConnectedToInternet)) }
    }

    private func write(_ name: String) throws {
        try read()
        if let left = writesLeft {
            guard left > 0 else { throw APIError.networkError(URLError(.networkConnectionLost)) }
            writesLeft = left - 1
        }
        writes.append(name)
    }

    private func newID(_ kind: String) -> String {
        nextID += 1
        return String(format: "%@-%03d", kind, nextID)
    }

    /// What another device does in the middle of a sync, once.
    private var afterRead: (@Sendable () async -> Void)?
    private var afterWrite: (@Sendable () async -> Void)?
    func afterNextRead(_ action: @escaping @Sendable () async -> Void) { afterRead = action }
    func afterNextWrite(_ action: @escaping @Sendable () async -> Void) { afterWrite = action }

    // By hand, in Google's own app.
    var settingsLists: [TaskList] { lists.filter { $0.title == "TaskMenu settings" } }
    var settingsTasks: [TaskItem] { settingsLists.first.flatMap { tasks[$0.id] } ?? [] }

    func notes(_ title: String) -> String? { settingsTasks.first { $0.title == title }?.notes }

    func edit(_ title: String, _ change: @Sendable (inout TaskItem) -> Void) {
        guard let list = settingsLists.first?.id, let index = tasks[list]?.firstIndex(where: { $0.title == title })
        else { return XCTFail("No task \(title)") }
        change(&tasks[list]![index])
    }

    func replace(_ text: String, with new: String, in title: String) {
        edit(title) { $0.notes = $0.notes?.replacingOccurrences(of: text, with: new) }
    }

    func remove(_ title: String) {
        guard let list = settingsLists.first?.id else { return }
        tasks[list]?.removeAll { $0.title == title }
    }

    func add(_ title: String, notes: String, id: String? = nil) {
        guard let list = settingsLists.first?.id else { return }
        tasks[list]?.insert(Self.task(id ?? newID("hand"), title, notes), at: 0)
    }

    func removeSettingsList() {
        for list in settingsLists { tasks[list.id] = nil }
        lists.removeAll { $0.title == "TaskMenu settings" }
    }

    func addList(_ id: String, title: String) {
        lists.append(TaskList(id: id, title: title, selfLink: nil, updated: nil))
        tasks[id] = []
    }

    func renameSettingsList(to title: String) {
        guard let index = lists.firstIndex(where: { $0.title == "TaskMenu settings" }) else { return }
        lists[index].title = title
    }

    private static func task(_ id: String, _ title: String, _ notes: String?) -> TaskItem {
        TaskItem(
            id: id, title: title, notes: notes, status: .needsAction, due: nil,
            selfLink: nil, parent: nil, position: nil, updated: nil
        )
    }

    // Google's side.
    func listTaskLists() async throws -> [TaskList] {
        try read()
        return lists
    }

    func createTaskList(title: String) async throws -> TaskList {
        try write("createList")
        let list = TaskList(id: newID("list"), title: title, selfLink: nil, updated: nil)
        lists.append(list)
        tasks[list.id] = []
        return list
    }

    func renameTaskList(listId: String, title: String) async throws -> TaskList {
        try write("renameList")
        guard let index = lists.firstIndex(where: { $0.id == listId }) else { throw APIError.serverError(404, nil) }
        lists[index].title = title
        return lists[index]
    }

    func deleteTaskList(listId: String) async throws {
        try write("deleteList")
        guard tasks[listId] != nil else { throw APIError.serverError(404, nil) }
        lists.removeAll { $0.id == listId }
        tasks[listId] = nil
    }

    func listTasks(listId: String, showCompleted: Bool, showHidden: Bool) async throws -> [TaskItem] {
        try read()
        guard let found = tasks[listId] else { throw APIError.serverError(404, nil) }
        if let (title, times) = unlisted, times > 0, listId != "a-default" {
            unlisted = (title, times - 1)
            return found.filter { $0.title != title }
        }
        if let action = afterRead, listId != "a-default" {
            afterRead = nil
            await action()
        }
        return found
    }

    func createTask(listId: String, title: String, notes: String?, due: String?, parentId: String?) async throws -> TaskItem {
        await hold()
        try write("create \(title)")
        guard tasks[listId] != nil else { throw APIError.serverError(404, nil) }
        XCTAssertLessThanOrEqual(notes?.utf16.count ?? 0, 8192)
        let task = Self.task(newID("task"), title, notes)
        tasks[listId]?.insert(task, at: 0)
        await wrote()
        return task
    }

    func updateTask(listId: String, taskId: String, task: TaskItem) async throws -> TaskItem {
        try write("update \(task.title)")
        guard let index = tasks[listId]?.firstIndex(where: { $0.id == taskId }) else { throw APIError.serverError(404, nil) }
        XCTAssertLessThanOrEqual(task.notes?.utf16.count ?? 0, 8192)
        tasks[listId]?[index] = task
        await wrote()
        return task
    }

    private func wrote() async {
        guard let action = afterWrite else { return }
        afterWrite = nil
        await action()
    }

    func deleteTask(listId: String, taskId: String) async throws {
        try write("delete")
        guard tasks[listId]?.contains(where: { $0.id == taskId }) == true else { throw APIError.serverError(404, nil) }
        tasks[listId]?.removeAll { $0.id == taskId }
    }

    func moveTask(
        listId: String, taskId: String, parentId: String?, previousTaskId: String?, destinationListId: String?
    ) async throws -> TaskItem {
        throw APIError.serverError(500, nil)
    }
}

/// One device's settings, and its sync.
@MainActor
private final class Device: SettingsSyncHost {
    var settings = AppSettings(
        notesPreviewEnabled: true, markdownNotesEnabled: true, menuBarCounter: .off, reduceTransparency: false,
        textScale: 1
    )
    var settingsNames = SettingsNames()
    var canReachGoogleForSettings = true
    var hasAccount = true
    let sync: SettingsSync
    private let cloud: SettingsCloud
    private let suiteName = "SettingsSyncTests.\(UUID().uuidString)"

    init(_ cloud: SettingsCloud) {
        self.cloud = cloud
        sync = SettingsSync(
            userDefaults: UserDefaults(suiteName: suiteName)!, saveDelay: .seconds(60), secondLookDelay: .zero,
            now: { Date(timeIntervalSince1970: 1_800_000_000) }
        )
        sync.host = self
    }

    deinit { UserDefaults().removePersistentDomain(forName: suiteName) }

    var currentAppSettings: AppSettings { settings }

    /// Never set here; the tests that need it say so.
    var neverSet: Set<String> = []
    var untouchedSettings: Set<String> {
        let now = SettingsText.syncValues(of: settings), comesWith = SettingsText.syncValues(of: SettingsDefaults.settings)
        return updatedDefaults.union(neverSet.filter { now["setting/\($0)"] == comesWith["setting/\($0)"] })
    }
    /// Never set, and with a value an update brought.
    var updatedDefaults: Set<String> = []

    /// Accounts with a cloud of their own; any other uses `cloud`.
    var otherAccounts: [String: SettingsCloud] = [:]
    var settingsSyncAccountIDs = ["100"]

    func settingsSyncAPI(forAccountID accountID: String) -> (any TasksAPIProtocol)? {
        hasAccount ? otherAccounts[accountID] ?? cloud : nil
    }

    func applyAppSettings(_ new: AppSettings) {
        for field in SettingsText.fields {
            if let value = field.write(new) {
                _ = field.read(value, &settings)
                neverSet.remove(field.key)
                updatedDefaults.remove(field.key)
            }
        }
        for view in new.views ?? [] { save(view) }
    }

    func deleteView(_ id: UUID) { settings.views?.removeAll { $0.id == id } }

    func save(_ view: SavedView) {
        var views = settings.views ?? []
        if let index = views.firstIndex(where: { $0.id == view.id }) { views[index] = view } else { views.append(view) }
        settings.views = views
    }

    func change(_ name: String, _ change: (inout SavedView) -> Void) {
        guard var view = view(name) else { return XCTFail("No view \(name)") }
        change(&view)
        save(view)
    }

    func view(_ name: String) -> SavedView? { settings.views?.first { $0.name == name } }
    var viewNames: [String] { (settings.views ?? []).map(\.name).sorted() }

    func turnOn() async {
        sync.turnOn(accountID: "100")
        await sync.sync()
    }
}

@MainActor
final class SettingsSyncTests: XCTestCase {
    private var cloud: SettingsCloud!
    private var mac: Device!
    private var other: Device!

    override func setUp() async throws {
        cloud = SettingsCloud()
        mac = Device(cloud)
        other = Device(cloud)
    }

    private func view(_ name: String, lists: [String] = ["l1"]) -> SavedView {
        SavedView(
            id: UUID(), name: name, members: [.init(accountID: "100", includesAllLists: false, listIDs: lists)],
            searchText: "", showsCompleted: false, sort: .dueDate, defaultListID: nil
        )
    }

    private func bothOn() async {
        await mac.turnOn()
        await other.turnOn()
        await mac.sync.sync()
        XCTAssertNil(mac.sync.problem)
        XCTAssertNil(other.sync.problem)
    }

    /// No device has anything left to say.
    private func assertQuiet(file: StaticString = #filePath, line: UInt = #line) async {
        await cloud.forgetWrites()
        await mac.sync.sync()
        await other.sync.sync()
        let writes = await cloud.writes
        XCTAssertEqual(writes, [], file: file, line: line)
        XCTAssertFalse(mac.sync.hasChangesToSave, file: file, line: line)
        XCTAssertFalse(other.sync.hasChangesToSave, file: file, line: line)
    }

    // MARK: Turning it on

    func testOffByDefaultAsksGoogleNothing() async {
        await mac.sync.sync()
        XCTAssertFalse(mac.sync.isOn)
        let reads = await cloud.reads
        XCTAssertEqual(reads, 0)
    }

    func testJoiningTakesTheSettingsAndAddsItsOwnViews() async {
        mac.save(view("Mac view"))
        mac.settings.notesPreviewEnabled = false
        await mac.turnOn()
        other.save(view("Other view"))
        await other.turnOn()
        await mac.sync.sync()

        XCTAssertEqual(other.settings.notesPreviewEnabled, false)
        XCTAssertEqual(mac.viewNames, ["Mac view", "Other view"])
        XCTAssertEqual(other.viewNames, ["Mac view", "Other view"])
        await assertQuiet()
    }

    func testTwoDevicesThatStartedTogetherEndOnOneList() async {
        mac.save(view("Mac view"))
        await mac.turnOn()
        // The other device made its own list at the same moment.
        await cloud.renameSettingsList(to: "hidden for now")
        other.save(view("Other view"))
        await other.turnOn()
        await cloud.renameSettingsList(to: "TaskMenu settings")
        let before = await cloud.lists.count
        XCTAssertEqual(before, 3)
        await mac.sync.sync()
        for _ in 0..<2 {
            await other.sync.sync()
            await mac.sync.sync()
        }

        let lists = await cloud.settingsLists
        XCTAssertEqual(lists.count, 1)
        XCTAssertEqual(mac.viewNames, ["Mac view", "Other view"])
        XCTAssertEqual(other.viewNames, ["Mac view", "Other view"])
        await assertQuiet()
    }

    // MARK: Changes

    func testDifferentSettingsChangedOnTwoDevicesAreBothKept() async {
        await bothOn()
        mac.settings.notesPreviewEnabled = false
        other.settings.markdownNotesEnabled = false
        XCTAssertTrue(mac.sync.hasChangesToSave)
        await mac.sync.sync()
        await other.sync.sync()
        await mac.sync.sync()

        for device in [mac!, other!] {
            XCTAssertEqual(device.settings.notesPreviewEnabled, false)
            XCTAssertEqual(device.settings.markdownNotesEnabled, false)
        }
        await assertQuiet()
    }

    // MARK: Deletions

    func testAViewDeletedOnOneDeviceGoesFromTheOther() async {
        mac.save(view("Old"))
        mac.save(view("Kept"))
        await bothOn()
        mac.settings.views?.removeAll { $0.name == "Old" }
        await mac.sync.sync()
        await other.sync.sync()

        XCTAssertEqual(other.viewNames, ["Kept"])
        let task = await cloud.notes("View: Old")
        XCTAssertNil(task)
        await assertQuiet()
    }

    func testAViewChangedAfterItWasDeletedElsewhereStays() async {
        mac.save(view("One"))
        mac.save(view("Two"))
        await bothOn()
        // Deleted here, changed there; the change arrives second, then first.
        mac.settings.views?.removeAll { $0.name == "One" }
        other.change("One") { $0.showsCompleted = true }
        await mac.sync.sync()
        await other.sync.sync()
        await mac.sync.sync()
        XCTAssertEqual(mac.view("One")?.showsCompleted, true)

        mac.settings.views?.removeAll { $0.name == "Two" }
        other.change("Two") { $0.sort = .title }
        await other.sync.sync()
        await mac.sync.sync()
        XCTAssertEqual(mac.view("Two")?.sort, .title)
        await assertQuiet()
    }

    func testAViewsTaskDeletedInGoogleDeletesTheView() async {
        mac.save(view("Old"))
        await bothOn()
        await cloud.remove("View: Old")
        await mac.sync.sync()
        await other.sync.sync()

        XCTAssertEqual(mac.viewNames, [])
        XCTAssertEqual(other.viewNames, [])
        await assertQuiet()
    }

    func testTheListDeletedInGoogleTurnsTheSyncOff() async {
        mac.save(view("Kept"))
        await bothOn()
        await cloud.removeSettingsList()
        await cloud.forgetWrites()
        await mac.sync.sync()
        await other.sync.sync()

        for device in [mac!, other!] {
            XCTAssertFalse(device.sync.isOn)
            XCTAssertTrue(device.sync.note?.contains("was deleted") == true)
            XCTAssertEqual(device.viewNames, ["Kept"])
        }
        let writes = await cloud.writes
        XCTAssertEqual(writes, [])
    }

    func testDeletingTheListFromSettings() async {
        mac.save(view("Kept"))
        await bothOn()
        let isDeleted = await mac.sync.deleteList(accountID: "100")

        XCTAssertTrue(isDeleted)
        XCTAssertFalse(mac.sync.isOn)
        XCTAssertNil(mac.sync.note)
        XCTAssertEqual(mac.viewNames, ["Kept"])
        XCTAssertFalse(SettingsSyncPresentation.canDeleteList(of: "100", in: mac.sync))
        let lists = await cloud.lists.map(\.title)
        XCTAssertEqual(lists, ["My Tasks"])
    }

    func testTurningOffKeepsTheListAndTheSettings() async {
        mac.save(view("Kept"))
        await bothOn()
        mac.sync.turnOff()
        await mac.sync.sync()

        let lists = await cloud.settingsLists
        XCTAssertEqual(lists.count, 1)
        XCTAssertEqual(mac.viewNames, ["Kept"])
        XCTAssertTrue(SettingsSyncPresentation.canDeleteList(of: "100", in: mac.sync))
    }

    // MARK: No connection

    func testChangesWaitForTheConnection() async {
        await bothOn()
        mac.canReachGoogleForSettings = false
        mac.settings.notesPreviewEnabled = false
        await mac.sync.sync()
        XCTAssertEqual(mac.sync.problem, .waitingForConnection)

        mac.canReachGoogleForSettings = true
        await cloud.setOffline(true)
        await mac.sync.sync()
        XCTAssertEqual(mac.sync.problem, .waitingForConnection)
        XCTAssertTrue(mac.sync.hasChangesToSave)

        await cloud.setOffline(false)
        await mac.sync.sync()
        await other.sync.sync()
        XCTAssertNil(mac.sync.problem)
        XCTAssertEqual(other.settings.notesPreviewEnabled, false)
    }

    func testAConnectionLostHalfwayLeavesTheRestForLater() async {
        for name in ["A", "B", "C"] { mac.save(view(name)) }
        // The list and two of its tasks get there.
        await cloud.dropConnection(afterWrites: 3)
        await mac.turnOn()
        XCTAssertEqual(mac.sync.problem, .waitingForConnection)
        XCTAssertEqual(mac.viewNames, ["A", "B", "C"])

        await cloud.dropConnection(afterWrites: nil)
        await mac.sync.sync()
        let titles = await cloud.settingsTasks.map(\.title)
        XCTAssertEqual(titles.filter { $0.hasPrefix("View") }.sorted(), ["View: A", "View: B", "View: C"])
        XCTAssertEqual(titles.count, 7)
        await other.turnOn()
        XCTAssertEqual(other.viewNames, ["A", "B", "C"])
        await assertQuiet()
    }

    func testAnAccountThatNeedsToSignInWaits() async {
        await bothOn()
        mac.hasAccount = false
        await mac.sync.sync()
        XCTAssertEqual(mac.sync.problem, .accountUnavailable)
        XCTAssertTrue(mac.sync.isOn)
    }

    // MARK: Edited by hand

    func testAMistakeInAViewKeepsTheRestOfIt() async {
        mac.save(view("Week", lists: ["l1", "l2"]))
        await bothOn()
        await cloud.replace("Sort: Due date", with: "Sort: Dew date", in: "View: Week")
        await cloud.replace("Show completed: off", with: "Show completed: on", in: "View: Week")
        await mac.sync.sync()

        XCTAssertEqual(mac.view("Week")?.sort, .dueDate)
        XCTAssertEqual(mac.view("Week")?.showsCompleted, true)
        XCTAssertEqual(mac.view("Week")?.members.first?.listIDs, ["l1", "l2"])
        XCTAssertEqual(mac.sync.mistakes.count, 1)
    }

    func testAViewWithoutItsFirstLineStays() async {
        mac.save(view("Week"))
        await bothOn()
        await cloud.replace("View: Week\n", with: "", in: "View: Week")
        await mac.sync.sync()
        XCTAssertEqual(mac.viewNames, ["Week"])
        XCTAssertEqual(mac.sync.mistakes, ["\u{201C}View: Week\u{201D}, its \u{201C}View: name\u{201D} line is missing"])
    }

    func testATickedTaskIsOpenedAgain() async {
        mac.save(view("Week"))
        await bothOn()
        await cloud.edit("View: Week") { $0.status = .completed }
        await cloud.edit("Settings for all devices") { $0.status = .completed }
        await mac.sync.sync()

        let tasks = await cloud.settingsTasks
        XCTAssertTrue(tasks.allSatisfy { !$0.isCompleted })
        XCTAssertEqual(mac.viewNames, ["Week"])
        await assertQuiet()
    }

    func testAViewWrittenByHandGetsOneIDOnEveryDevice() async {
        await bothOn()
        await cloud.add("my new view", notes: "View: Errands\nSort: Title\nList: \u{201C}Shop (id l9, account 100)\u{201D}")
        await mac.sync.sync()
        await other.sync.sync()

        XCTAssertEqual(mac.view("Errands")?.sort, .title)
        XCTAssertEqual(mac.view("Errands")?.id, other.view("Errands")?.id)
        XCTAssertEqual(mac.view("Errands")?.members.first?.listIDs, ["l9"])
        let notes = await cloud.notes("my new view")
        XCTAssertTrue(notes?.contains("ID: \(mac.view("Errands")!.id.uuidString)") == true)
        await assertQuiet()
    }

    /// As "About this list" and "Defaults" say.
    func testTheViewLineGivesAViewItsName() async {
        mac.save(view("Week"))
        await bothOn()
        await cloud.replace("View: Week\n", with: "View: Errands\n", in: "View: Week")
        await syncAll()
        XCTAssertEqual(mac.viewNames, ["Errands"])
        XCTAssertEqual(other.viewNames, ["Errands"])
        await cloud.edit("View: Week") { $0.title = "anything" }
        await syncAll()
        XCTAssertEqual(mac.viewNames, ["Errands"])

        // A default's lines under another name are a new view.
        await cloud.add("copied", notes: "View: My day\nShow: due today\nAll accounts: on\nSort: Due date")
        await syncAll()
        XCTAssertEqual(Set(mac.viewNames), ["Errands", "My day"])
        XCTAssertNil(mac.settings.views?.first { FixedView(id: $0.id) != nil })
        XCTAssertNil(SettingsSyncPresentation.mistakes(of: mac.sync))
    }

    func testACopiedViewIsNamedAsAMistakeAndNothingIsDeleted() async {
        mac.save(view("Week"))
        await bothOn()
        let notes = await cloud.notes("View: Week")!
        let count = await cloud.settingsTasks.count
        await cloud.add("copy", notes: notes.replacingOccurrences(of: "View: Week", with: "View: Copy"), id: "zzz")
        await mac.sync.sync()

        XCTAssertEqual(mac.viewNames, ["Week"])
        XCTAssertTrue(mac.sync.mistakes.first?.contains("same ID") == true)
        let newCount = await cloud.settingsTasks.count
        XCTAssertEqual(newCount, count + 1)
    }

    func testSomeoneElsesTaskInTheListIsLeftAlone() async {
        await bothOn()
        await cloud.add("Buy milk", notes: "two liters")
        await assertQuiet()
        XCTAssertEqual(mac.sync.mistakes, [])
    }

    func testTwoPartsOfOneViewChangedApartAreBothKept() async {
        mac.save(view("Week"))
        await bothOn()
        mac.change("Week") { $0.name = "This week" }
        other.change("Week") { $0.sort = .title }
        await mac.sync.sync()
        await other.sync.sync()
        await mac.sync.sync()
        for device in [mac!, other!] {
            XCTAssertEqual(device.viewNames, ["This week"])
            XCTAssertEqual(device.view("This week")?.sort, .title)
        }
        await assertQuiet()
    }

    func testAnUnreadableLineOfAViewStaysWhenAnotherPartChanges() async {
        mac.save(view("Week"))
        await bothOn()
        await cloud.replace("Sort: Due date", with: "Sort: Priority", in: "View: Week")
        await mac.sync.sync()
        mac.change("Week") { $0.showsCompleted = true }
        await mac.sync.sync()
        var notes = await cloud.notes("View: Week")
        XCTAssertTrue(notes?.contains("Sort: Priority") == true)
        XCTAssertTrue(notes?.contains("Show completed: on") == true)

        mac.change("Week") {
            $0.members = [.init(accountID: "100", includesAllLists: false, listIDs: ["l2", "l3"])]
            $0.sort = .title
        }
        await mac.sync.sync()
        await other.sync.sync()
        notes = await cloud.notes("View: Week")
        XCTAssertEqual(notes?.contains("Priority"), false)
        XCTAssertEqual(other.view("Week"), mac.view("Week"))
        await assertQuiet()
    }

    func testADeviceThatJoinsDoesNotFillInAMissingLine() async {
        mac.settings.markdownNotesEnabled = false
        await mac.turnOn()
        await cloud.replace("\nFormat notes as Markdown: off", with: "", in: "Settings for all devices")
        await mac.sync.sync()
        other.neverSet = Self.allSettings
        await other.turnOn()
        await mac.sync.sync()
        XCTAssertEqual(mac.settings.markdownNotesEnabled, false)
        await assertQuiet()
    }

    func testATaskGoogleDoesNotListYetIsNotADeletedView() async {
        mac.save(view("Week"))
        await mac.turnOn()
        await cloud.leaveOut("View: Week", times: 1)
        await mac.sync.sync()
        XCTAssertEqual(mac.viewNames, ["Week"])
        await assertQuiet()
    }

    func testAListWithOtherTasksIsNotDeleted() async {
        await mac.turnOn()
        await cloud.add("Buy milk", notes: "two liters")
        let isDeleted = await mac.sync.deleteList(accountID: "100")
        XCTAssertFalse(isDeleted)
        XCTAssertTrue(mac.sync.isOn)
        XCTAssertTrue(SettingsSyncPresentation.mistakes(of: mac.sync)?.contains("Not deleted") == true)
        let lists = await cloud.settingsLists
        XCTAssertEqual(lists.count, 1)
    }

    private func assertLeftAlone(
        _ title: String, notes: String, file: StaticString = #filePath, line: UInt = #line
    ) async {
        await bothOn()
        await cloud.add(title, notes: notes)
        await cloud.edit(title) { $0.status = .completed }
        await assertQuiet(file: file, line: line)
        mac.settings.textScale = 1.5
        mac.settings.notesPreviewEnabled = false
        await syncAll()
        let task = await cloud.settingsTasks.first { $0.title == title }
        XCTAssertEqual(task?.notes, notes, file: file, line: line)
        XCTAssertEqual(task?.isCompleted, true, file: file, line: line)

        let isDeleted = await mac.sync.deleteList(accountID: "100")
        XCTAssertFalse(isDeleted, file: file, line: line)
        XCTAssertTrue(mac.sync.deleteError?.contains("Not deleted") == true, file: file, line: line)
        let isThere = await cloud.settingsTasks.contains { $0.title == title }
        XCTAssertTrue(isThere, file: file, line: line)
    }

    func testAnOwnTaskWithAnAccountNumberIsLeftAlone() async {
        await assertLeftAlone("Pay electricity", notes: "Account: 12345")
    }

    func testAnOwnTaskNamedAccountsIsLeftAlone() async {
        await assertLeftAlone("Accounts", notes: "Account: 12345\nName: Bob")
    }

    func testAnOwnTaskWithALineLikeASettingIsLeftAlone() async {
        await assertLeftAlone("Poster for the office", notes: "Text size: 120%")
        XCTAssertEqual(other.settings.textScale, 1.5)
    }

    func testAnOwnTaskWithALineLikeAViewIsLeftAlone() async {
        await assertLeftAlone("Book the hotel", notes: "View: sea\nSearch: near the beach")
        XCTAssertEqual(mac.viewNames, [])
    }

    func testAnOwnTaskThatNamesAFixedViewIsLeftAlone() async {
        await assertLeftAlone("Call the plumber", notes: "View: Today\nbefore noon")
        XCTAssertEqual(mac.viewNames, [])
    }

    func testAnOwnTaskNamedAboutThisListIsLeftAlone() async {
        await mac.turnOn()
        await cloud.add("About this list", notes: "ask Kim what it is for")
        let isDeleted = await mac.sync.deleteList(accountID: "100")
        XCTAssertFalse(isDeleted)
    }

    func testWordsSomeoneAddedToASettingsTaskKeepTheList() async {
        await mac.turnOn()
        await cloud.edit("Settings for Macs") { $0.notes! += "\ncall Kim about the screen" }
        let isDeleted = await mac.sync.deleteList(accountID: "100")
        XCTAssertFalse(isDeleted)
    }

    private func deletesList(withDefaults notes: String? = nil, about: String? = nil) async -> Bool {
        await mac.turnOn()
        if let notes { await cloud.edit("Defaults") { $0.notes = notes } }
        if let about { await cloud.edit("About this list") { $0.notes = about } }
        return await mac.sync.deleteList(accountID: "100")
    }

    func testAListWithTheExplainingTasksCanBeDeleted() async {
        let isDeleted = await deletesList()
        XCTAssertTrue(isDeleted)
    }

    func testAListWithTheFirstTextsOfTheExplainingTasksCanBeDeleted() async {
        let isDeleted = await deletesList(
            withDefaults: "# Version 1\n# TaskMenu writes this task and ignores what it says.\n#\n# View: Today",
            about: "TaskMenu keeps your settings here so they are the same on all your devices. If you delete this "
                + "list, the sync turns off. Your settings and tasks stay."
        )
        XCTAssertTrue(isDeleted)
    }

    func testWordsSomeoneAddedToTheDefaultsTaskKeepTheList() async {
        let isDeleted = await deletesList(withDefaults: SettingsDefaults.taskNotes + "\ncall Kim about the screen")
        XCTAssertFalse(isDeleted)
    }

    func testWordsSomeoneAddedToAboutThisListKeepTheList() async {
        let isDeleted = await deletesList(about: SettingsSyncNotes.about + "\ncall Kim about the screen")
        XCTAssertFalse(isDeleted)
    }

    func testAListWithViewsByHandAndANewerVersionsLinesCanBeDeleted() async {
        mac.save(view("Week"))
        await bothOn()
        await cloud.add("my new view", notes: "View: Errands\nList: Shop (id l9, account 100)")
        await cloud.edit("View: Week") { $0.notes! += "\nGroup by: account" }
        await syncAll()
        let isDeleted = await mac.sync.deleteList(accountID: "100")
        XCTAssertTrue(isDeleted)
    }

    // MARK: Two devices saving at the same moment

    func testAChangeSavedElsewhereRightBeforeWritingIsKept() async {
        await bothOn()
        mac.settings.notesPreviewEnabled = false
        let cloud = cloud!
        await cloud.afterNextRead {
            await cloud.replace("Markdown: on", with: "Markdown: off", in: "Settings for all devices")
        }
        await mac.sync.sync()
        let notes = await cloud.notes("Settings for all devices")
        XCTAssertEqual(notes, "Show notes in the task list: off\nFormat notes as Markdown: off")
        XCTAssertEqual(mac.settings.markdownNotesEnabled, false)
        await syncAll()
        XCTAssertEqual(other.settings.notesPreviewEnabled, false)
        await assertQuiet()
    }

    func testAChangeAnotherDeviceWroteOverIsWrittenAgain() async {
        await bothOn()
        mac.settings.notesPreviewEnabled = false
        let cloud = cloud!
        // It had read the task before this device wrote.
        await cloud.afterNextWrite {
            await cloud.edit("Settings for all devices") {
                $0.notes = "Show notes in the task list: on\nFormat notes as Markdown: off"
            }
        }
        await mac.sync.sync()
        let notes = await cloud.notes("Settings for all devices")
        XCTAssertEqual(notes, "Show notes in the task list: off\nFormat notes as Markdown: off")
        XCTAssertEqual(mac.settings.notesPreviewEnabled, false)
        XCTAssertEqual(mac.settings.markdownNotesEnabled, false)
        await syncAll()
        await assertQuiet()
    }

    func testOfOneSettingChangedOnTwoDevicesAtOnceTheLastCounts() async {
        await bothOn()
        mac.settings.textScale = 1.15
        let cloud = cloud!
        await cloud.afterNextWrite { await cloud.replace("115%", with: "150%", in: "Settings for Macs") }
        await mac.sync.sync()
        await syncAll()
        XCTAssertEqual(mac.settings.textScale, 1.5)
        XCTAssertEqual(other.settings.textScale, 1.5)
        await assertQuiet()
    }

    func testTwoPartsOfAViewSavedAtOnceAreBothKept() async {
        mac.save(view("Week"))
        await bothOn()
        mac.change("Week") { $0.sort = .title }
        let cloud = cloud!
        let old = await cloud.notes("View: Week")!
        await cloud.afterNextWrite {
            await cloud.edit("View: Week") {
                $0.notes = old.replacingOccurrences(of: "Show completed: off", with: "Show completed: on")
            }
        }
        await mac.sync.sync()
        await syncAll()
        for device in [mac!, other!] {
            XCTAssertEqual(device.view("Week")?.sort, .title)
            XCTAssertEqual(device.view("Week")?.showsCompleted, true)
        }
        await assertQuiet()
    }

    func testTheFirstSettingsTaskMadeOnTwoDevicesAtOnceHasBothChanges() async {
        for device in [mac!, other!] { device.neverSet = Self.allSettings }
        await bothOn()
        mac.neverSet.remove("textScale")
        mac.settings.textScale = 1.5
        let cloud = cloud!
        await cloud.afterNextWrite {
            await cloud.add("Settings for Macs", notes: "Reduce transparency: on", id: "aaa")
        }
        await mac.sync.sync()
        await syncAll()
        for device in [mac!, other!] {
            XCTAssertEqual(device.settings.textScale, 1.5)
            XCTAssertEqual(device.settings.reduceTransparency, true)
        }
        let titles = await cloud.settingsTasks.map(\.title)
        XCTAssertEqual(titles.filter { $0 == "Settings for Macs" }.count, 1)
        await assertQuiet()
    }

    // MARK: The views and settings TaskMenu comes with

    private static let allSettings: Set<String> = Set(SettingsText.fields.map(\.key))

    func testOnlyWhatSomeoneChangedIsInTheList() async {
        for device in [mac!, other!] { device.neverSet = Self.allSettings }
        await bothOn()
        var titles = await cloud.settingsTasks.map(\.title)
        XCTAssertEqual(titles, ["About this list", "Defaults"])

        mac.settings.textScale = 1.5
        await syncAll()
        titles = await cloud.settingsTasks.map(\.title)
        XCTAssertEqual(Set(titles), ["About this list", "Defaults", "Settings for Macs"])
        let notes = await cloud.notes("Settings for Macs")
        XCTAssertEqual(notes, "Text size: 150%")
        XCTAssertEqual(other.settings.textScale, 1.5)
        XCTAssertFalse(other.untouchedSettings.contains("textScale"))
        await assertQuiet()
    }

    func testAnUpdateWithAnotherDefaultReachesOnlyWhoDidNotChooseOne() async {
        for device in [mac!, other!] { device.neverSet = Self.allSettings }
        // Chosen, although TaskMenu comes with it.
        mac.neverSet.remove("notesPreviewEnabled")
        await bothOn()
        let notes = await cloud.notes("Settings for all devices")
        XCTAssertEqual(notes, "Show notes in the task list: on")
        // The update: nobody had set Markdown.
        mac.settings.markdownNotesEnabled = false
        mac.updatedDefaults = ["markdownNotesEnabled"]
        await syncAll()
        XCTAssertEqual(other.settings.markdownNotesEnabled, true)
        XCTAssertEqual(mac.settings.markdownNotesEnabled, false)
        await assertQuiet()
    }

    func testAChosenDefaultIsNotReplacedByADeviceThatNeverSetIt() async {
        mac.neverSet = Self.allSettings.subtracting(["textScale"])
        await mac.turnOn()
        other.neverSet = Self.allSettings
        other.settings.textScale = 1.15
        other.updatedDefaults = ["textScale"]
        await other.turnOn()
        await syncAll()
        XCTAssertEqual(mac.settings.textScale, 1)
        XCTAssertEqual(other.settings.textScale, 1)
    }

    func testADeviceThatJoinsAddsWhatOnlyItChanged() async {
        mac.neverSet = Self.allSettings.subtracting(["textScale"])
        await mac.turnOn()
        other.neverSet = Self.allSettings
        other.settings.reduceTransparency = true
        await other.turnOn()
        await syncAll()
        XCTAssertEqual(mac.settings.reduceTransparency, true)
        await assertQuiet()
    }

    func testASettingWrittenByHandInANewTask() async {
        for device in [mac!, other!] { device.neverSet = Self.allSettings }
        await bothOn()
        await cloud.add("Settings for Macs", notes: "Text size: 115%")
        await syncAll()
        XCTAssertEqual(mac.settings.textScale, 1.15)
        XCTAssertEqual(other.settings.textScale, 1.15)
        await assertQuiet()
    }

    /// Any change here needs a higher `SettingsDefaults.version`.
    func testTheDefaultsTask() {
        XCTAssertEqual(SettingsDefaults.taskNotes, """
        Version 1
        TaskMenu writes this task and ignores what it says.

        These are the views it comes with. To change one, copy its lines to the notes of a new task in this list, \
        without the #. Keep the name after View: as it is, because it says which view you change; with another name \
        you make a new view. Your view then stays as it is when TaskMenu is updated. Delete that task to get the \
        default back.

        #View: Today
        #Show: due today
        #All accounts: on
        #Sort: Due date

        #View: Scheduled
        #Show: scheduled
        #All accounts: on
        #Sort: Due date

        #View: All
        #Show: open
        #All accounts: on
        #Sort: By list

        #View: Completed
        #Show: completed
        #All accounts: on
        #Show completed: on
        #Sort: Last modified

        These are the settings it comes with. To change one here, copy its line to the task named above it \
        (make that task if it isn't there), without the #. The settings you change in TaskMenu get there by themselves.

        In the task \u{201C}Settings for all devices\u{201D}
        #Show notes in the task list: on
        #Format notes as Markdown: on

        In the task \u{201C}Settings for Macs\u{201D}
        #Show in menu bar: Off
        #Reduce transparency: off
        #Text size: 100%
        #Automatically check for updates: on
        """)
    }

    /// A version that doesn't know these two tasks takes one with such a line for settings.
    func testTheExplainingTasksHaveNoLineThatLooksLikeASetting() {
        let names = Set(SettingsText.fields.map { SettingsText.folded($0.name) } + ["view", "account", "id"])
        for notes in [SettingsSyncNotes.about, SettingsDefaults.taskNotes] {
            for line in SettingsSyncNotes.lines(of: notes) {
                XCTAssertFalse(names.contains(SettingsSyncNotes.name(of: line) ?? ""), line)
                XCTAssertFalse(line.hasPrefix("# "), "TaskMenu shows a heading: \(line)")
            }
        }
    }

    func testTheDefaultsTaskIsNeverRead() async {
        mac.settings.notesPreviewEnabled = false
        await bothOn()
        let count = await cloud.settingsTasks.filter { $0.title == "Defaults" }.count
        XCTAssertEqual(count, 1)
        await cloud.replace("Text size: 100%", with: "Text size: 150%", in: "Defaults")
        await syncAll()
        for device in [mac!, other!] {
            XCTAssertEqual(device.viewNames, [])
            XCTAssertEqual(device.settings.textScale, 1)
            XCTAssertEqual(device.settings.notesPreviewEnabled, false)
            XCTAssertNil(SettingsSyncPresentation.mistakes(of: device.sync))
        }
        await assertQuiet()
        let isDeleted = await mac.sync.deleteList(accountID: "100")
        XCTAssertTrue(isDeleted)
    }

    func testAnOlderDefaultsTaskIsUpdatedAndANewerOneStays() async {
        await bothOn()
        await cloud.edit("Defaults") { $0.notes = "# Version 0\n# old" }
        await syncAll()
        var notes = await cloud.notes("Defaults")
        XCTAssertEqual(notes, SettingsDefaults.taskNotes)
        await cloud.edit("Defaults") { $0.notes = "# Version 99\n# new" }
        await syncAll()
        notes = await cloud.notes("Defaults")
        XCTAssertEqual(notes, "# Version 99\n# new")
        await assertQuiet()
    }

    func testTheDefaultsTaskDeletedByHandStaysDeleted() async {
        await bothOn()
        await cloud.remove("Defaults")
        await syncAll()
        let notes = await cloud.notes("Defaults")
        XCTAssertNil(notes)
        await assertQuiet()
    }

    func testSomeonesOwnTaskNamedDefaultsIsLeftAlone() async {
        await cloud.addList("a-settings", title: "TaskMenu settings")
        await cloud.add("Defaults", notes: "my own words")
        await bothOn()
        let notes = await cloud.settingsTasks.filter { $0.title == "Defaults" }.compactMap(\.notes)
        XCTAssertEqual(Set(notes), ["my own words", SettingsDefaults.taskNotes])
        let isDeleted = await mac.sync.deleteList(accountID: "100")
        XCTAssertFalse(isDeleted)
    }

    func testALineWithAHashIsARemark() async {
        await bothOn()
        await cloud.replace("Format notes", with: "# I like this one\n#Format notes as Markdown: on\nFormat notes", in: "Settings for all devices")
        await syncAll()
        XCTAssertNil(SettingsSyncPresentation.mistakes(of: mac.sync))
        mac.settings.markdownNotesEnabled = false
        await syncAll()
        XCTAssertEqual(other.settings.markdownNotesEnabled, false)
        let notes = await cloud.notes("Settings for all devices")
        XCTAssertTrue(notes?.contains("# I like this one\n#Format notes as Markdown: on\nFormat notes as Markdown: off") == true)
    }

    func testADefaultViewChangedInTheListKeepsItsID() async throws {
        await bothOn()
        // No ID, and only what differs.
        await cloud.add("anything", notes: "View: today\nSort: Title")
        await syncAll()
        for device in [mac!, other!] {
            let today = try XCTUnwrap(device.view("today"))
            XCTAssertEqual(today.id, FixedView.today.id)
            XCTAssertEqual(today.sort, .title)
            XCTAssertEqual(today.show, .dueToday)
            XCTAssertTrue(today.includesEveryAccount)
            XCTAssertNil(SettingsSyncPresentation.mistakes(of: device.sync))
        }
        await assertQuiet()
    }

    func testDeletingAChangedDefaultViewForgetsTheChange() async {
        await bothOn()
        await cloud.add("Mine", notes: "View: Today\nSort: Title")
        await syncAll()
        XCTAssertEqual(mac.viewNames, ["Today"])
        await cloud.remove("Mine")
        await syncAll()
        XCTAssertEqual(mac.viewNames, [])
        XCTAssertEqual(other.viewNames, [])
        await assertQuiet()
    }

    func testADeviceThatJoinsLeavesAMistypedLineAlone() async {
        await mac.turnOn()
        await cloud.replace("Text size: 100%", with: "Text size: 11x%", in: "Settings for Macs")
        other.settings.textScale = 1.5
        await other.turnOn()
        let notes = await cloud.notes("Settings for Macs")
        XCTAssertTrue(notes?.contains("Text size: 11x%") == true)
        XCTAssertEqual(notes?.contains("150%"), false)
    }

    // MARK: Which tasks a view shows

    func testAViewLikeEachFixedOneReachesTheOtherDevice() async {
        for fixed in FixedView.allCases {
            var copy = SavedView(
                id: UUID(), name: "My \(fixed.name)", members: [], searchText: "",
                showsCompleted: fixed.view.showsCompleted, sort: fixed.view.sort, defaultListID: nil
            )
            copy.show = fixed.view.show
            copy.includesEveryAccount = true
            mac.save(copy)
        }
        await bothOn()
        XCTAssertEqual(other.viewNames, ["My All", "My Completed", "My Scheduled", "My Today"])
        for name in other.viewNames { XCTAssertEqual(other.view(name), mac.view(name)) }
        let notes = await cloud.notes("View: My Today")
        XCTAssertTrue(notes?.contains("\nShow: due today\nAll accounts: on") == true)
        XCTAssertNil(SettingsSyncPresentation.mistakes(of: other.sync))
        await assertQuiet()
    }

    func testAViewOfAllAccountsWrittenByHandNeedsNoList() async {
        await bothOn()
        await cloud.add("Mine", notes: "View: Mine\nshow: Due Today\nall accounts: yes")
        await mac.sync.sync()
        XCTAssertEqual(mac.view("Mine")?.show, .dueToday)
        XCTAssertEqual(mac.view("Mine")?.includesEveryAccount, true)
    }

    func testShowingEverythingAgainReachesTheOtherDevice() async {
        var mine = view("Mine")
        mine.show = .scheduled
        mine.includesEveryAccount = true
        mac.save(mine)
        await bothOn()
        mac.change("Mine") { $0.show = .all; $0.includesEveryAccount = false }
        await mac.sync.sync()
        await other.sync.sync()
        XCTAssertEqual(other.view("Mine")?.show, .all)
        XCTAssertEqual(other.view("Mine")?.includesEveryAccount, false)
        await assertQuiet()
    }

    // MARK: The task that explains the list

    func testTheListStartsWithATaskThatExplainsIt() async {
        await bothOn()
        let notes = await cloud.notes("About this list")
        XCTAssertEqual(notes, """
        TaskMenu keeps your settings here so they are the same on all your devices. If you delete this list, the \
        sync turns off. Your settings and tasks stay.

        The list holds only what you changed. The task \u{201C}Defaults\u{201D} shows everything else: what TaskMenu comes with.

        TaskMenu writes this list by itself, but you can also change it by hand:
        - Each line is one setting: its name, a colon and its value, such as Text size: 115%. Capitals and extra \
        spaces don't matter.
        - A line that starts with # is a note for yourself. TaskMenu doesn't read it.
        - To get a default back, type the value that \u{201C}Defaults\u{201D} shows. Removing the line changes nothing.
        - Each view is a task of its own. Its name is what follows View: in the task's notes, such as View: This week. \
        TaskMenu doesn't read the task's title.
        - To rename a view, change that line and leave the ID line as it is. To delete a view, delete its task.
        - TaskMenu skips a line it can't read, and names it in Settings, under Sync.
        """)
        let count = await cloud.settingsTasks.filter { $0.title == "About this list" }.count
        XCTAssertEqual(count, 1)
        XCTAssertNil(SettingsSyncPresentation.mistakes(of: mac.sync))
        await assertQuiet()
    }

    func testTheExplanationDeletedOrTickedInGoogleStaysSo() async {
        await bothOn()
        await cloud.edit("About this list") { $0.status = .completed }
        await assertQuiet()
        await cloud.remove("About this list")
        mac.settings.notesPreviewEnabled = false
        await mac.sync.sync()
        await other.sync.sync()
        let notes = await cloud.notes("About this list")
        XCTAssertNil(notes)
        XCTAssertEqual(other.settings.notesPreviewEnabled, false)
        await assertQuiet()
    }

    func testAnExplanationThatDidNotGetThereIsAddedLater() async {
        // The list and its two tasks get there.
        await cloud.dropConnection(afterWrites: 3)
        await mac.turnOn()
        XCTAssertEqual(mac.sync.problem, .waitingForConnection)
        await cloud.dropConnection(afterWrites: nil)
        await mac.sync.sync()
        let titles = await cloud.settingsTasks.map(\.title)
        XCTAssertEqual(titles, ["About this list", "Defaults", "Settings for all devices", "Settings for Macs"])
        await assertQuiet()
    }

    func testADeleteWithoutAConnectionSaysSo() async {
        await mac.turnOn()
        await cloud.setOffline(true)
        let isDeleted = await mac.sync.deleteList(accountID: "100")
        XCTAssertFalse(isDeleted)
        XCTAssertTrue(SettingsSyncPresentation.mistakes(of: mac.sync)?.contains("not deleted") == true)
    }

    // MARK: Limits and the list's name

    func testAViewOfAHundredListsFits() async {
        let ids = (0..<100).map { String(format: "%03dMDk4NzY1NDMyMTAxMjM0NTY3ODk6MDow", $0) }
        for id in ids { mac.settingsNames.listTitles[id] = String(repeating: "Long title ", count: 20) }
        mac.save(view("Big", lists: ids))
        await mac.turnOn()
        await other.turnOn()
        XCTAssertEqual(mac.sync.mistakes, [])
        XCTAssertEqual(other.view("Big")?.members.first?.listIDs, ids)
    }

    func testAViewTooLongForATaskIsNamedAndStays() async {
        mac.save(view("Huge", lists: (0..<400).map { "list-with-a-long-id-\($0)" }))
        mac.save(view("Small"))
        await mac.turnOn()
        XCTAssertEqual(mac.viewNames, ["Huge", "Small"])
        XCTAssertTrue(mac.sync.mistakes.first?.contains("\u{201C}Huge\u{201D} is too long") == true)
        await other.turnOn()
        XCTAssertEqual(other.viewNames, ["Small"])
    }

    func testTheListRenamedInGoogleGetsItsNameBack() async {
        await bothOn()
        await cloud.renameSettingsList(to: "Mine")
        await mac.sync.sync()
        let lists = await cloud.settingsLists
        XCTAssertEqual(lists.count, 1)
    }

    func testTurningOffDuringASyncStopsIt() async {
        for name in ["A", "B", "C"] { mac.save(view(name)) }
        mac.sync.turnOn(accountID: "100")
        await cloud.pause()
        let run = Task { await mac.sync.sync() }
        await wait { await self.cloud.isHoldingARequest }
        mac.sync.turnOff()
        await cloud.resume()
        await run.value
        try? await Task.sleep(for: .milliseconds(100))
        // The request already sent, and none after it.
        let count = await cloud.settingsTasks.count
        XCTAssertEqual(count, 1)
        XCTAssertFalse(mac.sync.isOn)
        XCTAssertFalse(mac.sync.isSyncing)
        XCTAssertNil(mac.sync.record)
    }

    // MARK: A new device

    func testANewDeviceJoinsTheListByItself() async {
        mac.save(view("Week"))
        await mac.turnOn()
        other.sync.launched(onNewDevice: true)
        await other.sync.decideIfNew()
        XCTAssertEqual(other.sync.accountID, "100")
        await other.sync.sync()
        XCTAssertEqual(other.viewNames, ["Week"])
        XCTAssertEqual(other.sync.offeredAccountIDs, [])
    }

    func testADeviceInUseBeforeStaysOff() async {
        await mac.turnOn()
        other.sync.launched(onNewDevice: false)
        // Later launches change nothing.
        other.sync.launched(onNewDevice: true)
        await other.sync.decideIfNew()
        XCTAssertFalse(other.sync.isOn)
        XCTAssertEqual(other.sync.offeredAccountIDs, [])
    }

    func testANewDeviceAsksOnceWhenThereIsNoList() async {
        mac.sync.launched(onNewDevice: true)
        await mac.sync.decideIfNew()
        XCTAssertEqual(mac.sync.offeredAccountIDs, ["100"])
        XCTAssertFalse(mac.sync.isOn)
        var writes = await cloud.writes
        XCTAssertEqual(writes, [], "Nothing is made before the answer")

        mac.sync.answerOffer(syncing: false)
        await mac.sync.decideIfNew()
        XCTAssertFalse(mac.sync.isOn)
        XCTAssertEqual(mac.sync.offeredAccountIDs, [])

        other.sync.launched(onNewDevice: true)
        await other.sync.decideIfNew()
        other.sync.answerOffer(syncing: true)
        await other.sync.sync()
        XCTAssertEqual(other.sync.offeredAccountIDs, [])
        writes = await cloud.writes
        XCTAssertEqual(writes.first, "createList")
        // Declined stays declined, also now that a list exists.
        await mac.sync.decideIfNew()
        XCTAssertFalse(mac.sync.isOn)
    }

    func testTurnedOffOnANewDeviceStaysOff() async {
        await mac.turnOn()
        other.sync.launched(onNewDevice: true)
        await other.sync.decideIfNew()
        other.sync.turnOff()
        await other.sync.decideIfNew()
        XCTAssertFalse(other.sync.isOn)
    }

    func testANewDeviceWaitsUntilEveryAccountAnswered() async {
        let second = SettingsCloud()
        await second.addList("z-settings", title: SettingsSync.listTitle)
        await second.setOffline(true)
        mac.otherAccounts = ["200": second]
        mac.settingsSyncAccountIDs = ["100", "200"]
        mac.sync.launched(onNewDevice: true)
        await mac.sync.decideIfNew()
        XCTAssertFalse(mac.sync.isOn)
        XCTAssertEqual(mac.sync.offeredAccountIDs, [])

        await second.setOffline(false)
        await mac.sync.decideIfNew()
        XCTAssertEqual(mac.sync.accountID, "200")
    }

    func testOfTwoListsANewDeviceTakesTheDefaultAccounts() async {
        let second = SettingsCloud()
        for cloud in [cloud!, second] { await cloud.addList("z-settings", title: SettingsSync.listTitle) }
        mac.otherAccounts = ["200": second]
        mac.settingsSyncAccountIDs = ["200", "100"]
        mac.sync.launched(onNewDevice: true)
        await mac.sync.decideIfNew()
        XCTAssertEqual(mac.sync.accountID, "200")
    }

    func testAnAccountAddedDuringTheQuestionBringsItsList() async {
        mac.sync.launched(onNewDevice: true)
        await mac.sync.decideIfNew()
        XCTAssertEqual(mac.sync.offeredAccountIDs, ["100"])
        let second = SettingsCloud()
        await second.addList("z-settings", title: SettingsSync.listTitle)
        mac.otherAccounts = ["200": second]
        mac.settingsSyncAccountIDs = ["100", "200"]
        await mac.sync.decideIfNew()
        XCTAssertEqual(mac.sync.accountID, "200")
        XCTAssertEqual(mac.sync.offeredAccountIDs, [])
    }

    // MARK: Two views with one name

    /// The Mac's "Combined" is synced; the other device joins with its own.
    private func joinWithTheSameName() async throws -> SettingsSyncViewClash {
        mac.save(view("Combined", lists: ["mac"]))
        await mac.turnOn()
        other.save(view("combined", lists: ["other"]))
        other.save(view("Other view"))
        await other.turnOn()
        XCTAssertEqual(other.sync.viewClashes.count, 1)
        return try XCTUnwrap(other.sync.clashToAskAbout)
    }

    private func syncAll() async {
        for device in [other!, mac!, other!] { await device.sync.sync() }
    }

    private func lists(_ name: String, on device: Device) -> [String]? { device.view(name)?.members.first?.listIDs }

    func testTwoViewsWithOneNameWaitForTheUser() async throws {
        let clash = try await joinWithTheSameName()
        await syncAll()
        // Neither moved, and everything else synced.
        XCTAssertEqual(other.viewNames, ["Other view", "combined"])
        XCTAssertEqual(mac.viewNames, ["Combined", "Other view"])
        XCTAssertEqual(lists("Combined", on: mac), ["mac"])
        await assertQuiet()
        XCTAssertEqual(other.sync.viewClashes, [clash])

        other.sync.askLater(about: clash)
        await other.sync.sync()
        XCTAssertNil(other.sync.clashToAskAbout)
        XCTAssertEqual(other.sync.viewClashes, [clash], "Settings still names it")
        other.sync.askAgainAboutClashes()
        XCTAssertEqual(other.sync.clashToAskAbout, clash)
    }

    func testKeepingThisDevicesViewReplacesTheSyncedOne() async throws {
        other.sync.settle(try await joinWithTheSameName(), .thisDevices)
        await syncAll()
        for device in [mac!, other!] {
            XCTAssertEqual(device.viewNames, ["Other view", "combined"])
            XCTAssertEqual(lists("combined", on: device), ["other"])
        }
        await assertQuiet()
        XCTAssertEqual(other.sync.viewClashes, [])
    }

    func testKeepingTheSyncedViewReplacesThisDevices() async throws {
        other.sync.settle(try await joinWithTheSameName(), .synced)
        await syncAll()
        for device in [mac!, other!] {
            XCTAssertEqual(device.viewNames, ["Combined", "Other view"])
            XCTAssertEqual(lists("Combined", on: device), ["mac"])
        }
        await assertQuiet()
    }

    func testKeepingBothRenamesThisDevices() async throws {
        other.save(view("Combined 2"))
        other.sync.settle(try await joinWithTheSameName(), .both)
        await syncAll()
        for device in [mac!, other!] {
            XCTAssertEqual(device.viewNames, ["Combined", "Combined 2", "Other view", "combined 3"])
            XCTAssertEqual(lists("combined 3", on: device), ["other"])
            XCTAssertEqual(lists("Combined", on: device), ["mac"])
        }
        await assertQuiet()
    }

    func testAnAnswerAboutAViewChangedSinceDeletesNothing() async throws {
        let clash = try await joinWithTheSameName()
        other.change("combined") { $0.searchText = "new" }
        other.sync.settle(clash, .synced)
        XCTAssertNotNil(other.view("combined"))
        await other.sync.sync()
        XCTAssertNotEqual(try XCTUnwrap(other.sync.clashToAskAbout), clash)

        // Changed on the other device: it comes back rather than being lost.
        let second = try XCTUnwrap(other.sync.clashToAskAbout)
        mac.change("Combined") { $0.searchText = "mac" }
        await mac.sync.sync()
        other.sync.settle(second, .thisDevices)
        await syncAll()
        XCTAssertEqual(mac.view("Combined")?.searchText, "mac")
    }

    func testRenamingOneOfTheTwoSettlesIt() async throws {
        _ = try await joinWithTheSameName()
        other.change("combined") { $0.name = "Mine" }
        await syncAll()
        XCTAssertEqual(other.sync.viewClashes, [])
        XCTAssertEqual(mac.viewNames, ["Combined", "Mine", "Other view"])
        XCTAssertEqual(other.viewNames, mac.viewNames)
    }

    func testViewsWithOneNameOnTheSameDeviceAreNoQuestion() async {
        mac.save(view("Week"))
        mac.save(view("Week"))
        await bothOn()
        XCTAssertEqual(other.viewNames, ["Week", "Week"])
        XCTAssertEqual(other.sync.viewClashes, [])
        XCTAssertEqual(mac.sync.viewClashes, [])
    }

    private func wait(for condition: () async -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<300 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out", file: file, line: line)
    }
}

// The settings only Macs have.
extension SettingsSyncTests {
    func testTheFirstDeviceWritesItsSettingsAsText() async {
        mac.save(view("This week"))
        await mac.turnOn()

        let all = await cloud.settingsTasks
        XCTAssertEqual(all.map(\.title), [
            "About this list", "Defaults", "Settings for all devices", "Settings for Macs", "View: This week"
        ])
        let tasks = Array(all.dropFirst(2))
        XCTAssertTrue(tasks.allSatisfy { !$0.isCompleted && $0.due == nil })
        XCTAssertEqual(tasks[0].notes, "Show notes in the task list: on\nFormat notes as Markdown: on")
        XCTAssertEqual(tasks[1].notes, """
        Show in menu bar: Off
        Reduce transparency: off
        Text size: 100%
        """)
        XCTAssertEqual(mac.sync.record?.lastSync, Date(timeIntervalSince1970: 1_800_000_000))
        await assertQuiet()
    }

    func testTheSameTaskMadeTwiceBecomesOne() async {
        await mac.turnOn()
        let notes = await cloud.notes("Settings for Macs")
        // Made by another device, with an earlier ID.
        await cloud.add("Settings for Macs", notes: notes!.replacingOccurrences(of: "100%", with: "115%"), id: "aaa")
        await mac.sync.sync()

        let titles = await cloud.settingsTasks.map(\.title)
        XCTAssertEqual(titles.filter { $0 == "Settings for Macs" }.count, 1)
        XCTAssertEqual(mac.settings.textScale, 1.15)
    }

    func testTheSameSettingChangedTwiceKeepsTheLastSaved() async {
        await bothOn()
        mac.settings.textScale = 1.15
        other.settings.textScale = 1.5
        await mac.sync.sync()
        await other.sync.sync()
        await mac.sync.sync()

        XCTAssertEqual(mac.settings.textScale, 1.5)
        XCTAssertEqual(other.settings.textScale, 1.5)
        await assertQuiet()
    }

    func testAnotherTaskDeletedInGoogleIsWrittenAgain() async {
        mac.settings.textScale = 1.5
        await bothOn()
        await cloud.remove("Settings for Macs")
        await mac.sync.sync()
        await other.sync.sync()

        let notes = await cloud.notes("Settings for Macs")
        XCTAssertTrue(notes?.contains("Text size: 150%") == true)
        XCTAssertEqual(mac.settings.textScale, 1.5)
        await assertQuiet()
    }

    func testAHandEditReachesEveryDevice() async {
        await bothOn()
        await cloud.replace("Text size: 100%", with: "text  SIZE:\u{201C}115%\u{201D}", in: "Settings for Macs")
        await mac.sync.sync()
        await other.sync.sync()

        XCTAssertEqual(mac.settings.textScale, 1.15)
        XCTAssertEqual(other.settings.textScale, 1.15)
        XCTAssertEqual(mac.sync.mistakes, [])
        await assertQuiet()
    }

    func testAMistakeLeavesTheTextAndTheSettingAlone() async {
        await bothOn()
        await cloud.replace("Text size: 100%", with: "Text size: 11x%", in: "Settings for Macs")
        await cloud.replace("Reduce transparency: off", with: "Reduce transparency: on", in: "Settings for Macs")
        let text = await cloud.notes("Settings for Macs")
        await mac.sync.sync()
        await other.sync.sync()

        XCTAssertEqual(mac.settings.textScale, 1)
        XCTAssertEqual(mac.settings.reduceTransparency, true)
        XCTAssertEqual(mac.sync.mistakes, [
            "\u{201C}Settings for Macs\u{201D}, line 3: Text size (\u{201C}11x%\u{201D} is not a valid value)"
        ])
        var now = await cloud.notes("Settings for Macs")
        XCTAssertEqual(now, text)

        // Another setting's change leaves the mistake; its own corrects it.
        mac.settings.menuBarCounter = .openTasks
        await mac.sync.sync()
        now = await cloud.notes("Settings for Macs")
        XCTAssertTrue(now?.contains("Text size: 11x%") == true)
        XCTAssertTrue(now?.contains("Show in menu bar: Open tasks") == true)
        mac.settings.textScale = 1.5
        await mac.sync.sync()
        now = await cloud.notes("Settings for Macs")
        XCTAssertTrue(now?.contains("Text size: 150%") == true)
        XCTAssertEqual(now?.contains("11x"), false)
        await mac.sync.sync()
        XCTAssertEqual(mac.sync.mistakes, [])
    }

    func testAMissingLineChangesNothing() async {
        mac.settings.textScale = 1.5
        await bothOn()
        await cloud.replace("\nText size: 150%", with: "", in: "Settings for Macs")
        await mac.sync.sync()
        XCTAssertEqual(mac.settings.textScale, 1.5)
        await assertQuiet()
    }

    func testSettingsOfANewerVersionSurviveAChangeHere() async {
        mac.save(view("Week"))
        await bothOn()
        await cloud.edit("Settings for Macs") { $0.notes! += "\nWindow glow: blue" }
        await cloud.edit("View: Week") { $0.notes! += "\nGroup by: account" }
        await mac.sync.sync()
        mac.settings.reduceTransparency = true
        mac.change("Week") { $0.showsCompleted = true }
        await mac.sync.sync()

        let macs = await cloud.notes("Settings for Macs"), week = await cloud.notes("View: Week")
        XCTAssertTrue(macs?.contains("Window glow: blue") == true)
        XCTAssertTrue(macs?.contains("Reduce transparency: on") == true)
        XCTAssertTrue(week?.contains("Group by: account") == true)
        XCTAssertTrue(week?.contains("Show completed: on") == true)
    }

    func testLinesAndTasksOfOtherVersionsStay() async {
        await bothOn()
        await cloud.replace("Text size: 100%", with: "Keep on Top: on\nText size: 200%\nWindow shortcut: none", in: "Settings for Macs")
        await cloud.add("Accounts", notes: "Account: 100\nName: Work\nColor: #0A84FF")
        await mac.sync.sync()
        await other.sync.sync()
        XCTAssertEqual(mac.settings.textScale, 1.5, "the biggest here")
        XCTAssertEqual(mac.sync.mistakes, [])
        await assertQuiet()

        mac.settings.reduceTransparency = true
        await mac.sync.sync()
        let macs = await cloud.notes("Settings for Macs"), accounts = await cloud.notes("Accounts")
        for line in ["Keep on Top: on", "Text size: 200%", "Window shortcut: none", "Reduce transparency: on"] {
            XCTAssertTrue(macs?.contains(line) == true, line)
        }
        XCTAssertEqual(accounts, "Account: 100\nName: Work\nColor: #0A84FF")
        // Not a stranger's task, so the list can still be deleted.
        let isDeleted = await mac.sync.deleteList(accountID: "100")
        XCTAssertTrue(isDeleted)
    }
}
