import Foundation
import Observation

/// What the settings sync needs from the app; `AppState` provides it.
@MainActor
protocol SettingsSyncHost: AnyObject {
    var currentAppSettings: AppSettings { get }
    /// Keys of the settings nobody has set here: they are as TaskMenu comes
    /// with them, and stay out of the list so that an update can change them.
    var untouchedSettings: Set<String> { get }
    var settingsNames: SettingsNames { get }
    /// Signed in for real, with a connection as far as the app knows.
    var canReachGoogleForSettings: Bool { get }
    /// Nil when the account isn't here or needs to sign in again.
    func settingsSyncAPI(forAccountID accountID: String) -> (any TasksAPIProtocol)?
    /// Every account that can hold the settings list, the default one first.
    var settingsSyncAccountIDs: [String] { get }
    /// Writes every setting that isn't nil; views are added or changed, never
    /// removed.
    func applyAppSettings(_ settings: AppSettings)
    func deleteView(_ id: UUID)
    /// The settings lists, or whether they show, changed.
    func settingsListsChanged()
    /// A sync changed tasks of this settings list.
    func settingsListSaved(_ listID: String)
}

extension SettingsSyncHost {
    func settingsListsChanged() {}
    func settingsListSaved(_ listID: String) {}
}

/// What this device remembers between syncs.
struct SettingsSyncRecord: Codable, Equatable {
    var accountID: String
    var listID: String?
    /// Lists this device made; of two made at the same time it may only
    /// delete its own.
    var createdListIDs: Set<String> = []
    /// This device made the list and hasn't added `SettingsSyncNotes.about` yet.
    var owesAboutTask: Bool?
    /// Of the "Defaults" task, as last seen or written here. Someone who
    /// deletes the task gets it back only with other defaults.
    var defaultsVersion: Int?
    /// Task ID of each page, by `SettingsSyncPage.id`.
    var pageTaskIDs: [String: String] = [:]
    var createdTaskIDs: Set<String> = []
    /// What this device and the list last agreed on.
    var base = SettingsSyncValues()
    /// See `SettingsSyncMerge.init`.
    var refused = SettingsSyncValues()
    var lastSync: Date?
}

/// Keeps the shared settings the same on every device through a list in the
/// user's own Google Tasks. The user turns it on or off, per device; only a
/// device new to TaskMenu joins a list that is already there by itself, or
/// asks once when there is none. The list itself is hidden wherever TaskMenu
/// shows lists, on or off, unless the user has this device show it
/// (`showsList`).
@MainActor
@Observable
final class SettingsSync {
    static let listTitle = "TaskMenu settings"

    enum Problem: Equatable {
        case waitingForConnection
        case accountUnavailable
        case failed(String)
    }

    private(set) var record: SettingsSyncRecord? {
        didSet { saveRecord() }
    }
    private(set) var isSyncing = false
    private(set) var problem: Problem?
    /// Why Delete Synced Settings didn't.
    private(set) var deleteError: String?
    /// Lines of the list nobody could read, and views that don't fit a task.
    private(set) var mistakes: [String] = []
    /// Why the sync turned itself off.
    private(set) var note: String? {
        didSet { userDefaults.set(note, forKey: Constants.UserDefaults.settingsSyncNoteKey) }
    }
    /// The settings lists of each account, as last fetched.
    private(set) var foundLists: [String: [TaskList]] = [:] {
        // Empty after a sign-out, which clears the lists itself.
        didSet { if showsList, !foundLists.isEmpty { host?.settingsListsChanged() } }
    }
    /// Whether the list pickers show the settings lists, on this device only.
    var showsList: Bool {
        didSet {
            guard showsList != oldValue else { return }
            userDefaults.set(showsList, forKey: Constants.UserDefaults.showsSettingsListKey)
            host?.settingsListsChanged()
        }
    }
    /// The accounts of a new device, none with a settings list: the apps ask
    /// whether to start one in the first. Empty when there is nothing to ask.
    private(set) var offeredAccountIDs: [String] = []
    /// Views that wait for the user to choose, as of the last sync.
    private(set) var viewClashes: [SettingsSyncViewClash] = []
    /// Those the user put off: asked again after a relaunch, or from Settings.
    private var postponedClashes: Set<SettingsSyncViewClash> = []
    var clashToAskAbout: SettingsSyncViewClash? { viewClashes.first { !postponedClashes.contains($0) } }

