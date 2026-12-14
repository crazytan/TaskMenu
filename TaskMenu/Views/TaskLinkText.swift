import AppKit

extension NSAttributedString.Key {
    /// URL of a detected link in a task-list title. Rows use their own key
    /// rather than `.link` because a non-selectable label does not open `.link`
    /// runs; the outline view opens them instead (see `TaskTitleLinkLabel`).
    static let taskLinkURL = NSAttributedString.Key("dev.crazytan.TaskMenu.taskLinkURL")
}

/// Link styling for task titles and notes. Only the displayed text gets link
/// attributes; the stored title and notes stay plain strings.
@MainActor
enum TaskLinkText {
    /// The attributed string a task-list row shows for `title`: the row's font
    /// and color, a strikethrough when completed, and link color plus underline
    /// on each detected link (dimmed when completed).
    static func attributedTitle(
        _ title: String,
        font: NSFont,
        color: NSColor,
        isCompleted: Bool
    ) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attributed = NSMutableAttributedString(
            string: title,
            attributes: [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: paragraph
            ]
        )
        if isCompleted {
            attributed.addAttribute(
                .strikethroughStyle,
                value: NSUnderlineStyle.single.rawValue,
                range: NSRange(location: 0, length: attributed.length)
            )
        }
        for link in taskTextLinks(in: title) {
            attributed.addAttributes(
                [
                    .foregroundColor: isCompleted ? NSColor.linkColor.withAlphaComponent(0.5) : NSColor.linkColor,
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                    .taskLinkURL: link.url
                ],
                range: link.range
            )
        }
        return attributed
    }

    /// Marks the links in an editable plain-text view (the task editor's notes)
    /// with `.link`, replacing earlier marks, so they follow edits. `NSTextView`
    /// draws and opens `.link` runs itself; `string` stays the plain text.
    static func applyLinks(to textView: NSTextView) {
        // Leave text alone mid-composition (input methods); the next change re-marks it.
        guard let storage = textView.textStorage, !textView.hasMarkedText() else { return }
        let fullRange = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.removeAttribute(.link, range: fullRange)
        for link in taskTextLinks(in: storage.string) {
            storage.addAttribute(.link, value: link.url, range: link.range)
        }
        storage.endEditing()
        // Typing right after a link must not extend it.
        textView.typingAttributes.removeValue(forKey: .link)
    }
}

/// One-line task title whose detected links (marked with `.taskLinkURL`) can be
/// clicked. The outline view sees row clicks first, so it asks the row's label
/// for a link under the pointer before treating the click as a row click.
@MainActor
final class TaskTitleLinkLabel: NSTextField {
    /// Each visible link's area in this label's coordinates (full label height)
    /// and its URL. Empty before layout or when the title has no links.
    func linkRegions() -> [(rect: NSRect, url: URL)] {
        let text = attributedStringValue
        guard text.length > 0, let cell, bounds.width > 0 else { return [] }

        var links: [(range: NSRange, url: URL)] = []
        text.enumerateAttribute(.taskLinkURL, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let url = value as? URL {
                links.append((range, url))
            }
        }
        guard !links.isEmpty else { return [] }

        // Lay the title out the way the label's cell draws it: one line,
        // truncated at the tail, with the cell's 2-pt line fragment padding.
        let textRect = cell.titleRect(forBounds: bounds)
        let storage = NSTextStorage(attributedString: text)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: textRect.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 2
        container.maximumNumberOfLines = 1
        container.lineBreakMode = .byTruncatingTail
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)

        return links.compactMap { link in
            let glyphRange = layoutManager.glyphRange(forCharacterRange: link.range, actualCharacterRange: nil)
            let glyphRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: container)
            let minX = textRect.minX + glyphRect.minX
            let maxX = min(textRect.minX + glyphRect.maxX, textRect.maxX)
            guard maxX > minX else { return nil }
            return (NSRect(x: minX, y: bounds.minY, width: maxX - minX, height: bounds.height), link.url)
        }
    }

    /// The link under `point` (in this label's coordinates), if any.
    func linkURL(at point: NSPoint) -> URL? {
        linkRegions().first { $0.rect.contains(point) }?.url
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        for region in linkRegions() {
            addCursorRect(region.rect, cursor: .pointingHand)
        }
    }
}
