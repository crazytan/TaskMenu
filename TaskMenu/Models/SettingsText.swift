import Foundation

// The synced settings as plain text, one `Name: value` per line, so they can
// be read and changed by hand in Google Tasks, also on a phone: no quotes, no
// indentation, and capital letters and extra spaces don't matter.
//
//     Show notes in the task list: on
//     Format notes as Markdown: off
//
//     View: This week
//     Sort: Due date
//     List: Groceries (id abc, account 1234567890)
//
//     View: Today
//     Show: due today
//     All accounts: on
//     Sort: Due date
//
// A missing line leaves its setting alone, and a line that can't be read is
// skipped, and named, without touching the others. A view's `List:` lines are
// the exception: together they are the view's lists, unless one of them can't
// be read; then the view keeps the lists it has.
//
// The names and values are a file format, shared with devices that run other
// versions: they don't follow a label that changes in the app. "Due date" and
// "Due today" stay here although the app says "Scheduled".

/// The settings that are the same on every device. Nil is a setting this
/// build doesn't have, or that a change leaves alone.
struct AppSettings: Equatable, Sendable {
    var notesPreviewEnabled: Bool?
    var markdownNotesEnabled: Bool?
    var menuBarCounter: MenuBarCounterMode?
    var reduceTransparency: Bool?
    var textScale: Double?
    /// Only in the direct download, the one build that updates itself.
    var automaticUpdateChecks: Bool?
    var views: [SavedView]?
}

/// Names shown beside the IDs in the text.
struct SettingsNames: Equatable, Sendable {
    var listTitles: [String: String] = [:]
    /// The account of each known list, for a line that leaves it out.
    var listAccounts: [String: String] = [:]
}

private extension SavedViewSort {
    var textName: String { self == .dueDate ? "Due date" : displayName }
}

private extension MenuBarCounterMode {
    var textName: String {
        switch self {
        case .off: "Off"
        case .openTasks: "Open tasks"
        case .dueToday: "Due today"
        }
    }
}

private extension SavedViewFilter {
    var textName: String {
        switch self {
        case .all: "all"
        case .dueToday: "due today"
        case .scheduled: "scheduled"
        case .open: "open"
        case .completed: "completed"
        }
    }
}

enum SettingsText {
    // MARK: Writing

    /// The lines of one settings task.
    static func lines(of settings: AppSettings, in page: SettingsSyncPage) -> [String] {
        fields.filter { SettingsSyncPage(key: "setting/\($0.key)") == page }
            .compactMap { field in field.write(settings).map { "\(field.name): \($0)" } }
    }

    static func lines(of view: SavedView, names: SettingsNames) -> [String] {
        var lines = [
            "View: \(oneLine(view.name))",
            "ID: \(view.id.uuidString)",
            "Sort: \(view.sort.textName)",
            "Reverse order: \(onOff(view.isSortReversed))",
            "Show completed: \(onOff(view.showsCompleted))",
            "Search: \(oneLine(view.searchText))"
        ]
        // Only where they say something: most views don't need them.
        if view.show != .all { lines.append("Show: \(view.show.textName)") }
        if view.includesEveryAccount { lines.append("All accounts: on") }
        for member in view.members {
            if member.includesAllLists {
                lines.append("All lists of account: \(member.accountID ?? "none")")
            }
            for listID in member.listIDs {
                lines.append("List: \(reference(listID, accountID: member.accountID, names: names))")
            }
        }
        let defaultList = view.defaultListID.map { reference($0, accountID: nil, names: names) }
        lines.append("New tasks go to: \(defaultList ?? "")")
        return lines
    }

    /// "Groceries (id abc, account 123)"
    private static func reference(_ listID: String, accountID: String?, names: SettingsNames) -> String {
        let account = accountID.map { ", account \($0)" } ?? ""
        return "\(oneLine(names.listTitles[listID] ?? "List")) (id \(listID)\(account))"
    }

    private static func oneLine(_ text: String) -> String {
        text.components(separatedBy: .newlines).joined(separator: " ")
    }

    // MARK: Reading

    /// People's own remarks, and the "Defaults" task: not read.
    static func isComment(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix("#")
    }

    /// Reads one task of the settings list. Only settings whose key is in
    /// `keys` belong there. `current` supplies what a view leaves out, and
    /// `viewID` is for a view written without its ID line.
    static func parsePage(
        _ text: String, keys: Set<String>, current: AppSettings, names: SettingsNames, viewID: UUID?
    ) -> (settings: AppSettings, skipped: [String]) {
        var reader = Reader(current: current, names: names, keys: keys, pageViewID: viewID)
        for (index, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            reader.read(line.trimmingCharacters(in: .whitespaces), number: index + 1)
        }
        reader.finishView()
        return (reader.settings, reader.skipped)
    }

    private struct Reader {
        private struct ViewBlock {
            var line: Int
            var id: UUID?
            var name: String
            /// Changes in reading order, applied once the ID line is known.
            var changes: [(inout SavedView) -> Void] = []
            var members: [SavedViewAccountMember] = []
            var hasUnreadableList = false
            var includesEveryAccount = false
        }

