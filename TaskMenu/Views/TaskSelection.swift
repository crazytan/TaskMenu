import AppKit

/// Rules for the tasks selected in a list, kept free of views for tests.
enum TaskSelectionRules {
    /// A plain click opens the task. A ⌘- or ⇧-click only changes the
    /// selection, and so does a click while several tasks are selected, which
    /// leaves the clicked one selected.
    static func opensOnClick(modifiers: NSEvent.ModifierFlags, selectedCount: Int) -> Bool {
        modifiers.isDisjoint(with: [.command, .shift]) && selectedCount <= 1
    }

    /// Whether the tasks are to be marked done, or, when all of them already
    /// are, not done.
    static func completionTarget(for tasks: [TaskItem]) -> Bool {
        !tasks.allSatisfy(\.isCompleted)
    }

    /// `subtaskCount` counts the subtasks that go with the tasks without being
    /// among them.
    static func deleteAlert(for tasks: [TaskItem], subtaskCount: Int) -> InAppAlert {
        if tasks.count == 1, let task = tasks.first {
            return TaskDetailEditing.deleteAlert(
                title: task.title.trimmingCharacters(in: .whitespacesAndNewlines),
                subtaskCount: subtaskCount
            )
        }
        let subtasks = switch subtaskCount {
        case 0: ""
        case 1: "Their subtask will be deleted too. "
        default: "Their \(subtaskCount) subtasks will be deleted too. "
        }
        return InAppAlert(
            icon: .warning,
            title: "Delete \(tasks.count) tasks?",
            message: subtasks + "This can't be undone.",
            buttons: [.cancel, InAppAlert.Button(title: "Delete", role: .destructive)]
        )
    }
}

/// How many tasks are selected and what can be done with them. It sits where
/// the add field is, at the same height, while two or more are.
@MainActor
final class TaskSelectionBar: NSView {
    var onClear: (() -> Void)?
    var onToggleCompletion: (() -> Void)?
    var onDelete: (() -> Void)?
    /// The lists the tasks can move to, made as the menu opens.
    var moveMenu: (() -> NSMenu?)?

    private let countLabel = TaskMenuAppKit.label(
        "",
        font: .systemFont(ofSize: 13, weight: .medium),
        color: .labelColor
    )
    private lazy var clearButton = makeButton("xmark.circle.fill", "Clear Selection") { [weak self] in
        self?.onClear?()
    }
    private lazy var completionButton = makeButton("checkmark.circle", "Mark Done") { [weak self] in
        self?.onToggleCompletion?()
    }
    private lazy var moveButton = makeButton("arrow.turn.up.right", "Move to List") { [weak self] in
        self?.showMoveMenu()
    }
    private lazy var deleteButton = makeButton("trash", "Delete Tasks") { [weak self] in
        self?.onDelete?()
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        let stack = NSStackView(views: [
            clearButton, countLabel, TaskMenuAppKit.spacer(), completionButton, moveButton, deleteButton
        ])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func render(count: Int, marksDone: Bool, canMove: Bool) {
        countLabel.stringValue = "\(count) selected"
        let title = marksDone ? "Mark Done" : "Mark Not Done"
        completionButton.image = TaskMenuAppKit.symbol(
            marksDone ? "checkmark.circle" : "circle",
            pointSize: 15,
            accessibilityDescription: title
        )
        completionButton.toolTip = title
        completionButton.setAccessibilityLabel(title)
        moveButton.isEnabled = canMove
    }

    private func makeButton(_ symbolName: String, _ label: String, onPress: @escaping () -> Void) -> TaskMenuActionButton {
        let button = TaskMenuActionButton(
            symbolName: symbolName,
            pointSize: 15,
            accessibilityDescription: label,
            onPress: onPress
        )
        button.setAccessibilityLabel(label)
        button.contentTintColor = .secondaryLabelColor
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 26),
            button.heightAnchor.constraint(equalToConstant: 24)
        ])
        return button
    }

    /// Above the button: the bar is at the bottom of the popover.
    private func showMoveMenu() {
        guard let menu = moveMenu?() else { return }
        let y = moveButton.isFlipped ? -menu.size.height - 4 : moveButton.bounds.height + menu.size.height + 4
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: y), in: moveButton)
    }
}
