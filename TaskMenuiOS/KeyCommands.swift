import SwiftUI

/// What a hardware keyboard can do, with the Mac app's keys.
enum KeyCommand: Equatable, CaseIterable {
    case newTask, search, refresh, settings
    case previousTask, nextTask, open, toggleDone, delete, selectAll, endSelection
    case leftList, rightList
    case moveUp, moveDown, moveToTop, moveToBottom, makeSubtask, moveOutOfParent

    var title: String {
        switch self {
        case .newTask: "New Task"
        case .search: "Search"
        case .refresh: "Refresh"
        case .settings: "Settings…"
        case .previousTask: "Previous Task"
        case .nextTask: "Next Task"
        case .open: "Open Task"
        case .toggleDone: "Mark Done or Not Done"
        case .delete: "Delete…"
        case .selectAll: "Select All"
        case .endSelection: "Clear Selection"
        case .leftList: "Left List"
        case .rightList: "Right List"
        default: move?.title ?? ""
        }
    }

    /// For those in the app's menus; the others come through `KeyCatcher`.
    var shortcut: KeyboardShortcut? {
        switch self {
        case .newTask: KeyboardShortcut("n")
        case .refresh: KeyboardShortcut("r")
        case .settings: KeyboardShortcut(",")
        case .leftList: KeyboardShortcut(.leftArrow, modifiers: [.control, .option])
        case .rightList: KeyboardShortcut(.rightArrow, modifiers: [.control, .option])
        case .moveUp: KeyboardShortcut(.upArrow, modifiers: [.command, .option])
        case .moveDown: KeyboardShortcut(.downArrow, modifiers: [.command, .option])
        case .moveToTop: KeyboardShortcut(.upArrow, modifiers: [.command, .option, .shift])
        case .moveToBottom: KeyboardShortcut(.downArrow, modifiers: [.command, .option, .shift])
        case .makeSubtask: KeyboardShortcut("]")
        case .moveOutOfParent: KeyboardShortcut("[")
        default: nil
        }
    }

    /// Those that reorder the list.
    var move: TaskMoveCommand? {
        switch self {
        case .moveUp: .up
        case .moveDown: .down
        case .moveToTop: .top
        case .moveToBottom: .bottom
        case .makeSubtask: .makeSubtask
        case .moveOutOfParent: .moveOutOfParent
        default: nil
        }
    }

    /// Not about one list.
    var isForMainScreen: Bool { [.settings, .leftList, .rightList].contains(self) }

    /// The rest are keys a text field needs itself.
    var worksWhileTyping: Bool { [.newTask, .refresh, .settings].contains(self) }
}

/// Carries a key from the app's commands to the screen that acts on it.
@MainActor
@Observable
final class KeyCommands {
    /// Goes up with every key, for the screens to take what is waiting.
    private(set) var pressCount = 0
    /// More than one when a key repeats faster than the screen updates.
    @ObservationIgnored private var waiting: [KeyCommand] = []
    /// Whether there is a task list to act on, with no sheet or question over it.
    var isActive = false
    /// Not on an iPhone or in a narrow window while a task covers it. The keys
    /// would wait there and act once the list is back.
    var showsList = true
    var showsTwoLists = false
    private(set) var isTyping = false
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []

    init() {
        let starts = [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification]
        let ends = [UITextField.textDidEndEditingNotification, UITextView.textDidEndEditingNotification]
        for (names, typing) in [(starts, true), (ends, false)] {
            observers += names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.isTyping = typing }
                }
            }
        }
    }

    func isEnabled(_ command: KeyCommand) -> Bool {
        if !showsTwoLists, command == .leftList || command == .rightList { return false }
        return isActive && (showsList || command.isForMainScreen) && (command.worksWhileTyping || !isTyping)
    }

    func send(_ command: KeyCommand) {
        guard isEnabled(command) else { return }
        waiting.append(command)
        pressCount += 1
    }

    /// The waiting keys one screen acts on, oldest first.
    func take(where isMine: (KeyCommand) -> Bool) -> [KeyCommand] {
        let mine = waiting.filter(isMine)
        waiting.removeAll(where: isMine)
        return mine
    }
}

