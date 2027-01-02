import Foundation

/// What TaskMenu comes with. The views are lines of text in
/// `Resources/DefaultViews.txt`. The settings list holds only the settings and
/// views someone changed: an update brings new defaults to everyone else, and
/// leaves the changed ones alone.
enum SettingsDefaults {
    /// Raise it when a default or a view in the file changes, so that the
    /// "Defaults" task is written again.
    static let version = 1

    static let settings = AppSettings(
        notesPreviewEnabled: true, markdownNotesEnabled: true, menuBarCounter: .off, reduceTransparency: false,
        textScale: TaskTextSize.normal, automaticUpdateChecks: true
    )

    static let viewsText: String = {
        #if os(Linux)
        // Built into the program by the Linux app's Package.swift.
        return String(decoding: PackageResources.DefaultViews_txt, as: UTF8.self)
        #else
        guard let url = Bundle.main.url(forResource: "DefaultViews", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else {
            assertionFailure("DefaultViews.txt is missing from the app")
            return ""
        }
        return text
        #endif
    }()

    static let views: [SavedView] = SettingsText.parsePage(
        viewsText, keys: [], current: AppSettings(), names: SettingsNames(), viewID: nil
    ).settings.views ?? []

    static func view(withID id: UUID) -> SavedView? { views.first { $0.id == id } }

    /// The default a task means that names a view but not its ID.
    static func view(named name: String) -> SavedView? {
        views.first { SettingsText.folded($0.name) == SettingsText.folded(name) }
    }

    // MARK: The "Defaults" task of the settings list

    static let taskTitle = "Defaults"

    /// It only shows people what they can change, each default on a line that
    /// starts with #. No space after the #: TaskMenu would show a heading.
    /// A task with a line that starts with "View:" or a setting's name can be
    /// read as settings, so no other line here may.
    /// The same in every build, or two of them would keep rewriting it.
    static let taskNotes: String = {
        let commented = { (lines: [String]) in lines.map { $0.isEmpty ? "" : "#\($0)" }.joined(separator: "\n") }
        let views = viewsText.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
            .filter { !SettingsText.isComment($0) && SettingsSyncNotes.name(of: $0) != "id" }
        let settings = [SettingsSyncPage.allDevices, .macs].map { page in
            "In the task \u{201C}\(page.title)\u{201D}\n" + commented(SettingsText.lines(of: Self.settings, in: page))
        }
        return """
            Version \(version)
            TaskMenu writes this task and ignores what it says.

            These are the views it comes with. To change one, copy its lines to the notes of a new task in this list, \
            without the #. Keep the name after View: as it is, because it says which view you change; with another name \
            you make a new view. Your view then stays as it is when TaskMenu is updated. Delete that task to get the \
            default back.

            \(commented(views).trimmingCharacters(in: .whitespacesAndNewlines))

            These are the settings it comes with. To change one here, copy its line to the task named above it \
            (make that task if it isn't there), without the #. The settings you change in TaskMenu get there by themselves.

            \(settings.joined(separator: "\n\n"))
            """
    }()

    /// The version a "Defaults" task was written by; nil for any other task,
    /// also one of that name that someone made.
    static func version(of task: TaskItem) -> Int? {
        guard SettingsText.folded(task.title) == SettingsText.folded(taskTitle),
              let first = SettingsSyncNotes.lines(of: task.notes ?? "").first
        else { return nil }
        let words = first.drop { $0 == "#" || $0.isWhitespace }.split(whereSeparator: \.isWhitespace)
        guard words.count == 2, words[0] == "Version" else { return nil }
        return Int(words[1])
    }
}
