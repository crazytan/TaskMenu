import AppKit

/// The task editor's title field (#33).
@MainActor
final class TaskTitleField: NSTextField {
    /// Most lines the field grows to before it scrolls inside itself.
    var maximumLines = 3

    static func singleParagraph(_ text: String) -> String {
        text
    }
}
