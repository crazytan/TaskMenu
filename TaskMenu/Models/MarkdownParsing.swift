import Foundation

// Markdown in task notes (#42). The notes string is never rewritten by
// rendering, only by typing, a format command or a ticked box, so Google,
// search, and the saved cache keep the text exactly as typed. Ranges are UTF-16
// (`NSString`) offsets throughout, ready for `NSAttributedString` and the text
// views.

private func markdownRegex(_ pattern: String) -> NSRegularExpression? {
    try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
}

// Built once; `NSRegularExpression` is immutable and safe to share.
private let headingRegex = markdownRegex(#"^ {0,3}(#{1,6})[ \t]+(.*)$"#)
private let taskRegex = markdownRegex(#"^([ \t]*)([-*+])[ \t]+(\[[ xX]\])(?:[ \t]+(.*))?$"#)
private let bulletRegex = markdownRegex(#"^([ \t]*)([-*+])[ \t]+(.*)$"#)
private let orderedRegex = markdownRegex(#"^([ \t]*)(\d{1,9})([.)])[ \t]+(.*)$"#)
private let quoteRegex = markdownRegex(#"^ {0,3}>[ \t]?(.*)$"#)
private let ruleRegex = markdownRegex(#"^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$"#)
// A backtick fence can't have more backticks on its line: "```npm install```"
// is a code span, not a block that swallows the rest of the note.
private let openingFenceRegex = markdownRegex(#"^ {0,3}(`{3,}(?=[^`]*$)|~{3,})"#)
private let closingFenceRegex = markdownRegex(#"^ {0,3}(`{3,}|~{3,})[ \t]*$"#)

private let codeSpanRegex = markdownRegex(#"(?<!`)(`+)(?!`)([^\n]+?)(?<!`)\1(?!`)"#)
// The target may hold balanced parentheses, as Wikipedia addresses do. An
// image ("![…](…)") stays as typed.
private let linkRegex = markdownRegex(#"(?<!!)\[([^\[\]\n]+)\]\(((?:[^()\s]|\((?:[^()\s]|\([^()\s]*\))*\))+)\)"#)
private let autolinkRegex = markdownRegex(#"<((?:https?|mailto):[^>\s]+)>"#)
private let bareAddressRegex: NSRegularExpression? = {
    // Something must follow an app scheme: "things:**now**" is bold text.
    let schemes = TaskAppLinkResolver.allowedSchemes.sorted().joined(separator: "|")
    return try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9])(?:https?://|mailto:|www\.|(?:"# + schemes + #"):(?![*_~]))[^\s<>\[\]`]+"#
            + #"|(?<![A-Za-z0-9._%+~-])[A-Za-z0-9._%+~-]{1,64}@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+"#,
        options: [.caseInsensitive]
    )
}()
private let boldItalicRegex = markdownRegex(#"(?<!\*)\*\*\*(?=[^\s*])(.+?)(?<=[^\s*])\*\*\*(?!\*)"#)
private let starBoldRegex = markdownRegex(#"\*\*(?=\S)(.+?)(?<=\S)\*\*(?!\*)"#)
private let underscoreBoldRegex = markdownRegex(#"(?<![_\w])__(?=[^\s_])(.+?)(?<=[^\s_])__(?![_\w])"#)
private let strikeRegex = markdownRegex(#"~~(?=\S)(.+?)(?<=\S)~~"#)
private let starItalicRegex = markdownRegex(#"(?<![*\w])\*(?=[^\s*])(.+?)(?<=[^\s*])\*(?![*\w])"#)
private let underscoreItalicRegex = markdownRegex(#"(?<![_\w])_(?=[^\s_])(.+?)(?<=[^\s_])_(?![_\w])"#)

private extension NSTextCheckingResult {
    /// The range of capture group `index`, or nil when the group did not take part.
    func group(_ index: Int) -> NSRange? {
        guard index < numberOfRanges else { return nil }
        let range = range(at: index)
        return range.location == NSNotFound ? nil : range
    }
}

/// One line of notes, classified by its block marker.
struct MarkdownLine: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case paragraph
        case blank
        case heading(level: Int)
        case bullet
        /// `marker` is the number and its delimiter as typed, such as `3.`.
        case ordered(marker: String)
        /// `boxRange` covers the `[ ]` or `[x]` in the source.
        case task(isChecked: Bool, boxRange: NSRange)
        case quote
        case rule
        /// A ``` or ~~~ fence line; not shown.
        case fence
        /// A line inside a fenced code block.
        case code
    }

    let kind: Kind
    /// The whole line, without its line break.
    let range: NSRange
    /// The text after the block marker (the whole line for paragraphs and code).
    let contentRange: NSRange
    /// List nesting level from leading whitespace (two spaces or one tab per level, at most 3).
    let indentLevel: Int
}

/// An inline style found inside a line's content.
struct MarkdownInlineSpan: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case bold
        case italic
        case strikethrough
        case code
        case link(URL)
    }

    let kind: Kind
    /// The span including its markers.
    let range: NSRange
    /// The marker characters, hidden in the rendered view.
    let markerRanges: [NSRange]
}

enum MarkdownNotesParser {
    static func lines(in source: String) -> [MarkdownLine] {
        var lines: [MarkdownLine] = []
        forEachLine(in: source) { line, _ in lines.append(line) }
        return lines
    }

    /// Calls `body` with each line in turn, until it sets `stop`.
    static func forEachLine(in source: String, _ body: (_ line: MarkdownLine, _ stop: inout Bool) -> Void) {
        // The enumeration is synchronous, though its block isn't marked so.
        withoutActuallyEscaping(body) { enumerateLines(in: source, $0) }
    }

    private static func enumerateLines(
        in source: String,
        _ body: @escaping (_ line: MarkdownLine, _ stop: inout Bool) -> Void
    ) {
        let text = source as NSString
        // The marker that opened the code block being read.
        var openFence: String?
        text.enumerateSubstrings(
            in: NSRange(location: 0, length: text.length),
            options: [.byLines, .substringNotRequired]
        ) { _, lineRange, _, stopEnumerating in
            func fenceLine(_ kind: MarkdownLine.Kind) -> MarkdownLine {
                MarkdownLine(kind: kind, range: lineRange, contentRange: lineRange, indentLevel: 0)
            }
            func fence(_ regex: NSRegularExpression?) -> String? {
                matches(regex, text, lineRange)?.group(1).map { text.substring(with: $0) }
            }
            let line: MarkdownLine
            if let opening = openFence {
                // Only the same marker, at least as long, closes a block.
                if let closing = fence(closingFenceRegex), closing.hasPrefix(opening) {
                    openFence = nil
                    line = fenceLine(.fence)
                } else {
                    line = fenceLine(.code)
                }
            } else {
                let first = firstVisibleUnit(in: text, lineRange)
                if first == "`" || first == "~", let opening = fence(openingFenceRegex) {
                    openFence = opening
                    line = fenceLine(.fence)
                } else {
                    line = classify(text, lineRange, first: first)
                }
            }
            var stop = false
            body(line, &stop)
            if stop { stopEnumerating.pointee = true }
        }
    }

    /// The first character of `range` that is not whitespace, or nil when
    /// the line is blank. Half of an emoji's surrogate pair counts as "a".
    private static func firstVisibleUnit(in text: NSString, _ range: NSRange) -> Unicode.Scalar? {
        for index in range.location..<NSMaxRange(range) {
            let scalar = Unicode.Scalar(text.character(at: index)) ?? "a"
            if !scalar.properties.isWhitespace { return scalar }
        }
        return nil
    }

    private static func matches(_ regex: NSRegularExpression?, _ text: NSString, _ range: NSRange) -> NSTextCheckingResult? {
        regex?.firstMatch(in: text as String, options: [], range: range)
    }

    private static func indentLevel(_ text: NSString, _ range: NSRange?) -> Int {
        guard let range, range.length > 0 else { return 0 }
        var width = 0
        for character in text.substring(with: range) {
            width += character == "\t" ? 2 : 1
        }
        return min(width / 2, 3)
    }

    /// `first` is the line's first visible character; most lines hold no
    /// marker there and need no pattern matching.
    private static func classify(_ text: NSString, _ lineRange: NSRange, first: Unicode.Scalar?) -> MarkdownLine {
        let lineEnd = NSRange(location: NSMaxRange(lineRange), length: 0)
        func line(_ kind: MarkdownLine.Kind, _ content: NSRange?, indent: NSRange? = nil) -> MarkdownLine {
            MarkdownLine(kind: kind, range: lineRange, contentRange: content ?? lineEnd, indentLevel: indentLevel(text, indent))
        }

        guard let first else { return line(.blank, lineRange) }
        guard "#-*+_>0123456789".unicodeScalars.contains(first) else { return line(.paragraph, lineRange) }
        if let match = matches(headingRegex, text, lineRange), let hashes = match.group(1) {
            return line(.heading(level: hashes.length), match.group(2))
        }
        // A rule before lists: "- - -" and "***" are rules, not bullets.
        if matches(ruleRegex, text, lineRange) != nil {
            return line(.rule, lineEnd)
        }
        if let match = matches(taskRegex, text, lineRange), let box = match.group(3) {
            let isChecked = text.substring(with: box).lowercased() == "[x]"
            return line(.task(isChecked: isChecked, boxRange: box), match.group(4), indent: match.group(1))
        }
        if let match = matches(bulletRegex, text, lineRange) {
            return line(.bullet, match.group(3), indent: match.group(1))
        }
        if let match = matches(orderedRegex, text, lineRange),
           let number = match.group(2), let delimiter = match.group(3) {
            let marker = text.substring(with: number) + text.substring(with: delimiter)
            return line(.ordered(marker: marker), match.group(4), indent: match.group(1))
        }
        if let match = matches(quoteRegex, text, lineRange) {
            return line(.quote, match.group(1))
        }
        return line(.paragraph, lineRange)
    }

    /// Inline styles inside `range` of `text`. Code spans, link targets, and
    /// addresses typed as they are (`https://…/my__file__name`) are literal:
    /// no other style starts or ends inside them.
    static func inlineSpans(in text: NSString, range: NSRange) -> [MarkdownInlineSpan] {
        guard range.length > 0 else { return [] }
        // Matched on the line alone, then moved to its place in `text`.
        let string = text.substring(with: range)
        let line = string as NSString
        let whole = NSRange(location: 0, length: line.length)
        var spans: [MarkdownInlineSpan] = []
        var protected: [NSRange] = []

        func allMatches(_ regex: NSRegularExpression?, in string: String) -> [NSTextCheckingResult] {
            regex?.matches(in: string, options: [], range: whole) ?? []
        }
        func intersectsProtected(_ candidate: NSRange) -> Bool {
            protected.contains { NSIntersectionRange(candidate, $0).length > 0 }
        }
        func conflicts(_ candidate: NSRange) -> Bool {
            protected.contains { other in
                let overlap = NSIntersectionRange(candidate, other)
                guard overlap.length > 0 else { return false }
                // Wrapping a whole protected run (bold around code) is fine.
                return !(candidate.location <= other.location && NSMaxRange(candidate) >= NSMaxRange(other))
            }
        }
        /// What is left of `outer` before and after `inner`.
        func markers(of outer: NSRange, around inner: NSRange) -> [NSRange] {
            [
                NSRange(location: outer.location, length: inner.location - outer.location),
                NSRange(location: NSMaxRange(inner), length: NSMaxRange(outer) - NSMaxRange(inner))
            ]
        }

        for match in allMatches(codeSpanRegex, in: string) {
            guard let content = match.group(2) else { continue }
            spans.append(MarkdownInlineSpan(
                kind: .code, range: match.range, markerRanges: markers(of: match.range, around: content)
            ))
            protected.append(match.range)
        }

        for match in allMatches(linkRegex, in: string) {
            guard !conflicts(match.range), let label = match.group(1), let target = match.group(2),
                  let url = markdownLinkURL(line.substring(with: target))
            else { continue }
            let hidden = markers(of: match.range, around: label)
            // Code may sit in the label, but not in the hidden target.
            guard !hidden.contains(where: intersectsProtected) else { continue }
            spans.append(MarkdownInlineSpan(kind: .link(url), range: match.range, markerRanges: hidden))
            protected.append(contentsOf: hidden)
        }

        for match in allMatches(autolinkRegex, in: string) {
            guard !intersectsProtected(match.range), let target = match.group(1),
                  let url = markdownLinkURL(line.substring(with: target))
            else { continue }
            spans.append(MarkdownInlineSpan(
                kind: .link(url), range: match.range, markerRanges: markers(of: match.range, around: target)
            ))
            protected.append(match.range)
        }

        // Emphasis is looked for with the literal parts blanked out, so none
        // of their characters can pass for a marker, and so are the markers
        // each pass uses up.
        let prose = NSMutableString(string: string)
        func blankOut(_ range: NSRange) {
            prose.replaceCharacters(in: range, with: String(repeating: "\u{FFFC}", count: range.length))
        }
        protected.forEach(blankOut)
        for match in allMatches(bareAddressRegex, in: string) {
            blankOut(addressRange(match.range, in: line))
        }

        func addWrapped(_ regex: NSRegularExpression?, kinds: [MarkdownInlineSpan.Kind]) {
            for match in allMatches(regex, in: String(prose)) {
                guard !conflicts(match.range), let content = match.group(1) else { continue }
                let hidden = markers(of: match.range, around: content)
                for kind in kinds {
                    spans.append(MarkdownInlineSpan(kind: kind, range: match.range, markerRanges: hidden))
                }
                protected.append(contentsOf: hidden)
                hidden.forEach(blankOut)
            }
        }
        addWrapped(boldItalicRegex, kinds: [.bold, .italic])
        addWrapped(starBoldRegex, kinds: [.bold])
        addWrapped(underscoreBoldRegex, kinds: [.bold])
        addWrapped(strikeRegex, kinds: [.strikethrough])
        addWrapped(starItalicRegex, kinds: [.italic])
        addWrapped(underscoreItalicRegex, kinds: [.italic])

        func placed(_ local: NSRange) -> NSRange {
            NSRange(location: local.location + range.location, length: local.length)
        }
        return spans
            .map { MarkdownInlineSpan(kind: $0.kind, range: placed($0.range), markerRanges: $0.markerRanges.map(placed)) }
            .sorted { $0.range.location < $1.range.location }
    }

    /// An address without the emphasis markers and punctuation around it, so
    /// `**https://example.com**` is still bold.
    private static func addressRange(_ range: NSRange, in text: NSString) -> NSRange {
        func isEdge(_ index: Int, _ edges: String) -> Bool {
            Unicode.Scalar(text.character(at: index)).map(edges.unicodeScalars.contains) ?? false
        }
        var start = range.location
        var end = NSMaxRange(range)
        while end > start, isEdge(end - 1, "*_~.,;:!?)'\"") { end -= 1 }
        while start < end, isEdge(start, "*_~") { start += 1 }
        return NSRange(location: start, length: end - start)
    }

    /// The URL a Markdown link may open: the same kinds as detected links
    /// (`http(s)`, `mailto`, `www.` addresses, and app links whose scheme is
    /// in `TaskAppLinkResolver.allowedSchemes`), nothing else. The renderer
    /// still drops an app link that no app on this Mac opens.
    static func markdownLinkURL(_ target: String) -> URL? {
        let lowered = target.lowercased()
        if let colon = lowered.firstIndex(of: ":"),
           TaskAppLinkResolver.allowedSchemes.contains(String(lowered[..<colon])) {
            return URL(string: target)
        }
        if lowered.hasPrefix("http://") || lowered.hasPrefix("https://") || lowered.hasPrefix("mailto:") {
            return URL(string: target)
        }
        if lowered.hasPrefix("www.") {
            return URL(string: "https://" + target)
        }
        return nil
    }

    /// Checklist progress: checked and total items.
    static func checklistProgress(in source: String) -> (done: Int, total: Int) {
        var done = 0
        var total = 0
        forEachLine(in: source) { line, _ in
            if case .task(let isChecked, _) = line.kind {
                total += 1
                if isChecked { done += 1 }
            }
        }
        return (done, total)
    }
}

// MARK: - Editing

/// One text change: replace `range` with `replacement`, then select `selection`.
struct MarkdownTextEdit: Equatable, Sendable {
    let range: NSRange
    let replacement: String
    let selection: NSRange

    /// The text after the edit (for tests and callers without a text view).
    func applied(to text: String) -> String {
        (text as NSString).replacingCharacters(in: range, with: replacement)
    }
}

enum MarkdownLinePrefix: Equatable, Sendable, CaseIterable {
    case heading
    case bullet
    case numbered
    case checklist
    case quote
}

/// A formatting command from a button.
enum TaskDetailNotesFormat: Equatable, Sendable {
    case bold
    case italic
    case strikethrough
    case code
    case link
    case line(MarkdownLinePrefix)
}

/// Pure text transforms behind the formatting buttons.
enum MarkdownEditing {
    static func edit(for format: TaskDetailNotesFormat, in text: String, selection: NSRange) -> MarkdownTextEdit {
        switch format {
        case .bold: toggleWrap("**", in: text, selection: selection)
        case .italic: toggleWrap("_", in: text, selection: selection)
        case .strikethrough: toggleWrap("~~", in: text, selection: selection)
        case .code: toggleWrap("`", in: text, selection: selection)
        case .link: insertLink(in: text, selection: selection)
        case .line(let prefix): toggleLinePrefix(prefix, in: text, selection: selection)
        }
    }

    /// Bold (`**`), italic (`_`), strikethrough (`~~`), or code (`` ` ``):
    /// wraps the selection, or unwraps it when it already is wrapped. With
    /// nothing selected it inserts a marker pair and puts the cursor inside.
    static func toggleWrap(_ marker: String, in text: String, selection: NSRange) -> MarkdownTextEdit {
        let ns = text as NSString
        let selection = textToFormat(selection, in: ns)
        let markerLength = (marker as NSString).length
        let selected = ns.substring(with: selection)
        if selection.length == 0 {
            return MarkdownTextEdit(
                range: selection,
                replacement: marker + marker,
                selection: NSRange(location: selection.location + markerLength, length: 0)
            )
        }
        let before = NSRange(location: selection.location - markerLength, length: markerLength)
        let after = NSRange(location: NSMaxRange(selection), length: markerLength)
        if before.location >= 0, NSMaxRange(after) <= ns.length,
           ns.substring(with: before) == marker, ns.substring(with: after) == marker {
            return MarkdownTextEdit(
                range: NSRange(location: before.location, length: NSMaxRange(after) - before.location),
                replacement: selected,
                selection: NSRange(location: before.location, length: selection.length)
            )
        }
        if selection.length >= markerLength * 2, selected.hasPrefix(marker), selected.hasSuffix(marker) {
            let inner = (selected as NSString).substring(
                with: NSRange(location: markerLength, length: selection.length - markerLength * 2)
            )
            return MarkdownTextEdit(
                range: selection,
                replacement: inner,
                selection: NSRange(location: selection.location, length: (inner as NSString).length)
            )
        }
        return MarkdownTextEdit(
            range: selection,
            replacement: marker + selected + marker,
            selection: NSRange(location: selection.location + markerLength, length: selection.length)
        )
    }

    /// `selection` without spaces and line breaks at its ends, and without the
    /// mark of a list or heading at its start: a line selected by a triple
    /// click has both. Markers next to white space format nothing, and markers
    /// before the line's own mark would take it out of the list.
    private static func textToFormat(_ selection: NSRange, in text: NSString) -> NSRange {
        let visible = CharacterSet.whitespacesAndNewlines.inverted
        let first = text.rangeOfCharacter(from: visible, options: [], range: selection)
        let last = text.rangeOfCharacter(from: visible, options: .backwards, range: selection)
        guard first.location != NSNotFound, last.location != NSNotFound else { return selection }
        var start = first.location
        let line = lineRangeWithoutBreak(for: NSRange(location: start, length: 0), in: text)
        let textStart = line.location + existingPrefix(of: text.substring(with: line)).length
        if start < textStart, textStart < NSMaxRange(last) { start = textStart }
        return NSRange(location: start, length: NSMaxRange(last) - start)
    }

    /// The lines `range` touches, without the last one's break (which is two
    /// characters in notes from Windows).
    private static func lineRangeWithoutBreak(for range: NSRange, in text: NSString) -> NSRange {
        var start = 0
        var contentsEnd = 0
        text.getLineStart(&start, end: nil, contentsEnd: &contentsEnd, for: range)
        return NSRange(location: start, length: contentsEnd - start)
    }

    /// Wraps the selection as `[selection](https://)` and selects the
    /// address placeholder, so typing or pasting replaces it. A selection
    /// that is itself an address becomes the target instead.
    static func insertLink(in text: String, selection: NSRange) -> MarkdownTextEdit {
        let ns = text as NSString
        let selection = textToFormat(selection, in: ns)
        let selected = ns.substring(with: selection)
        if MarkdownNotesParser.markdownLinkURL(selected) != nil {
            let replacement = "[](\(selected))"
            return MarkdownTextEdit(
                range: selection,
                replacement: replacement,
                selection: NSRange(location: selection.location + 1, length: 0)
            )
        }
        let label = selected.isEmpty ? "link" : selected
        let labelLength = (label as NSString).length
        let placeholder = "https://"
        return MarkdownTextEdit(
            range: selection,
            replacement: "[\(label)](\(placeholder))",
            selection: NSRange(location: selection.location + labelLength + 3, length: (placeholder as NSString).length)
        )
    }

    /// The block marker at the start of `line`: its leading whitespace, the
    /// marker's kind, and the length of whitespace plus marker.
    static func existingPrefix(of line: String) -> (indent: String, kind: MarkdownLinePrefix?, length: Int, bullet: String) {
        let ns = line as NSString
        let full = NSRange(location: 0, length: ns.length)
        func first(_ regex: NSRegularExpression?) -> NSTextCheckingResult? {
            regex?.firstMatch(in: line, options: [], range: full)
        }
        if let match = first(taskRegex), let box = match.group(3) {
            let indent = match.group(1).map { ns.substring(with: $0) } ?? ""
            let bullet = match.group(2).map { ns.substring(with: $0) } ?? "-"
            let contentStart = match.group(4)?.location ?? NSMaxRange(box)
            return (indent, .checklist, contentStart, bullet)
        }
        if let match = first(headingRegex), let content = match.group(2) {
            return ("", .heading, content.location, "-")
        }
        if let match = first(bulletRegex), let content = match.group(3), first(ruleRegex) == nil {
            let indent = match.group(1).map { ns.substring(with: $0) } ?? ""
            let bullet = match.group(2).map { ns.substring(with: $0) } ?? "-"
            return (indent, .bullet, content.location, bullet)
        }
        if let match = first(orderedRegex), let content = match.group(4) {
            let indent = match.group(1).map { ns.substring(with: $0) } ?? ""
            return (indent, .numbered, content.location, "-")
        }
        if let match = first(quoteRegex), let content = match.group(1) {
            return ("", .quote, content.location, "-")
        }
        return ("", nil, 0, "-")
    }

    private static func marker(for kind: MarkdownLinePrefix, number: Int) -> String {
        switch kind {
        case .heading: return "# "
        case .bullet: return "- "
        case .numbered: return "\(number). "
        case .checklist: return "- [ ] "
        case .quote: return "> "
        }
    }

    /// Turns every line the selection touches into `kind` (keeping list
    /// indentation), or back to plain text when all of them already are.
    static func toggleLinePrefix(_ kind: MarkdownLinePrefix, in text: String, selection: NSRange) -> MarkdownTextEdit {
        let ns = text as NSString
        let block = lineRangeWithoutBreak(for: selection, in: ns)
        let lines = ns.substring(with: block).components(separatedBy: "\n")
        let prefixes = lines.map(existingPrefix(of:))
        let removing = prefixes.allSatisfy { $0.kind == kind }

        var newLines: [String] = []
        var firstLineDelta = 0
        for (index, line) in lines.enumerated() {
            let prefix = prefixes[index]
            let body = (line as NSString).substring(from: prefix.length)
            let keepsIndent = kind != .heading && kind != .quote
            let newLine: String
            if removing {
                newLine = prefix.indent + body
            } else {
                newLine = (keepsIndent ? prefix.indent : "") + marker(for: kind, number: index + 1) + body
            }
            if index == 0 {
                firstLineDelta = (newLine as NSString).length - (line as NSString).length
            }
            newLines.append(newLine)
        }
        let replacement = newLines.joined(separator: "\n")
        let newSelection: NSRange
        if selection.length == 0 {
            newSelection = NSRange(location: max(block.location, selection.location + firstLineDelta), length: 0)
        } else {
            newSelection = NSRange(location: block.location, length: (replacement as NSString).length)
        }
        return MarkdownTextEdit(range: block, replacement: replacement, selection: newSelection)
    }

    /// Return inside a list, checklist, or quote: starts the next item, or
    /// ends the list when the current item is empty. Nil leaves Return alone.
    static func continueList(in text: String, selection: NSRange) -> MarkdownTextEdit? {
        guard selection.length == 0 else { return nil }
        let ns = text as NSString
        let lineRange = lineRangeWithoutBreak(for: selection, in: ns)
        let line = ns.substring(with: lineRange)
        let prefix = existingPrefix(of: line)
        guard let kind = prefix.kind, kind != .heading,
              selection.location >= lineRange.location + prefix.length
        else { return nil }

        let body = (line as NSString).substring(from: prefix.length)
        if body.trimmingCharacters(in: .whitespaces).isEmpty {
            // An empty item ends the list: drop its marker, no new line.
            return MarkdownTextEdit(
                range: lineRange,
                replacement: "",
                selection: NSRange(location: lineRange.location, length: 0)
            )
        }
        let next: String
        switch kind {
        case .checklist: next = "\(prefix.indent)\(prefix.bullet) [ ] "
        case .bullet: next = "\(prefix.indent)\(prefix.bullet) "
        case .numbered:
            let digits = line.drop(while: { $0 == " " || $0 == "\t" }).prefix(while: \.isNumber)
            let delimiter = line.drop(while: { $0 == " " || $0 == "\t" }).dropFirst(digits.count).first ?? "."
            next = "\(prefix.indent)\((Int(digits) ?? 0) + 1)\(delimiter) "
        case .quote: next = "> "
        case .heading: return nil
        }
        let insertion = "\n" + next
        return MarkdownTextEdit(
            range: selection,
            replacement: insertion,
            selection: NSRange(location: selection.location + (insertion as NSString).length, length: 0)
        )
    }

    /// Flips the checklist box at `boxLocation` (`[ ]` ↔ `[x]`). Nil when no
    /// checklist item's box starts there.
    static func toggleCheckbox(in text: String, boxLocation: Int) -> String? {
        for line in MarkdownNotesParser.lines(in: text) {
            guard case .task(let isChecked, let box) = line.kind, box.location == boxLocation else { continue }
            return (text as NSString).replacingCharacters(in: box, with: isChecked ? "[ ]" : "[x]")
        }
        return nil
    }
}
