import SwiftUI

/// Markdown notes as SwiftUI text. Only display: the notes stay as typed.
enum MarkdownText {
    /// One line of the formatted notes, or a whole code block.
    struct Block: Identifiable, Equatable {
        /// Where it starts in the notes.
        let id: Int
        let kind: MarkdownLine.Kind
        let indentLevel: Int
        var text: AttributedString
    }

    /// The notes in the order they show: no fence lines, and one blank line
    /// where there are several.
    static func blocks(in source: String) -> [Block] {
        let text = source as NSString
        var blocks: [Block] = []
        var continuesCode = false
        for line in MarkdownNotesParser.lines(in: source) {
            switch line.kind {
            case .fence:
                continuesCode = false
                continue
            case .blank where blocks.last?.kind ?? .blank == .blank:
                continue
            case .code:
                let code = AttributedString(text.substring(with: line.range))
                if continuesCode, let last = blocks.indices.last {
                    blocks[last].text += AttributedString("\n") + code
                } else {
                    blocks.append(Block(id: line.range.location, kind: .code, indentLevel: 0, text: code))
                }
                continuesCode = true
            default:
                blocks.append(Block(
                    id: line.range.location,
                    kind: line.kind,
                    indentLevel: line.indentLevel,
                    text: styled(inline(text, line.contentRange))
                ))
            }
        }
        return blocks
    }

    /// The preview under a task's title, by the same rules as on the Mac.
    static func preview(of source: String) -> AttributedString? {
        markdownNotesPreview(source) { text, range, isHeading in
            let line = inline(text, range)
            let whole = NSRange(location: 0, length: line.length)
            line.removeAttribute(.link, range: whole)
            if isHeading { add(.stronglyEmphasized, to: line, in: whole) }
            return line
        }
        .map(styled)
    }

    /// The content of one line with its styles and links, without the markers.
    private static func inline(_ text: NSString, _ range: NSRange) -> NSMutableAttributedString {
        let output = NSMutableAttributedString(string: text.substring(with: range))
        func local(_ other: NSRange) -> NSRange { NSRange(location: other.location - range.location, length: other.length) }

        let spans = MarkdownNotesParser.inlineSpans(in: text, range: range)
        for span in spans {
            switch span.kind {
            case .bold: add(.stronglyEmphasized, to: output, in: local(span.range))
            case .italic: add(.emphasized, to: output, in: local(span.range))
            case .strikethrough: add(.strikethrough, to: output, in: local(span.range))
            case .code: add(.code, to: output, in: local(span.range))
            case .link(let url): output.addAttribute(.link, value: url, range: local(span.range))
            }
        }
        // Merged, since bold and italic share the markers of "***both***", and
        // deleted from the end, so the earlier ranges stay valid.
        var hidden = IndexSet()
        for marker in spans.flatMap(\.markerRanges).map(local) {
            hidden.insert(integersIn: marker.location..<NSMaxRange(marker))
        }
        for marker in hidden.rangeView.reversed() { output.deleteCharacters(in: NSRange(marker)) }
        // Addresses typed as they are.
        for link in taskTextLinks(in: output.string) {
            var isLinked = false
            output.enumerateAttribute(.link, in: link.range) { value, _, _ in if value != nil { isLinked = true } }
            if !isLinked { output.addAttribute(.link, value: link.url, range: link.range) }
        }
        return output
    }

    private static func add(_ intent: InlinePresentationIntent, to string: NSMutableAttributedString, in range: NSRange) {
        string.enumerateAttribute(.inlinePresentationIntent, in: range) { value, subrange, _ in
            let current = (value as? NSNumber)?.uintValue ?? 0
            string.addAttribute(
                .inlinePresentationIntent, value: NSNumber(value: current | intent.rawValue), range: subrange
            )
        }
    }

    /// SwiftUI draws the intents itself, in the text's own font and size.
    private static func styled(_ string: NSAttributedString) -> AttributedString {
        (try? AttributedString(string, including: \.foundation)) ?? AttributedString(string.string)
    }
}