        let current: AppSettings
        let names: SettingsNames
        let keys: Set<String>
        let pageViewID: UUID?
        private(set) var settings = AppSettings()
        private(set) var skipped: [String] = []
        /// From a `View:` line to the next one.
        private var view: ViewBlock?
        /// The `View:` line was refused, so the lines after it say nothing.
        private var isViewRefused = false

        init(current: AppSettings, names: SettingsNames, keys: Set<String>, pageViewID: UUID?) {
            self.current = current
            self.names = names
            self.keys = keys
            self.pageViewID = pageViewID
        }

        mutating func read(_ line: String, number: Int) {
            guard !line.isEmpty, !SettingsText.isComment(line) else { return }
            guard let colon = line.firstIndex(of: ":") else {
                skipped.append("line \(number): \(quoted(line)) (needs \u{201C}name: value\u{201D})")
                return
            }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            let key = folded(name)

            if key == "view" {
                finishView()
                isViewRefused = value.isEmpty
                if isViewRefused {
                    refuse(name, value, number)
                } else {
                    view = ViewBlock(line: number, name: value)
                }
                return
            }
            guard !isViewRefused else { return }

            let result: LineResult
            if var block = view {
                result = readView(key, value, into: &block)
                if case .invalid = result, key == "list" || key == "all lists of account" {
                    block.hasUnreadableList = true
                }
                view = block
            } else {
                result = readSetting(key, value)
            }
            switch result {
            case .read: break
            case .invalid: refuse(name, value, number)
            case .unknown: skipped.append("line \(number): \(quoted(name)) (unknown setting)")
            }
        }

        private mutating func refuse(_ name: String, _ value: String, _ number: Int) {
            skipped.append("line \(number): \(name) (\(quoted(value)) is not a valid value)")
        }

        private mutating func readSetting(_ key: String, _ value: String) -> LineResult {
            // Another device uses it; nothing is wrong with the line.
            if otherVersionsNames.contains(key) { return .read }
            guard let field = SettingsText.fields.first(where: { folded($0.name) == key }), keys.contains(field.key)
            else { return .unknown }
            guard SettingsText.isAvailable(field.key) else { return .read }
            return field.read(value, &settings) ? .read : .invalid
        }

        private func readView(_ key: String, _ value: String, into view: inout ViewBlock) -> LineResult {
            switch key {
            case "id":
                guard let id = UUID(uuidString: unquoted(value)) else { return .invalid }
                view.id = id
            case "sort":
                guard let sort = SavedViewSort.allCases.first(where: { folded($0.textName) == folded(value) })
                else { return .invalid }
                view.changes.append { $0.sort = sort }
            case "reverse order":
                guard let isOn = boolean(value) else { return .invalid }
                view.changes.append { $0.isSortReversed = isOn }
            case "show completed":
                guard let isOn = boolean(value) else { return .invalid }
                view.changes.append { $0.showsCompleted = isOn }
            case "show":
                guard let show = SavedViewFilter.allCases.first(where: { $0.textName == folded(value) })
                else { return .invalid }
                view.changes.append { $0.show = show }
            case "all accounts":
                guard let isOn = boolean(value) else { return .invalid }
                view.includesEveryAccount = isOn
                view.changes.append { $0.includesEveryAccount = isOn }
            case "search":
                view.changes.append { $0.searchText = value }
            case "all lists of account":
                let value = unquoted(value)
                let isNone = folded(value) == "none"
                guard isNone || identifier(value) != nil else { return .invalid }
                let accountID = isNone ? nil : value
                if let index = view.members.firstIndex(where: { $0.accountID == accountID }) {
                    view.members[index].includesAllLists = true
                } else {
                    view.members.append(.init(accountID: accountID, includesAllLists: true, listIDs: []))
                }
            case "list":
                guard let list = listReference(value) else { return .invalid }
                let accountID = list.accountID ?? names.listAccounts[list.id]
                if let index = view.members.firstIndex(where: { $0.accountID == accountID }) {
                    view.members[index].listIDs.append(list.id)
                } else {
                    view.members.append(.init(accountID: accountID, includesAllLists: false, listIDs: [list.id]))
                }
            case "new tasks go to":
                if value.isEmpty {
                    view.changes.append { $0.defaultListID = nil }
                } else {
                    guard let list = listReference(value) else { return .invalid }
                    view.changes.append { $0.defaultListID = list.id }
                }
            default:
                return .unknown
            }
            return .read
        }

        mutating func finishView() {
            guard let block = view else { return }
            view = nil
            let known = (settings.views ?? []) + (current.views ?? [])
            // A block written without its ID means the view of that name.
            let blockID = block.id ?? pageViewID
            let existing = blockID.map { id in known.first { $0.id == id } }
                ?? known.first { $0.name == block.name }
                ?? known.first { folded($0.name) == folded(block.name) }
            guard existing != nil || !block.members.isEmpty || block.includesEveryAccount else {
                skipped.append("line \(block.line): View \(quoted(block.name)) (a new view needs its lists)")
                return
            }
            var view = existing ?? SavedView(
                id: blockID ?? UUID(), name: block.name, members: [], searchText: "",
                showsCompleted: false, sort: .dueDate, defaultListID: nil
            )
            view.name = block.name
            for change in block.changes { change(&view) }
            if !block.members.isEmpty, existing == nil || !block.hasUnreadableList {
                view.members = block.members
            }
            settings.views = (settings.views ?? []).filter { $0.id != view.id } + [view.forSync]
        }
    }