/// The keys with ⌘ as commands of the app: iPad lists them while ⌘ is held.
/// Not ⌘A and ⌘F, which its own Edit menu has: a second one makes it drop the
/// whole menu. Those and the plain keys come through `KeyCatcher`.
struct TaskCommands: Commands {
    let keys: KeyCommands

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            button(.newTask)
            button(.refresh)
        }
        CommandGroup(replacing: .appSettings) { button(.settings) }
        CommandMenu("Task") {
            ForEach(KeyCommand.allCases.filter { $0.move != nil }, id: \.self) { button($0) }
            Divider()
            button(.leftList)
            button(.rightList)
        }
    }

    private func button(_ command: KeyCommand) -> some View {
        Button(command.title) { keys.send(command) }
            .keyboardShortcut(command.shortcut)
            .disabled(!keys.isEnabled(command))
    }
}

/// Gets the keys the system would otherwise use itself: arrows and Return
/// move through a list there, and Select All belongs to text. It is the first
/// responder whenever nothing is being typed.
struct KeyCatcher: UIViewRepresentable {
    let keys: KeyCommands

    func makeUIView(context: Context) -> KeyCatcherView { KeyCatcherView(keys: keys) }

    func updateUIView(_ view: KeyCatcherView, context: Context) {
        // Read here, so that SwiftUI calls again when either changes.
        view.takesKeys = keys.isActive && keys.showsList && !keys.isTyping
    }
}

final class KeyCatcherView: UIView {
    static let commands: [KeyCommand] = [.previousTask, .nextTask, .toggleDone]

    private let keys: KeyCommands
    var takesKeys = false {
        didSet { if takesKeys { takeFocus() } }
    }

    init(keys: KeyCommands) {
        self.keys = keys
        super.init(frame: .zero)
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var canBecomeFirstResponder: Bool { takesKeys }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        takeFocus()
    }

    private func takeFocus() {
        // Once the field that was left has let go.
        DispatchQueue.main.async { [weak self] in
            guard let self, takesKeys, window != nil, !isFirstResponder else { return }
            becomeFirstResponder()
        }
    }

    override var keyCommands: [UIKeyCommand]? {
        guard takesKeys else { return nil }
        return Self.commands.map { command in
            let key = UIKeyCommand(
                title: command.title, action: #selector(press), input: command.input,
                propertyList: command.title
            )
            key.wantsPriorityOverSystemBehavior = true
            return key
        }
    }

    // ⌘A and ⌘F, from the system's Edit menu.
    override func selectAll(_ sender: Any?) { keys.send(.selectAll) }
    override func find(_ sender: Any?) { keys.send(.search) }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        switch action {
        case #selector(selectAll), #selector(find): takesKeys
        default: super.canPerformAction(action, withSender: sender)
        }
    }

    // Not key commands: iPadOS keeps these three for the list's own focus,
    // whatever their priority.
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let command = presses.compactMap { press in
            press.key.flatMap { Self.command(for: $0.keyCode, modifiers: $0.modifierFlags) }
        }.first
        guard takesKeys, let command else { return super.pressesBegan(presses, with: event) }
        keys.send(command)
    }

    static func command(for keyCode: UIKeyboardHIDUsage, modifiers: UIKeyModifierFlags) -> KeyCommand? {
        guard modifiers.isDisjoint(with: [.command, .shift, .alternate, .control]) else { return nil }
        switch keyCode {
        case .keyboardReturnOrEnter, .keypadEnter: return .open
        case .keyboardDeleteOrBackspace, .keyboardDeleteForward: return .delete
        case .keyboardEscape: return .endSelection
        default: return nil
        }
    }

    @objc func press(_ key: UIKeyCommand) {
        guard let command = Self.commands.first(where: { $0.title == key.propertyList as? String }) else { return }
        keys.send(command)
    }
}

private extension KeyCommand {
    var input: String {
        switch self {
        case .previousTask: UIKeyCommand.inputUpArrow
        case .nextTask: UIKeyCommand.inputDownArrow
        default: " "
        }
    }
}
