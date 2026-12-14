import AppKit

extension NSAttributedString.Key {
    static let taskLinkURL = NSAttributedString.Key("dev.crazytan.TaskMenu.taskLinkURL")
}

/// Stubs: link styling lands in the next commit.
@MainActor
enum TaskLinkText {
    static func attributedTitle(
        _ title: String,
        font: NSFont,
        color: NSColor,
        isCompleted: Bool
    ) -> NSAttributedString {
        NSAttributedString(string: title)
    }

    static func applyLinks(to textView: NSTextView) {}
}

@MainActor
final class TaskTitleLinkLabel: NSTextField {
    func linkRegions() -> [(rect: NSRect, url: URL)] {
        []
    }

    func linkURL(at point: NSPoint) -> URL? {
        nil
    }
}
