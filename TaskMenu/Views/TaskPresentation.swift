import AppKit
import Foundation
import CoreGraphics

/// Sizes of the notes preview under a task row's title.
enum TaskRowNotesPreviewLayout {
    /// A row without a preview, unchanged from before previews existed.
    static let baseRowHeight: CGFloat = 34
    /// One line of the 11.5 pt preview text.
    static let lineHeight: CGFloat = 14
    /// The preview tucks this far up under the title's line box so the two
    /// read as one block.
    static let titleOverlap: CGFloat = 3
    static let fontSize: CGFloat = 11.5
    /// The label's own inset, both sides together.
    static let labelPadding: CGFloat = 4

    /// Most preview lines a row may take in a list `listWidth` wide (#63).
    static func maxLines(listWidth: CGFloat) -> Int {
        switch listWidth {
        case 560...: 3
        case 400...: 2
        default: 1
        }
    }

    /// Lines `text` takes when wrapped at `width`, from 1 to `maxLines`.
    /// `singleLineWidth` is its width unwrapped: most notes are clearly short
    /// or clearly long, and need no layout.
    static func wrappedLineCount(
        _ text: NSAttributedString,
        singleLineWidth: CGFloat,
        width: CGFloat,
        maxLines: Int
    ) -> Int {
        guard maxLines > 1, width > 0, singleLineWidth > width else { return 1 }
        guard singleLineWidth < width * CGFloat(maxLines) else { return maxLines }
        let height = text.boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height
        // One line of the same text, so the count doesn't depend on the font.
        let lineHeight = text.boundingRect(
            with: NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        ).height
        guard lineHeight > 0 else { return maxLines }
        return min(max(Int((height / lineHeight).rounded()), 2), maxLines)
    }

    /// Preview lines the row shows: none without notes, otherwise `maxLines`
    /// (0 when previews are off). Completed tasks keep theirs, dimmed.
    static func lineCount(for task: TaskItem, maxLines: Int) -> Int {
        guard maxLines > 0, taskHasNotesPreview(task) else { return 0 }
        return maxLines
    }

    /// The row's height at a text size of `scale`.
    static func rowHeight(previewLines: Int, scale: CGFloat = 1) -> CGFloat {
        guard previewLines > 0 else { return (baseRowHeight * scale).rounded() }
        return ((baseRowHeight - titleOverlap + CGFloat(previewLines) * lineHeight) * scale).rounded()
    }
}

struct TaskDetailDueDateState {
    var isEnabled: Bool
    var selection: Date

    init(task: TaskItem, defaultDate: @autoclosure () -> Date = Date()) {
        self.init(date: task.dueDate, defaultDate: defaultDate())
    }

    init(date: Date?, defaultDate: @autoclosure () -> Date = Date()) {
        if let date {
            isEnabled = true
            selection = date
        } else {
            isEnabled = false
            selection = defaultDate()
        }
    }

    mutating func enable(defaultDate: @autoclosure () -> Date = Date()) {
        guard !isEnabled else { return }
        isEnabled = true
        selection = defaultDate()
    }

    mutating func clear() {
        isEnabled = false
    }

    func applying(to task: TaskItem) -> TaskItem {
        var updatedTask = task
        if isEnabled {
            updatedTask.dueDate = selection
        } else {
            updatedTask.clearDueDate()
        }
        return updatedTask
    }
}
