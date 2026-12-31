import AppKit
import Foundation
import os
import CoreGraphics

/// Sizes of the notes preview under a task row's title.
enum TaskRowNotesPreviewLayout {
    /// A row without a preview, unchanged from before previews existed.
    static let baseRowHeight: CGFloat = 34
    /// One line of the 11.5 pt preview text.
    static let lineHeight: CGFloat = 14
    /// The preview tucks this far up under the title's line box so the two
    /// read as one block.
    static let titleOverlap: CGFloat = 3
    static let fontSize: CGFloat = 11.5
    /// The label's own inset, both sides together.
    static let labelPadding: CGFloat = 4

    /// Most preview lines a row may take in a list `listWidth` wide (#63).
    static func maxLines(listWidth: CGFloat) -> Int {
        switch listWidth {
        case 560...: 3
        case 400...: 2
        default: 1
        }
    }

    /// Lines `text` takes when wrapped at `width`, from 1 to `maxLines`.
    /// `singleLineWidth` is its width unwrapped: most notes are clearly short
    /// or clearly long, and need no layout.
    static func wrappedLineCount(
        _ text: NSAttributedString,
        singleLineWidth: CGFloat,
        width: CGFloat,
        maxLines: Int
    ) -> Int {
        guard maxLines > 1, width > 0, singleLineWidth > width else { return 1 }
        guard singleLineWidth < width * CGFloat(maxLines) else { return maxLines }
        let height = text.boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height
        // One line of the same text, so the count doesn't depend on the font.
        let lineHeight = text.boundingRect(
            with: NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height
        guard lineHeight > 0 else { return maxLines }
        return min(max(Int((height / lineHeight).rounded()), 2), maxLines)
    }

    /// Preview lines the row shows: none without notes, otherwise `maxLines`
    /// (0 when previews are off). Completed tasks keep theirs, dimmed.
    static func lineCount(for task: TaskItem, maxLines: Int) -> Int {
        guard maxLines > 0, taskHasNotesPreview(task) else { return 0 }
        return maxLines
    }

    /// The row's height at a text size of `scale`.
    static func rowHeight(previewLines: Int, scale: CGFloat = 1) -> CGFloat {
        guard previewLines > 0 else { return (baseRowHeight * scale).rounded() }
        return ((baseRowHeight - titleOverlap + CGFloat(previewLines) * lineHeight) * scale).rounded()
    }
}

struct TaskDetailDueDateState {
    var isEnabled: Bool
    var selection: Date

    init(task: TaskItem, defaultDate: @autoclosure () -> Date = Date()) {
        self.init(date: task.dueDate, defaultDate: defaultDate())
    }

    init(date: Date?, defaultDate: @autoclosure () -> Date = Date()) {
        if let date {
            isEnabled = true
            selection = date
        } else {
            isEnabled = false
            selection = defaultDate()
        }
    }

    mutating func enable(defaultDate: @autoclosure () -> Date = Date()) {
        guard !isEnabled else { return }
        isEnabled = true
        selection = defaultDate()
    }

    mutating func clear() {
        isEnabled = false
    }

    func applying(to task: TaskItem) -> TaskItem {
        var updatedTask = task
        if isEnabled {
            updatedTask.dueDate = selection
        } else {
            updatedTask.clearDueDate()
        }
        return updatedTask
    }
}

/// Built once (lazily, like every global) instead of per call: links are
/// detected twice per task-row render and on every keystroke in the notes
/// editor. `NSDataDetector` is immutable once created and safe to match with
/// from several threads at once (the SDK marks it `Sendable`), so one shared
/// instance needs no isolation.
private let taskLinkDetector = try? NSDataDetector(
    types: NSTextCheckingResult.CheckingType.link.rawValue
)

/// A web, mail or app link found in a task's title or notes. `range` is in
/// UTF-16 units, ready for `NSAttributedString`. `appName` names the app that
/// opens an app link (`claude://…` opens in Claude); nil for web and mail.
struct TaskTextLink: Equatable, Sendable {
    let range: NSRange
    let url: URL
    var appName: String? = nil
}

/// Which app links are clickable, and the app on this Mac that opens one.
/// Only the schemes in `allowedSchemes` are considered, because some apps act
/// on a link at once (join a call, run something) and macOS does not ask
/// first; one with no app to open it stays plain text, so a click never ends
/// in an error. Tests inject their own `appName`.
struct TaskAppLinkResolver: Sendable {
    static let allowedSchemes = [
        "claude", "slack", "zoommtg", "msteams", "notion", "obsidian",
        "things", "linear", "figma", "vscode", "message"
    ]

    /// The display name of the app that opens `url`, or nil when none does.
    let appName: @Sendable (URL) -> String?

    init(appName: @escaping @Sendable (URL) -> String?) {
        self.appName = appName
    }

    /// Asks Launch Services, once per scheme per launch: links are detected
    /// on every row render and every keystroke in the notes.
    static let system = TaskAppLinkResolver { url in
        guard let scheme = url.scheme?.lowercased() else { return nil }
        return systemAppNames.withLock { cache in
            if let cached = cache[scheme] { return cached }
            let name = NSWorkspace.shared.urlForApplication(toOpen: url).map {
                FileManager.default.displayName(atPath: $0.path)
                    .replacingOccurrences(of: ".app", with: "", options: [.anchored, .backwards])
            }
            cache[scheme] = .some(name)
            return name
        }
    }

    private static let systemAppNames = OSAllocatedUnfairLock<[String: String?]>(initialState: [:])
}

/// Finds the links in task text that TaskMenu makes clickable: `http(s)://` and
/// `www.` addresses, email addresses (as `mailto:`), and app links whose scheme
/// is in `TaskAppLinkResolver.allowedSchemes` and that an app on this Mac
/// opens. `NSDataDetector` also reports bare domains, but titles such as
/// "Update README.md" would then turn into links, so a web match has to start
/// with a scheme or `www.`, and an app link with its own scheme. The text
/// itself is never changed.
func taskTextLinks(in text: String, appResolver: TaskAppLinkResolver = .system) -> [TaskTextLink] {
    guard text.contains(where: { $0 == "." || $0 == ":" || $0 == "@" }),
          let detector = taskLinkDetector
    else {
        return []
    }

    let nsText = text as NSString
    let matches = detector.matches(in: text, options: [], range: NSRange(location: 0, length: nsText.length))
    return matches.compactMap { match in
        guard let url = match.url, let scheme = url.scheme?.lowercased() else { return nil }
        let matchedText = nsText.substring(with: match.range).lowercased()
        switch scheme {
        case "http", "https":
            let isExplicit = matchedText.hasPrefix("http://")
                || matchedText.hasPrefix("https://")
                || matchedText.hasPrefix("www.")
            return isExplicit ? TaskTextLink(range: match.range, url: url) : nil
        case "mailto":
            return TaskTextLink(range: match.range, url: url)
        case _ where TaskAppLinkResolver.allowedSchemes.contains(scheme):
            guard matchedText.hasPrefix(scheme + ":"), let appName = appResolver.appName(url) else { return nil }
            return TaskTextLink(range: match.range, url: url, appName: appName)
        default:
            return nil
        }
    }
}
