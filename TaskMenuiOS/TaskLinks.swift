import Foundation

/// The web and email addresses of a title or of plain notes, found as on the
/// Mac (`taskTextLinks`).
enum TaskLinks {
    /// `text` with its addresses as links.
    static func linked(_ text: String) -> AttributedString {
        var linked = AttributedString(text)
        for link in taskTextLinks(in: text) {
            guard let range = Range(link.range, in: text),
                  let start = AttributedString.Index(range.lowerBound, within: linked),
                  let end = AttributedString.Index(range.upperBound, within: linked)
            else { continue }
            linked[start..<end].link = link.url
            linked[start..<end].underlineStyle = .single
        }
        return linked
    }

    /// An address as it was typed, and where it leads.
    struct Address: Identifiable, Equatable {
        let text: String
        let url: URL
        var id: URL { url }
    }

    /// Each address once, in the order of the text.
    static func addresses(in text: String) -> [Address] {
        var seen: Set<URL> = []
        return taskTextLinks(in: text).compactMap { link in
            guard seen.insert(link.url).inserted, let range = Range(link.range, in: text) else { return nil }
            return Address(text: String(text[range]), url: link.url)
        }
    }
}
