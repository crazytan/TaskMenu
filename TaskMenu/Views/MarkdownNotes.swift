import AppKit

// The parser is in `Models/MarkdownParsing.swift`.

// MARK: - Rendering

/// Builds the styled, marker-free text that the editor's formatted notes
/// and the list preview show.
@MainActor
enum MarkdownNotesRenderer {
    /// Checklist boxes in the formatted notes are links with this scheme; the
    /// host toggles the box whose source offset follows the colon.
    static let checkboxURLScheme = "taskmenu-checkbox"

    static func checkboxURL(boxLocation: Int) -> URL? {
        URL(string: "\(checkboxURLScheme):\(boxLocation)")
    }

    /// The box offset a checkbox link points at, or nil for other links.
    static func checkboxLocation(from link: Any) -> Int? {
        let url = (link as? URL) ?? (link as? String).flatMap { URL(string: $0) }
        guard let url, url.scheme == checkboxURLScheme else { return nil }
        return Int(url.absoluteString.dropFirst(checkboxURLScheme.count + 1))
    }

    /// Marks each run of rendered text with the offset its first character has
    /// in the source.
    private static let sourceLocationKey = NSAttributedString.Key("TaskMenuMarkdownSourceLocation")

    /// Where in `source` the cursor goes for a click before character `index`
    /// of the rendered notes. List markers count as the start of their text.
    static func sourceLocation(ofRenderedIndex index: Int, in rendered: NSAttributedString, source: String) -> Int {
        let whole = NSRange(location: 0, length: rendered.length)
        let sourceLength = (source as NSString).length
        func start(of character: Int) -> Int? {
            guard NSLocationInRange(character, whole) else { return nil }
            var run = NSRange()
            let value = rendered.attribute(
                sourceLocationKey, at: character, longestEffectiveRange: &run, in: whole
            ) as? Int
            return value.map { $0 + index - run.location }
        }
        if let location = start(of: index) ?? start(of: index - 1) { return min(max(location, 0), sourceLength) }
        var next: Int?
        if index < rendered.length {
            let rest = NSRange(location: max(index, 0), length: rendered.length - max(index, 0))
            rendered.enumerateAttribute(sourceLocationKey, in: rest) { value, _, stop in
                next = value as? Int
                if next != nil { stop.pointee = true }
            }
        }
        return min(next ?? sourceLength, sourceLength)
    }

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
                        .backgroundColor: codeBackground,
                        sourceLocationKey: line.range.location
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
                lineOutput.append(inline(text, line.contentRange, attributes, appResolver: appResolver, marksSource: true))
            case .bullet:
                listStyle(line.indentLevel)
                lineOutput.append(NSAttributedString(string: "\u{2022}\t", attributes: attributes))
                lineOutput.append(inline(text, line.contentRange, attributes, appResolver: appResolver, marksSource: true))
            case .ordered(let marker):
                listStyle(line.indentLevel, markerWidth: markerWidth + 6 * scale)
                lineOutput.append(NSAttributedString(string: "\(marker)\t", attributes: attributes))
                lineOutput.append(inline(text, line.contentRange, attributes, appResolver: appResolver, marksSource: true))
            case .task(let isChecked, let box):
                listStyle(line.indentLevel, markerWidth: markerWidth + 2 * scale)
                var boxAttributes: [NSAttributedString.Key: Any] = [
                    .font: checkboxFont(for: font),
                    .foregroundColor: isChecked ? NSColor.controlAccentColor : NSColor.secondaryLabelColor,
                    // Else hovering the box shows its internal address.
                    .toolTip: isChecked ? "Mark incomplete" : "Mark complete"
                ]
                if let url = checkboxURL(boxLocation: box.location) {
                    boxAttributes[.link] = url
                }
                lineOutput.append(NSAttributedString(string: isChecked ? "\u{2611}" : "\u{2610}", attributes: boxAttributes))
                lineOutput.append(NSAttributedString(string: "\t", attributes: attributes))
                if isChecked {
                    attributes[.foregroundColor] = NSColor.secondaryLabelColor
                    attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                }
                lineOutput.append(inline(text, line.contentRange, attributes, appResolver: appResolver, marksSource: true))
            case .quote:
                paragraph.headIndent = 12 * scale
                attributes[.foregroundColor] = NSColor.secondaryLabelColor
                lineOutput.append(NSAttributedString(
                    string: "\u{258E} ",
                    attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor]
                ))
                lineOutput.append(inline(text, line.contentRange, attributes, appResolver: appResolver, marksSource: true))
            case .paragraph:
                lineOutput.append(inline(text, line.contentRange, attributes, appResolver: appResolver, marksSource: true))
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
        appResolver: TaskAppLinkResolver = .system,
        marksSource: Bool = false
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
        if marksSource {
            for shown in IndexSet(integersIn: 0..<output.length).subtracting(hidden).rangeView {
                output.addAttribute(sourceLocationKey, value: range.location + shown.lowerBound, range: NSRange(shown))
            }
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

    /// The list row's preview, see `markdownNotesPreview`: bold and
    /// italic kept, no links, since the row label does not open them. Reads
    /// only as much of the notes as fills `limit`, except for counting the
    /// checklist.
    static func preview(
        _ source: String,
        font: NSFont,
        color: NSColor,
        limit: Int = taskNotesPreviewCharacterLimit
    ) -> NSAttributedString? {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        return markdownNotesPreview(source, attributes: attributes, limit: limit) { text, range, isHeading in
            var lineAttributes = attributes
            if isHeading { lineAttributes[.font] = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
            let rendered = NSMutableAttributedString(attributedString: inline(text, range, lineAttributes))
            let whole = NSRange(location: 0, length: rendered.length)
            rendered.removeAttribute(.link, range: whole)
            rendered.removeAttribute(.underlineStyle, range: whole)
            rendered.removeAttribute(.backgroundColor, range: whole)
            rendered.addAttribute(.foregroundColor, value: color, range: whole)
            return rendered
        }
    }
}