    var isOn: Bool { record != nil }
    var accountID: String? { record?.accountID }

    @ObservationIgnored weak var host: (any SettingsSyncHost)?
    @ObservationIgnored private let userDefaults: UserDefaults
    @ObservationIgnored private let saveDelay: Duration
    @ObservationIgnored private let secondLookDelay: Duration
    @ObservationIgnored private let now: @Sendable () -> Date
    /// Raised when the sync is turned on or off or the session ends: a run
    /// started before that stops at its next step.
    @ObservationIgnored private var generation = 0
    /// Only the latest watch goes on.
    @ObservationIgnored private var watchID = 0
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var needsAnotherRun = false
    /// Runs that started over in a row because the list had changed meanwhile.
    @ObservationIgnored private var restarts = 0
    /// What was just written, until another look shows it is still there.
    @ObservationIgnored private var written: [SettingsSyncPage: Written] = [:]
    /// That look was taken: what it wrote again is not looked at once more, or
    /// two devices could go on correcting each other.
    @ObservationIgnored private var isWritingAgain = false
    @ObservationIgnored private var delayedRun: Task<Void, Never>?
    /// False only on a device new to TaskMenu, until the sync was turned on
    /// or declined there.
    @ObservationIgnored private var hasDecided: Bool {
        didSet { userDefaults.set(hasDecided, forKey: Constants.UserDefaults.settingsSyncDecidedKey) }
    }
    @ObservationIgnored private var isDeciding = false
    /// Whether the run in progress changed tasks of the list.
    @ObservationIgnored private var hasWritten = false

    init(
        userDefaults: UserDefaults,
        saveDelay: Duration = .seconds(3),
        secondLookDelay: Duration = .seconds(2),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.userDefaults = userDefaults
        self.saveDelay = saveDelay
        self.secondLookDelay = secondLookDelay
        self.now = now
        showsList = userDefaults.bool(forKey: Constants.UserDefaults.showsSettingsListKey)
        hasDecided = userDefaults.object(forKey: Constants.UserDefaults.settingsSyncDecidedKey) as? Bool ?? true
        record = userDefaults.data(forKey: Constants.UserDefaults.settingsSyncKey)
            .flatMap { try? JSONDecoder().decode(SettingsSyncRecord.self, from: $0) }
        note = userDefaults.string(forKey: Constants.UserDefaults.settingsSyncNoteKey)
    }

    private func saveRecord() {
        let data = record.flatMap { try? JSONEncoder().encode($0) }
        userDefaults.set(data, forKey: Constants.UserDefaults.settingsSyncKey)
    }

    // MARK: Hiding the list

    /// `lists`, one account's as Google returned them, without the settings
    /// list, which is remembered; with it at the end while `showsList`. The
    /// first is the account's default list: never this one, whatever its name.
    func hidingSettingsLists(_ lists: [TaskList], accountID: String?) -> [TaskList] {
        let isSettings = { (index: Int, list: TaskList) in
            index > 0 && (Self.isReserved(title: list.title) || list.id == self.record?.listID)
        }
        let found = lists.enumerated().filter { isSettings($0.offset, $0.element) }.map(\.element)
        if let accountID, foundLists[accountID] != found { foundLists[accountID] = found }
        guard !found.isEmpty else { return lists }
        let ordinary = lists.enumerated().filter { !isSettings($0.offset, $0.element) }.map(\.element)
        // Without its account it couldn't be told from the other lists.
        return showsList && accountID != nil ? ordinary + found : ordinary
    }

    /// Whether `listID` is a settings list, shown or not.
    func isSettingsList(_ listID: String) -> Bool { accountID(ofSettingsList: listID) != nil }

