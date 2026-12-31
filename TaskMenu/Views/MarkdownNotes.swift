import AppKit

// Markdown in task notes (#42). Display only: the notes string is never
// rewritten by rendering, so Google, search, and the saved cache keep the
// text exactly as typed. Ranges are UTF-16 (`NSString`) offsets throughout,
// ready for `NSAttributedString` and `NSTextView`.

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

// MARK: - Rendering

/// Builds the styled, marker-free text that the notes View mode and the
/// list preview show.
@MainActor
enum MarkdownNotesRenderer {
    /// The notes' font size at the normal text size, which the list columns
    /// are measured for.
    private static let normalPointSize: CGFloat = 13

    /// One font for both checklist boxes. The system font has a ticked box but
    /// no empty one, so left to font fallback the two differ in size.
    private static func checkboxFont(for font: NSFont) -> NSFont {
        let scale = font.pointSize / normalPointSize
        return NSFont(name: "AppleSymbols", size: 18 * scale) ?? .systemFont(ofSize: 15 * scale)
    }

    /// The grey behind code. Resolved each time it is drawn:
    /// `withAlphaComponent` alone would keep the light or dark variant that
    /// was current when the notes were rendered.
    private static let codeBackground = NSColor(name: nil) { appearance in
        var color = NSColor.clear
        appearance.performAsCurrentDrawingAppearance {
            color = NSColor.secondaryLabelColor.withAlphaComponent(0.12)
        }
        return color
    }

    static func render(
        _ source: String,
        font: NSFont,
        color: NSColor,
        appResolver: TaskAppLinkResolver = .system
    ) -> NSAttributedString {
        let text = source as NSString
        let output = NSMutableAttributedString()
        var previousWasBlank = true
        // The marker column grows with the text: a marker wider than its
        // column would push the item's text onto the next line.
        let scale = font.pointSize / normalPointSize
        let listIndentStep = 16 * scale
        let markerWidth = 18 * scale

        for line in MarkdownNotesParser.lines(in: source) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.paragraphSpacing = 2
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let lineOutput = NSMutableAttributedString()

            func listStyle(_ level: Int, markerWidth width: CGFloat = markerWidth) {
                let start = CGFloat(level) * listIndentStep
                paragraph.firstLineHeadIndent = start
                paragraph.headIndent = start + width
                paragraph.tabStops = [NSTextTab(textAlignment: .left, location: start + width)]
            }

            switch line.kind {
            case .fence:
                continue
            case .blank:
                // Runs of blank lines show as one.
                if previousWasBlank { continue }
                previousWasBlank = true
            case .code:
                let mono = NSFont.monospacedSystemFont(ofSize: font.pointSize - 1, weight: .regular)
                lineOutput.append(NSAttributedString(
                    string: text.substring(with: line.range),
                    attributes: [
                        .font: mono,
                        .foregroundColor: color,
                        .backgroundColor: codeBackground
                    ]
                ))
            case .rule:
                paragraph.lineBreakMode = .byClipping
                lineOutput.append(NSAttributedString(
                    string: String(repeating: "\u{2500}", count: 60),
                    attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor]
                ))
            case .heading(let level):
                let size = font.pointSize + CGFloat(max(0, 4 - level))
                attributes[.font] = NSFont.systemFont(ofSize: size, weight: .bold)
                lineOutput.append(inline(text, line.contentRange, attributes, appResolver: appResolver))
            case .bullet:
                listStyle(line.indentLevel)
                lineOutput.append(NSAttributedString(string: "\u{2022}\t", attributes: attributes))
                lineOutput.append(inline(text, line.contentRange, attributes, appResolver: appResolver))
            case .ordered(let marker):
                listStyle(line.indentLevel, markerWidth: markerWidth + 6 * scale)
                lineOutput.append(NSAttributedString(string: "\(marker)\t", attributes: attributes))
                lineOutput.append(inline(text, line.contentRange, attributes, appResolver: appResolver))
            case .task(let isChecked, _):
                listStyle(line.indentLevel, markerWidth: markerWidth + 2 * scale)
                let boxAttributes: [NSAttributedString.Key: Any] = [
                    .font: checkboxFont(for: font),
                    .foregroundColor: isChecked ? NSColor.controlAccentColor : NSColor.secondaryLabelColor
                ]
                lineOutput.append(NSAttributedString(string: isChecked ? "\u{2611}" : "\u{2610}", attributes: boxAttributes))
                lineOutput.append(NSAttributedString(string: "\t", attributes: attributes))
                if isChecked {
                    attributes[.foregroundColor] = NSColor.secondaryLabelColor
                    attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
                lineOutput.append(inline(text, line.contentRange, attributes, appResolver: appResolver))
            case .quote:
                paragraph.headIndent = 12 * scale
                attributes[.foregroundColor] = NSColor.secondaryLabelColor
                lineOutput.append(NSAttributedString(
                    string: "\u{258E} ",
                    attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor]
                ))
                lineOutput.append(inline(text, line.contentRange, attributes, appResolver: appResolver))
            case .paragraph:
                lineOutput.append(inline(text, line.contentRange, attributes, appResolver: appResolver))
            }
            if line.kind != .blank { previousWasBlank = false }