    private enum LineResult {
        case read
        case invalid
        case unknown
    }

    // MARK: Settings, one line each

    struct Field: Sendable {
        var key: String
        var name: String
        var write: @Sendable (AppSettings) -> String?
        /// False when the value can't be read.
        var read: @Sendable (String, inout AppSettings) -> Bool
    }

    static let fields: [Field] = [
        flag("notesPreviewEnabled", "Show notes in the task list", { $0.notesPreviewEnabled }) { $0.notesPreviewEnabled = $1 },
        flag("markdownNotesEnabled", "Format notes as Markdown", { $0.markdownNotesEnabled }) { $0.markdownNotesEnabled = $1 },
        Field(
            key: "menuBarCounter",
            name: "Show in menu bar",
            write: { $0.menuBarCounter?.textName },
            read: { value, settings in
                guard let mode = MenuBarCounterMode.allCases.first(where: { folded($0.textName) == folded(value) })
                else { return false }
                settings.menuBarCounter = mode
                return true
            }
        ),
        flag("reduceTransparency", "Reduce transparency", { $0.reduceTransparency }) { $0.reduceTransparency = $1 },
        Field(
            key: "textScale",
            name: "Text size",
            write: { $0.textScale.map { "\(Int(($0 * 100).rounded()))%" } },
            read: { value, settings in
                let digits = unquoted(value).replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)
                guard let percent = Double(digits), textPercents.contains(percent) else { return false }
                settings.textScale = TaskTextSize.snapped(percent / 100)
                return true
            }
        ),
        flag("automaticUpdateChecks", "Automatically check for updates", { $0.automaticUpdateChecks }) { $0.automaticUpdateChecks = $1 }
    ]

    /// Up to 200%, which other versions have: here it is the closest step,
    /// and the line stays as it is.
    private static let textPercents = 80.0...200.0

    /// Settings of versions with a window of its own, written in the same task.
    private static let otherVersionsNames: Set<String> = ["keep on top", "window shortcut"]

    private static func isAvailable(_ key: String) -> Bool {
        #if DIRECT_DOWNLOAD_BUILD
        true
        #else
        // No updater, and no switch for it, outside the direct download.
        key != "automaticUpdateChecks"
        #endif
    }

    private static func flag(
        _ key: String, _ name: String,
        _ get: @escaping @Sendable (AppSettings) -> Bool?,
        set: @escaping @Sendable (inout AppSettings, Bool) -> Void
    ) -> Field {
        Field(key: key, name: name, write: { get($0).map(onOff) }, read: { value, settings in
            guard let isOn = boolean(value) else { return false }
            set(&settings, isOn)
            return true
        })
    }

    // MARK: Values

    private static func onOff(_ isOn: Bool) -> String { isOn ? "on" : "off" }

    private static func boolean(_ value: String) -> Bool? {
        switch folded(value) {
        case "on", "yes", "true": true
        case "off", "no", "false": false
        default: nil
        }
    }

    /// Phones put curly quotes around things by themselves.
    static func unquoted(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'\u{201C}\u{201D}\u{2018}\u{2019}").union(.whitespaces))
    }

    /// Lowercased with single spaces and without surrounding quotes, straight
    /// or curly.
    static func folded(_ text: String) -> String {
        unquoted(text)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    static func quoted(_ text: String) -> String {
        "\u{201C}\(text.count > 40 ? String(text.prefix(40)) + "…" : text)\u{201D}"
    }

    /// Reads the IDs at the end of "Groceries (id abc, account 123)"; the
    /// title is only there to be read by people.
    private static func listReference(_ value: String) -> (id: String, accountID: String?)? {
        let value = unquoted(value)
        guard value.hasSuffix(")"), let open = value.range(of: "(id ", options: [.backwards, .caseInsensitive])
        else { return nil }
        let parts = value[open.upperBound...].dropLast().components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count <= 2, let id = identifier(parts[0]) else { return nil }
        guard parts.count == 2 else { return (id, nil) }
        guard parts[1].lowercased().hasPrefix("account "),
              let accountID = identifier(String(parts[1].dropFirst("account ".count)))
        else { return nil }
        return (id, accountID)
    }

    /// A Google list or account ID: not empty, reasonably short, and without
    /// spaces.
    private static func identifier(_ text: String) -> String? {
        guard !text.isEmpty, text.count <= 256,
              text.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
        else { return nil }
        return text
    }
}

extension SavedView {
    /// Two copies of a view that show the same thing are equal in this form.
    var forSync: SavedView {
        var view = self
        view.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        view.searchText = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        for index in view.members.indices where view.members[index].includesAllLists {
            view.members[index].listIDs = []
        }
        return view
    }
}
