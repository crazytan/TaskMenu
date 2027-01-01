import Foundation

/// The list row's preview of Markdown notes, on the Mac and on iOS: markers
/// removed, lines joined with " · ", and checklists summed up as "✓ 1/3 done"
/// where the checklist starts. `inline` styles the content of one line
/// (`isHeading` for headings) the platform's way.
func markdownNotesPreview(
    _ source: String,
    attributes: [NSAttributedString.Key: Any] = [:],
    limit: Int = taskNotesPreviewCharacterLimit,
    inline: (_ text: NSString, _ range: NSRange, _ isHeading: Bool) -> NSMutableAttributedString
) -> NSAttributedString? {
    let text = source as NSString
    let output = NSMutableAttributedString()
    let separator = NSAttributedString(string: " \u{00B7} ", attributes: attributes)

    // Plain text lines run together with spaces, as without Markdown;
    // a dot separates headings, list items, and quotes.
    var previousWasText = false
    var progressShown = false
    MarkdownNotesParser.forEachLine(in: source) { line, stop in
        guard output.length < limit else {
            stop = true
            return
        }
        var isHeading = false
        var isText = false
        switch line.kind {
        case .task:
            // The checklist's progress goes where its first item is, so
            // it stays visible when the row cuts the notes.
            guard !progressShown else { return }
            progressShown = true
            let progress = MarkdownNotesParser.checklistProgress(in: source)
            if output.length > 0 { output.append(separator) }
            output.append(NSAttributedString(string: checklistProgressText(progress), attributes: attributes))
            previousWasText = false
            return
        case .blank, .fence, .rule:
            return
        case .heading:
            isHeading = true
        case .paragraph, .code:
            isText = true
        case .bullet, .ordered, .quote:
            break
        }
        let range = previewRange(of: line.contentRange, in: text, limit: limit)
        let rendered = line.kind == .code
            ? NSMutableAttributedString(string: text.substring(with: range), attributes: attributes)
            : inline(text, range, isHeading)
        collapseWhitespace(in: rendered)
        guard rendered.length > 0 else { return }
        if output.length > 0 {
            output.append(isText && previousWasText
                ? NSAttributedString(string: " ", attributes: attributes)
                : separator)
        }
        output.append(rendered)
        previousWasText = isText
    }

    if output.length > limit {
        let end = (output.string as NSString).rangeOfComposedCharacterSequence(at: limit).location
        output.deleteCharacters(in: NSRange(location: end, length: output.length - end))
        collapseWhitespace(in: output)
    }
    return output.length > 0 ? output : nil
}

/// The part of a line worth parsing for a preview of `limit` characters:
/// four times that from its first visible character, which leaves room for
/// markers and link targets. Inline parsing slows down on very long lines,
/// and the list builds a preview for every row.
private func previewRange(of range: NSRange, in text: NSString, limit: Int) -> NSRange {
    let visible = text.rangeOfCharacter(
        from: CharacterSet.whitespacesAndNewlines.inverted, options: [], range: range
    )
    guard visible.location != NSNotFound else { return NSRange(location: range.location, length: 0) }
    let end = NSMaxRange(range)
    guard end - visible.location > limit * 4 else {
        return NSRange(location: visible.location, length: end - visible.location)
    }
    let cut = text.rangeOfComposedCharacterSequence(at: visible.location + limit * 4).location
    return NSRange(location: visible.location, length: cut - visible.location)
}

/// "✓ 1/3 done". A check mark from the system font: "☑" made the whole
/// preview line draw without the Mac list's vibrancy, so it looked dimmer
/// than other rows' previews in dark mode.
private func checklistProgressText(_ progress: (done: Int, total: Int)) -> String {
    "\u{2713} \(progress.done)/\(progress.total) done"
}

private func collapseWhitespace(in string: NSMutableAttributedString) {
    let ns = string.string as NSString
    var index = ns.length - 1
    var runEnd = -1
    while index >= -1 {
        let isSpace = index >= 0 && CharacterSet.whitespacesAndNewlines.contains(
            Unicode.Scalar(ns.character(at: index)) ?? "a"
        )
        if isSpace {
            if runEnd < 0 { runEnd = index }
        } else if runEnd >= 0 {
            let run = NSRange(location: index + 1, length: runEnd - index)
            let atEdge = run.location == 0 || NSMaxRange(run) == ns.length
            string.replaceCharacters(in: run, with: atEdge ? "" : " ")
            runEnd = -1
        }
        index -= 1
    }
}
