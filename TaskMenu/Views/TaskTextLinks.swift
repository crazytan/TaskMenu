#if os(macOS)
import AppKit
#endif
import Foundation
import os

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

    #if os(macOS)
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
    #else
    /// iOS tells only which apps the Info.plist names in advance are there, so
    /// app links stay plain text.
    static let system = TaskAppLinkResolver { _ in nil }
    #endif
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
