import AppKit

extension NSAttributedString.Key {
    /// URL of a detected link in a task-list title. Rows use their own key
    /// rather than `.link` because a non-selectable label does not open `.link`
    /// runs; the outline view opens them instead (see `TaskTitleLinkLabel`).
    static let taskLinkURL = NSAttributedString.Key("dev.crazytan.TaskMenu.taskLinkURL")
    /// "Open in Claude" on an app link in a task-list title; the row's label
    /// shows it while the pointer is over the link.
    static let taskLinkToolTip = NSAttributedString.Key("dev.crazytan.TaskMenu.taskLinkToolTip")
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
        isCompleted: Bool,
        appResolver: TaskAppLinkResolver = .system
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
        for link in taskTextLinks(in: title, appResolver: appResolver) {
            attributed.addAttributes(
                [
                    .foregroundColor: isCompleted ? NSColor.linkColor.withAlphaComponent(0.5) : NSColor.linkColor,
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                    .taskLinkURL: link.url
                ],
                range: link.range
            )
            if let toolTip = openInToolTip(for: link) {
                attributed.addAttribute(.taskLinkToolTip, value: toolTip, range: link.range)
            }
        }
        return attributed
    }

    /// `text` for the blue of a selected row: links in link blue, and the
    /// notes' grey, would hardly show there.
    static func onSelection(_ text: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        result.addAttribute(
            .foregroundColor, value: NSColor.alternateSelectedControlTextColor, range: NSRange(location: 0, length: result.length)
        )
        return result
    }

    /// Marks the links in an editable plain-text view (the task editor's notes)
    /// with `.link`, replacing earlier marks, so they follow edits. `NSTextView`
    /// draws and opens `.link` runs itself; `string` stays the plain text.
    static func applyLinks(to textView: NSTextView, appResolver: TaskAppLinkResolver = .system) {
        // Leave text alone mid-composition (input methods); the next change re-marks it.
        guard let storage = textView.textStorage, !textView.hasMarkedText() else { return }
        let fullRange = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.removeAttribute(.link, range: fullRange)
        storage.removeAttribute(.toolTip, range: fullRange)
        for link in taskTextLinks(in: storage.string, appResolver: appResolver) {
            storage.addAttribute(.link, value: link.url, range: link.range)
            if let toolTip = openInToolTip(for: link) {
                storage.addAttribute(.toolTip, value: toolTip, range: link.range)
            }
        }
        storage.endEditing()
        // Typing right after a link must not extend it.
        textView.typingAttributes.removeValue(forKey: .link)
        textView.typingAttributes.removeValue(forKey: .toolTip)
    }

    /// "Open in Claude" for an app link; nil for web and mail links.
    static func openInToolTip(for link: TaskTextLink) -> String? {
        link.appName.map { "Open in \($0)" }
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

    /// "Open in Claude" when `point` is over an app link, if any.
    func linkToolTip(at point: NSPoint) -> String? {
        let text = attributedStringValue
        guard let url = linkURL(at: point), text.length > 0 else { return nil }
        var toolTip: String?
        text.enumerateAttribute(.taskLinkURL, in: NSRange(location: 0, length: text.length)) { value, range, stop in
            guard (value as? URL) == url else { return }
            toolTip = text.attribute(.taskLinkToolTip, at: range.location, effectiveRange: nil) as? String
            stop.pointee = true
        }
        return toolTip
    }

    /// The label's own tooltip (the row sets the full title); over an app
    /// link it is swapped for `linkToolTip(at:)` while the pointer is there.
    var rowToolTip: String? {
        didSet { toolTip = rowToolTip }
    }

    private var toolTipTrackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let toolTipTrackingArea { removeTrackingArea(toolTipTrackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        toolTipTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        let wanted = linkToolTip(at: point) ?? rowToolTip
        if toolTip != wanted { toolTip = wanted }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if toolTip != rowToolTip { toolTip = rowToolTip }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        for region in linkRegions() {
            addCursorRect(region.rect, cursor: .pointingHand)
        }
    }
}

/// What the confirmation shows before an app link opens: the app that will
/// open it and the full URL.
struct TaskAppLinkConfirmation: Equatable, Sendable {
    let appName: String
    let url: URL

    /// "Open this link in Claude?" with the full URL and the app's icon.
    /// Return and Escape cancel, so only a deliberate press of "Open" hands
    /// the link to the app. The button leaves the app's name to the title: a
    /// long one ("Visual Studio Code") doesn't fit on it.
    var alert: InAppAlert {
        InAppAlert(
            icon: .application(opening: url),
            title: "Open this link in \(appName)?",
            message: url.absoluteString,
            buttons: [.cancel, InAppAlert.Button(title: "Open", role: .regular)]
        )
    }
}

/// Opens a link clicked in a task's title or notes. Web and mail links open
/// at once, as before. An app link (any scheme other than `http`, `https` and
/// `mailto`) asks first: task text isn't always written by the user (tasks
/// assigned from Docs comments or Chat spaces, Gmail's "Add to Tasks"), and
/// unlike a browser, `NSWorkspace` hands the URL straight to the app.
/// Tests inject `confirmAppLink` and `openURL` so nothing really opens.
@MainActor
struct TaskLinkOpener {
    var appResolver: TaskAppLinkResolver
    /// Asks, then calls back with true to open.
    var confirmAppLink: @MainActor (TaskAppLinkConfirmation, @escaping @MainActor (Bool) -> Void) -> Void
    var openURL: @MainActor (URL) -> Void

    /// Asks through `alerts`, normally `AppState.alerts`, which the popover
    /// draws. With a service nothing draws, app links never open.
    static func system(alerts: AlertService = AlertService()) -> TaskLinkOpener {
        TaskLinkOpener(
            appResolver: .system,
            confirmAppLink: { confirmation, answer in
                alerts.present(confirmation.alert) { answer($0.role != .cancel) }
            },
            openURL: { NSWorkspace.shared.open($0) }
        )
    }

    /// Web and mail links open without asking; everything else is an app link.
    nonisolated static func isAppLink(_ url: URL) -> Bool {
        !["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "")
    }

    /// Opens `url`, asking first for an app link.
    func open(_ url: URL) {
        guard Self.isAppLink(url) else {
            openURL(url)
            return
        }
        let appName = appResolver.appName(url) ?? url.scheme ?? "another app"
        confirmAppLink(TaskAppLinkConfirmation(appName: appName, url: url)) { [openURL] confirmed in
            if confirmed { openURL(url) }
        }
    }

    /// `open(_:)` for a click `NSTextView` reports: an app link asks once the
    /// text view has finished with the click, so nothing it still does takes
    /// focus, and with it Return and Escape, from the question.
    func openAfterCurrentEvent(_ url: URL) {
        guard Self.isAppLink(url) else {
            open(url)
            return
        }
        RunLoop.main.perform {
            MainActor.assumeIsolated {
                open(url)
            }
        }
    }
}