            if output.length > 0 {
                output.append(NSAttributedString(string: "\n", attributes: [.font: font]))
            }
            let start = output.length
            output.append(lineOutput)
            output.addAttribute(
                .paragraphStyle,
                value: paragraph,
                range: NSRange(location: start, length: output.length - start)
            )
        }
        styleBareLinks(in: output, appResolver: appResolver)
        return output
    }

    /// The content of one line with its inline styles applied and markers removed.
    static func inline(
        _ text: NSString,
        _ range: NSRange,
        _ attributes: [NSAttributedString.Key: Any],
        appResolver: TaskAppLinkResolver = .system
    ) -> NSAttributedString {
        let output = NSMutableAttributedString(string: text.substring(with: range), attributes: attributes)
        let spans = MarkdownNotesParser.inlineSpans(in: text, range: range)
        func local(_ r: NSRange) -> NSRange { NSRange(location: r.location - range.location, length: r.length) }

        for span in spans {
            let spanRange = local(span.range)
            switch span.kind {
            case .bold:
                addTrait(.boldFontMask, to: output, in: spanRange)
            case .italic:
                addTrait(.italicFontMask, to: output, in: spanRange)
            case .strikethrough:
                output.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: spanRange)
            case .code:
                let size = (attributes[.font] as? NSFont)?.pointSize ?? 13
                output.addAttributes([
                    .font: NSFont.monospacedSystemFont(ofSize: size - 1, weight: .regular),
                    .backgroundColor: codeBackground
                ], range: spanRange)
            case .link(let url):
                // An app link with no app to open it stays plain text, as
                // detected links do.
                if TaskLinkOpener.isAppLink(url), appResolver.appName(url) == nil { continue }
                output.addAttributes(linkAttributes(url), range: spanRange)
            }
        }
        // Merged, so no character is deleted twice, and deleted from the end,
        // so earlier ranges stay valid.
        var hidden = IndexSet()
        for marker in spans.flatMap(\.markerRanges).map(local) {
            hidden.insert(integersIn: marker.location..<NSMaxRange(marker))
        }
        for marker in hidden.rangeView.reversed() {
            output.deleteCharacters(in: NSRange(marker))
        }
        return output
    }

    private static func linkAttributes(_ url: URL) -> [NSAttributedString.Key: Any] {
        [
            .link: url,
            .foregroundColor: NSColor.linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue
        ]
    }

    private static func addTrait(_ trait: NSFontTraitMask, to string: NSMutableAttributedString, in range: NSRange) {
        string.enumerateAttribute(.font, in: range) { value, subrange, _ in
            guard let font = value as? NSFont else { return }
            let converted = NSFontManager.shared.convert(font, toHaveTrait: trait)
            string.addAttribute(.font, value: converted, range: subrange)
        }
    }

    /// Plain web and mail addresses stay clickable, as in the editor today.
    private static func styleBareLinks(in string: NSMutableAttributedString, appResolver: TaskAppLinkResolver) {
        for link in taskTextLinks(in: string.string, appResolver: appResolver) {
            var alreadyLinked = false
            string.enumerateAttribute(.link, in: link.range) { value, _, stop in
                if value != nil {
                    alreadyLinked = true
                    stop.pointee = true
                }
            }
            guard !alreadyLinked else { continue }
            string.addAttributes(linkAttributes(link.url), range: link.range)
        }
    }

    /// The list row's preview: markers removed, bold and italic
    /// kept, lines joined with " · ", and checklists summed up as "✓ 1/3 done" where the checklist starts.
    /// No links: the row label does not open them. Reads only as much of the
    /// notes as fills `limit`, except for counting the checklist.
    static func preview(
        _ source: String,
        font: NSFont,
        color: NSColor,
        limit: Int = taskNotesPreviewCharacterLimit
    ) -> NSAttributedString? {
        let text = source as NSString
        let output = NSMutableAttributedString()
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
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
            var lineAttributes = attributes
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
                lineAttributes[.font] = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
            case .paragraph, .code:
                isText = true
            case .bullet, .ordered, .quote:
                break
            }
            let range = previewRange(of: line.contentRange, in: text, limit: limit)
            let content = line.kind == .code
                ? NSAttributedString(string: text.substring(with: range), attributes: lineAttributes)
                : inline(text, range, lineAttributes)
            let rendered = NSMutableAttributedString(attributedString: content)
            rendered.removeAttribute(.link, range: NSRange(location: 0, length: rendered.length))
            rendered.removeAttribute(.underlineStyle, range: NSRange(location: 0, length: rendered.length))
            rendered.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: rendered.length))
            rendered.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: rendered.length))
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
    /// four times that from its first visible character, which leaves room
    /// for markers and link targets. Inline parsing slows down on very long
    /// lines, and the list builds a preview for every row.
    private static func previewRange(of range: NSRange, in text: NSString, limit: Int) -> NSRange {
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
    /// preview line draw without the list's vibrancy, so it looked dimmer
    /// than other rows' previews in dark mode.
    static func checklistProgressText(_ progress: (done: Int, total: Int)) -> String {
        "\u{2713} \(progress.done)/\(progress.total) done"
    }

    private static func collapseWhitespace(in string: NSMutableAttributedString) {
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
}