    func accountID(ofSettingsList listID: String) -> String? {
        if let record, record.listID == listID { return record.accountID }
        return foundLists.first { $0.value.contains { $0.id == listID } }?.key
    }

    /// Lists people make can't have the name: they would disappear.
    static func isReserved(title: String) -> Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines) == listTitle
    }

    // MARK: A new device

    /// The first launch with this version: only a device where TaskMenu was
    /// not used before gets the sync without the user asking for it.
    func launched(onNewDevice isNew: Bool) {
        guard userDefaults.object(forKey: Constants.UserDefaults.settingsSyncDecidedKey) == nil else { return }
        hasDecided = !isNew || isOn
    }

    /// `--sync-question`: asks as on a new device.
    func forgetDecision() { hasDecided = false }

    /// On a new device: joins the settings list of the default account, else
    /// of the first account that has one; with none anywhere, offers to start
    /// one. Every account has to answer first, or a list could be missed.
    func decideIfNew() async {
        guard !hasDecided, !isOn, !isDeciding, let host, host.canReachGoogleForSettings else { return }
        let accountIDs = host.settingsSyncAccountIDs
        guard !accountIDs.isEmpty, offeredAccountIDs != accountIDs else { return }
        isDeciding = true
        defer { isDeciding = false }
        let started = generation
        for accountID in accountIDs {
            guard let api = host.settingsSyncAPI(forAccountID: accountID),
                  let lists = try? await api.listTaskLists(), generation == started
            else { return }
            _ = hidingSettingsLists(lists, accountID: accountID)
        }
        // Answered in Settings, or another account came or went meanwhile.
        guard !hasDecided, host.settingsSyncAccountIDs == accountIDs else { return }
        if let accountID = accountIDs.first(where: { foundLists[$0]?.isEmpty == false }) {
            turnOn(accountID: accountID)
        } else {
            offeredAccountIDs = accountIDs
        }
    }

    func answerOffer(syncing: Bool) {
        guard let accountID = offeredAccountIDs.first else { return }
        if syncing { turnOn(accountID: accountID) }
        offeredAccountIDs = []
        hasDecided = true
    }

    // MARK: Two views with one name

    func askLater(about clash: SettingsSyncViewClash) { postponedClashes.insert(clash) }
    func askAgainAboutClashes() { postponedClashes = [] }

    /// Does nothing when one of the views changed since the question: the
    /// next sync asks again.
    func settle(_ clash: SettingsSyncViewClash, _ choice: SettingsSyncViewClash.Choice) {
        guard let host, viewClashes.contains(clash) else { return }
        let views = host.currentAppSettings.views ?? []
        let local = SettingsText.syncValues(of: AppSettings(views: views))
        viewClashes.removeAll { $0 == clash }
        defer { syncSoon() }
        guard local[clash.mineKey] == clash.mine else { return }
        switch choice {
        case .thisDevices:
            // Known here and not among this device's views: the next sync
            // deletes it, unless it was changed elsewhere since.
            record?.base[clash.syncedKey] = clash.synced
        case .synced:
            host.deleteView(clash.mineID)
        case .both:
            guard var view = views.first(where: { $0.id == clash.mineID }) else { return }
            view.name = freeName(for: clash)
            host.applyAppSettings(AppSettings(views: [view]))
        }
    }

    /// What Keep Both calls this device's view: "Name 2", or the next number.
    func freeName(for clash: SettingsSyncViewClash) -> String {
        let names = (host?.currentAppSettings.views ?? []).map(\.name) + viewClashes.map(\.name)
        var number = 2
        while names.contains(where: { SettingsSyncViewClash.isSameName($0, "\(clash.name) \(number)") }) { number += 1 }
        return "\(clash.name) \(number)"
    }

    // MARK: On and off

    func turnOn(accountID: String) {
        guard record?.accountID != accountID else { return }
        hasDecided = true
        offeredAccountIDs = []
        stopRuns()
        note = nil
        problem = nil
        deleteError = nil
        mistakes = []
        record = SettingsSyncRecord(accountID: accountID)
        watchSettings()
        syncSoon()
    }

    /// The settings stay as they are, here and in Google.
    func turnOff(note: String? = nil) {
        guard isOn else { return }
        stopRuns()
        record = nil
        problem = nil
        mistakes = []
        self.note = note
    }

    /// Deletes the settings list from `accountID`'s Google Tasks, which turns
    /// the sync off on every device. Whether it did.
    @discardableResult
    func deleteList(accountID: String) async -> Bool {
        guard let api = host?.settingsSyncAPI(forAccountID: accountID) else { return false }
        deleteError = nil
        do {
            _ = hidingSettingsLists(try await api.listTaskLists(), accountID: accountID)
            let lists = foundLists[accountID] ?? []
            for list in lists {
                let tasks = try await api.listTasks(listId: list.id, showCompleted: true, showHidden: true)
                guard holdsOnlySettings(tasks) else {
                    deleteError = """
                        Not deleted: the list also has tasks that aren\u{2019}t settings. Move them to another list \
                        in Google Tasks first.
                        """
                    return false
                }
            }
            // Off first, or a run could put the list back.
            if record?.accountID == accountID { turnOff() }
            for list in lists {
                do { try await api.deleteTaskList(listId: list.id) } catch let error where Self.isGone(error) {}
                foundLists[accountID]?.removeAll { $0.id == list.id }
            }
            return true
        } catch {
            let reason = Self.problem(for: error) == .waitingForConnection ? "Google can\u{2019}t be reached. " : ""
            deleteError = "The synced settings were not deleted. \(reason)Try again later."
            return false
        }
    }

    /// Whether a list may be deleted: people can add tasks to it in Google.
    private func holdsOnlySettings(_ tasks: [TaskItem]) -> Bool {
        tasks.allSatisfy(SettingsSyncNotes.isSurelyTaskMenus)
    }

    /// The account left this device.
    func accountRemoved(_ accountID: String) {
        foundLists[accountID] = nil
        if offeredAccountIDs.contains(accountID) { offeredAccountIDs = [] }
        if record?.accountID == accountID {
            turnOff(note: "Settings sync is off because its account was removed.")
        }
    }

    /// Signed out. The record stays: signing back in to the same account
    /// continues where it stopped.
    func sessionEnded() {
        stopRuns()
        foundLists = [:]
        offeredAccountIDs = []
        problem = nil
        mistakes = []
    }

    private func stopRuns() {
        generation += 1
        run?.cancel()
        run = nil
        delayedRun?.cancel()
        delayedRun = nil
        needsAnotherRun = false
        restarts = 0
        written = [:]
        isWritingAgain = false
        isSyncing = false
        viewClashes = []
        postponedClashes = []
    }

    // MARK: When to sync

    /// Watches the app's settings from now on; a change is saved to the list
    /// a few seconds after the last one.
    func watchSettings() {
        guard isOn, let host else { return }
        watchID += 1
        let watch = watchID
        withObservationTracking {
            _ = host.currentAppSettings
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.watchID == watch else { return }
                self.watchSettings()
                self.settingsChanged()
            }
        }
    }

    private func settingsChanged() {
        if hasChangesToSave { syncLater() }
    }

    /// The user changed a task of `listID` in TaskMenu: what it says takes
    /// effect here without waiting for the next refresh.
    func listEdited(_ listID: String) {
        if let record, record.listID == listID { syncLater() }
    }

    private func syncLater() {
        delayedRun?.cancel()
        delayedRun = Task { [weak self, saveDelay] in
            try? await Task.sleep(for: saveDelay)
            guard !Task.isCancelled, let self else { return }
            self.delayedRun = nil
            self.syncSoon()
        }
    }

    /// What was set here, by hand or from the list.
    private static func localValues(of host: any SettingsSyncHost) -> SettingsSyncValues {
        let untouched = host.untouchedSettings
        return SettingsText.syncValues(of: host.currentAppSettings).filter { key, _ in
            !(key.hasPrefix("setting/") && untouched.contains(String(key.dropFirst("setting/".count))))
        }
    }

    /// Whether this device has values the list lacks.
    var hasChangesToSave: Bool {
        guard let record, let host else { return false }
        let local = Self.localValues(of: host)
        let isChanged = local.contains { key, value in
            record.base[key] != value && record.refused[key] != value
                && !viewClashes.contains { $0.mineKey == key && $0.mine == value }
        }
        return isChanged || record.base.keys.contains { $0.hasPrefix("view/") && local[$0] == nil }
    }

    /// Starts a sync without waiting for it.
    func syncSoon() {
        guard isOn else {
            if !hasDecided { Task { [weak self] in await self?.decideIfNew() } }
            return
        }
        Task { [weak self] in await self?.sync() }
    }

    /// Syncs once; a call during a run makes that run go around again.
    func sync() async {
        guard isOn else { return }
        if let run {
            needsAnotherRun = true
            await run.value
            return
        }
        let started = generation
        let task = Task { [weak self] in
            repeat {
                self?.needsAnotherRun = false
                await self?.syncOnce(generation: started)
            } while self?.needsAnotherRun == true && self?.generation == started
            guard let self, self.generation == started else { return }
            self.run = nil
        }
        run = task
        await task.value
    }

    // MARK: One sync

    private enum Stop: Error {
        /// Turned off, or signed out, during a request.
        case superseded
        case listDeleted
        /// Another device saved between reading the list and writing to it.
        case changedMeanwhile
    }

    private struct Written {
        var notes: String
        /// Each value written, with what the list had before.
        var before: [String: String?]
    }

    private func syncOnce(generation started: Int) async {
        guard let host, let accountID = record?.accountID else { return }
        guard host.canReachGoogleForSettings else {
            problem = .waitingForConnection
            return
        }
        guard let api = host.settingsSyncAPI(forAccountID: accountID) else {
            problem = .accountUnavailable
            return
        }
        isSyncing = true
        hasWritten = false
        defer {
            if generation == started { isSyncing = false }
            if hasWritten, let listID = record?.listID { host.settingsListSaved(listID) }
        }
        do {
            var (listID, tasks) = try await findList(api: api, accountID: accountID, generation: started)
            if lacksKnownViews(tasks) {
                // Google may not list a new task yet: look again before
                // taking views for deleted.
                try await Task.sleep(for: secondLookDelay)
                try check(started)
                tasks = try await api.listTasks(listId: listID, showCompleted: true, showHidden: true)
                try check(started)
            }
            try await merge(tasks, listID: listID, api: api, host: host, generation: started)
            try await updateDefaultsTask(tasks, listID: listID, api: api, generation: started)
            if record?.owesAboutTask == true {
                // Last, so that Google shows it on top. Only once: whoever
                // deletes it doesn't want it.
                _ = try await api.createTask(
                    listId: listID, title: SettingsSyncNotes.aboutTitle, notes: SettingsSyncNotes.about, due: nil, parentId: nil
                )
                try check(started)
                record?.owesAboutTask = nil
            }
            await deleteOwnSpareList(besides: listID, api: api, accountID: accountID, generation: started)
            guard generation == started else { return }
            record?.lastSync = now()
            problem = nil
            restarts = 0
            try await lookAgain(listID: listID, api: api, host: host, generation: started)
        } catch Stop.superseded {
        } catch Stop.changedMeanwhile {
            restarts += 1
            needsAnotherRun = true
        } catch Stop.listDeleted {
            turnOff(note: """
                Settings sync turned itself off because the \u{201C}\(Self.listTitle)\u{201D} list was deleted \
                from Google Tasks. Your settings are unchanged.
                """)
        } catch {
            guard generation == started else { return }
            problem = Self.problem(for: error)
        }
    }

    /// Google takes a whole task, so a device that read it before this one
    /// wrote and writes after it takes this one's change out again. A little
    /// later, puts back what is as it was before.
    private func lookAgain(
        listID: String, api: any TasksAPIProtocol, host: any SettingsSyncHost, generation started: Int
    ) async throws {
        let written = written
        self.written = [:]
        guard !written.isEmpty, !isWritingAgain else {
            isWritingAgain = false
            return
        }
        try await Task.sleep(for: secondLookDelay)
        try check(started)
        let tasks = try await api.listTasks(listId: listID, showCompleted: true, showHidden: true)
        try check(started)
        guard let known = record else { return }
        let remote = SettingsSyncRemote(
            tasks: tasks, pageTaskIDs: known.pageTaskIDs,
            lastGood: Self.localValues(of: host).merging(known.base) { $1 }, names: host.settingsNames
        )
        for (page, sent) in written {
            guard let task = remote.pages[page], task.notes != sent.notes else { continue }
            for (key, before) in sent.before where remote.values[key] != known.base[key] {
                // The same setting changed elsewhere: the last one counts. In
                // a view the next run merges what each device changed.
                guard remote.values[key] == before || key.hasPrefix("view/") else { continue }
                record?.base[key] = before
                isWritingAgain = true
                needsAnotherRun = true
            }
        }
    }

    private func lacksKnownViews(_ tasks: [TaskItem]) -> Bool {
        let ids = Set(tasks.map(\.id))
        return (record?.pageTaskIDs ?? [:]).contains { $0.key.hasPrefix("view/") && !ids.contains($0.value) }
    }

    private func check(_ started: Int) throws {
        guard generation == started, isOn else { throw Stop.superseded }
    }

    /// The settings list and its tasks: the one in use, else the account's,
    /// else a new one. Of several, every device takes the lowest ID.
    private func findList(
        api: any TasksAPIProtocol, accountID: String, generation started: Int
    ) async throws -> (String, [TaskItem]) {
        let lists = try await api.listTaskLists()
        try check(started)
        _ = hidingSettingsLists(lists, accountID: accountID)
        guard let list = foundLists[accountID]?.min(by: { $0.id < $1.id }) else {
            guard let listID = record?.listID else {
                let list = try await api.createTaskList(title: Self.listTitle)
                try check(started)
                foundLists[accountID] = [list]
                record?.listID = list.id
                record?.createdListIDs.insert(list.id)
                record?.owesAboutTask = true
                return (list.id, [])
            }
            // Asked for by ID too: a list just made may not be listed yet.
            do {
                let tasks = try await api.listTasks(listId: listID, showCompleted: true, showHidden: true)
                try check(started)
                return (listID, tasks)
            } catch let error where Self.isGone(error) {
                try check(started)
                throw Stop.listDeleted
            }
        }
        if list.id != record?.listID {
            // Joining: nothing is known about this list yet.
            record?.listID = list.id
            record?.owesAboutTask = nil
            record?.defaultsVersion = nil
            record?.base = [:]
            record?.pageTaskIDs = [:]
            record?.createdTaskIDs = []
            record?.refused = [:]
        }
        let tasks = try await api.listTasks(listId: list.id, showCompleted: true, showHidden: true)
        try check(started)
        if !Self.isReserved(title: list.title) {
            // Under another name, devices without the sync would show it.
            let renamed = try await api.renameTaskList(listId: list.id, title: Self.listTitle)
            try check(started)
            foundLists[accountID] = foundLists[accountID]?.map { $0.id == renamed.id ? renamed : $0 }
        }
        return (list.id, tasks)
    }

    private func merge(
        _ tasks: [TaskItem], listID: String, api: any TasksAPIProtocol, host: any SettingsSyncHost, generation started: Int
    ) async throws {
        guard var known = record else { return }
        let names = host.settingsNames
        var local = Self.localValues(of: host)
        let available = Set(SettingsText.syncValues(of: host.currentAppSettings).keys)
        // A value kept in place of a refused one is a change once it changes.
        known.refused = known.refused.filter { local[$0.key] == $0.value }
        var remote = SettingsSyncRemote(
            tasks: tasks, pageTaskIDs: known.pageTaskIDs, lastGood: local.merging(known.base) { $1 },
            names: names
        )
        // Held back on both sides, as if neither view was there.
        let clashes = SettingsSyncViewClash.find(base: known.base, local: local, remote: remote.values)
        for clash in clashes {
            local[clash.mineKey] = nil
            remote.values[clash.syncedKey] = nil
        }
        if clashes != viewClashes { viewClashes = clashes }
        let plan = SettingsSyncMerge(
            base: known.base, local: local, remote: remote, refused: known.refused, available: available
        )
        mistakes = remote.mistakes

        // Here first, without a request in between.
        apply(plan, to: host)
        var updated = known
        updated.base.merge(plan.settled) { $1 }
        for key in plan.forgotten { updated.base[key] = nil }
        updated.pageTaskIDs = Dictionary(uniqueKeysWithValues: remote.pages.map { ($0.key.id, $0.value.id) })
        let settledHere = Self.localValues(of: host)
        for (key, value) in plan.toApply where !key.hasPrefix("view/") {
            updated.refused[key] = settledHere[key] == value ? nil : settledHere[key]
        }
        if updated != record { record = updated }

        // Then the list, one task at a time; what was sent is remembered, so
        // a lost connection only leaves the rest for the next sync.
        let changes = Dictionary(grouping: plan.toWrite) { SettingsSyncPage(key: $0.key) }
        let pages = changes.keys.compactMap { $0 }.sorted { ($0.order, $0.id) < ($1.order, $1.id) }
        let toReopen = remote.pages.filter { page, task in
            // Ticked by hand: open again. A view written by hand gets its ID.
            page != .accounts && !pages.contains(page) && !plan.pagesToDelete.contains(page)
                && (task.isCompleted || remote.pagesWithoutID.contains(page))
        }
        if !(pages.isEmpty && plan.pagesToDelete.isEmpty && toReopen.isEmpty), restarts < 3 {
            // Right before writing: what another device saved since is read
            // first, not written over.
            let latest = try await api.listTasks(listId: listID, showCompleted: true, showHidden: true)
            try check(started)
            guard Self.isSame(latest, tasks) else { throw Stop.changedMeanwhile }
        }
        for page in pages {
            let values = Dictionary(uniqueKeysWithValues: (changes[page] ?? []).map { ($0.key, $0.value) })
            let existing = remote.pages[page]
            guard let text = SettingsSyncNotes.write(values, to: page, existing: existing, read: remote.values, names: names)
            else {
                mistakes.append("\u{201C}\(Self.name(of: page, in: values))\u{201D} is too long for a Google task, so it isn\u{2019}t synced")
                continue
            }
            try await save(text, page: page, existing: existing, listID: listID, api: api, generation: started)
            record?.base.merge(values) { $1 }
            written[page] = Written(
                notes: text.notes, before: Dictionary(uniqueKeysWithValues: values.keys.map { ($0, remote.values[$0]) })
            )
        }
        for page in plan.pagesToDelete {
            guard let task = remote.pages[page] else { continue }
            try await delete(task, listID: listID, api: api, generation: started)
            record?.base[page.id] = nil
            record?.pageTaskIDs[page.id] = nil
        }
        for (page, task) in toReopen {
            var notes = task.notes ?? ""
            if case .view(let id) = page, remote.pagesWithoutID.contains(page) {
                notes = SettingsSyncNotes.addingID(id, to: notes)
            }
            try await save((task.title, notes), page: page, existing: task, listID: listID, api: api, generation: started)
        }
        for (page, task, isSame) in remote.repeated where record?.createdTaskIDs.contains(task.id) == true {
            if case .view = page, !isSame { continue }
            try await delete(task, listID: listID, api: api, generation: started)
        }
    }

    private static func isSame(_ tasks: [TaskItem], _ others: [TaskItem]) -> Bool {
        func text(_ tasks: [TaskItem]) -> [String: [String]] {
            Dictionary(tasks.map { ($0.id, [$0.title, $0.notes ?? "", $0.status.rawValue]) }, uniquingKeysWith: { $1 })
        }
        return text(tasks) == text(others)
    }

    /// Shows people what TaskMenu comes with. A device with an older version
    /// leaves a newer one's text alone.
    private func updateDefaultsTask(
        _ tasks: [TaskItem], listID: String, api: any TasksAPIProtocol, generation started: Int
    ) async throws {
        let version = SettingsDefaults.version
        let found = tasks.filter { SettingsDefaults.version(of: $0) != nil }.sorted { $0.id < $1.id }
        // Two devices can add one at the same time.
        for task in found.dropFirst() where record?.createdTaskIDs.contains(task.id) == true {
            try await delete(task, listID: listID, api: api, generation: started)
        }
        if var task = found.first {
            if let written = SettingsDefaults.version(of: task), written < version {
                task.notes = SettingsDefaults.taskNotes
                _ = try await api.updateTask(listId: listID, taskId: task.id, task: task)
                try check(started)
            }
        } else if (record?.defaultsVersion ?? 0) < version {
            let task = try await api.createTask(
                listId: listID, title: SettingsDefaults.taskTitle, notes: SettingsDefaults.taskNotes, due: nil, parentId: nil
            )
            try check(started)
            record?.createdTaskIDs.insert(task.id)
        }
        if record?.defaultsVersion != version { record?.defaultsVersion = version }
    }

    private func apply(_ plan: SettingsSyncMerge, to host: any SettingsSyncHost) {
        if !plan.toApply.isEmpty {
            host.applyAppSettings(SettingsText.settings(from: plan.toApply))
        }
        for id in plan.viewsToDelete { host.deleteView(id) }
    }

    private func save(
        _ text: (title: String, notes: String), page: SettingsSyncPage, existing: TaskItem?, listID: String,
        api: any TasksAPIProtocol, generation started: Int
    ) async throws {
        if var task = existing {
            task.title = text.title
            task.notes = text.notes
            task.status = .needsAction
            hasWritten = true
            _ = try await api.updateTask(listId: listID, taskId: task.id, task: task)
            try check(started)
        } else {
            hasWritten = true
            let task = try await api.createTask(
                listId: listID, title: text.title, notes: text.notes, due: nil, parentId: nil
            )
            try check(started)
            record?.pageTaskIDs[page.id] = task.id
            record?.createdTaskIDs.insert(task.id)
        }
    }

    private func delete(
        _ task: TaskItem, listID: String, api: any TasksAPIProtocol, generation started: Int
    ) async throws {
        hasWritten = true
        do { try await api.deleteTask(listId: listID, taskId: task.id) } catch let error where Self.isGone(error) {}
        try check(started)
        record?.createdTaskIDs.remove(task.id)
    }

    /// Two devices that turned the sync on together made a list each. This
    /// one now uses the other's; its own goes, unless someone put more in it.
    private func deleteOwnSpareList(
        besides listID: String, api: any TasksAPIProtocol, accountID: String, generation started: Int
    ) async {
        for list in foundLists[accountID] ?? [] where list.id != listID {
            guard record?.createdListIDs.contains(list.id) == true,
                  let tasks = try? await api.listTasks(listId: list.id, showCompleted: true, showHidden: true)
            else { continue }
            guard generation == started, holdsOnlySettings(tasks),
                  (try? await api.deleteTaskList(listId: list.id)) != nil, generation == started
            else { continue }
            record?.createdListIDs.remove(list.id)
            foundLists[accountID]?.removeAll { $0.id == list.id }
        }
    }

    private static func name(of page: SettingsSyncPage, in values: SettingsSyncValues) -> String {
        guard case .view = page, let view = values[page.id].flatMap(SettingsText.view(from:)) else { return page.title }
        return view.name
    }

    private static func isGone(_ error: Error) -> Bool {
        if case APIError.serverError(404, _) = error { return true }
        return false
    }

    private static func problem(for error: Error) -> Problem {
        switch error as? APIError {
        case .networkError: return .waitingForConnection
        case .unauthorized, .insufficientScope: return .accountUnavailable
        case .serverError(let code, _): return .failed("Google answered with error \(code).")
        case .decodingError, nil:
            return error is URLError ? .waitingForConnection : .failed(error.localizedDescription)
        }
    }
}
