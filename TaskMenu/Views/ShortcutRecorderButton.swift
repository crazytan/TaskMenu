import AppKit

/// Settings' shortcut button: click it, then press the new keys. Escape
/// cancels, Delete removes the shortcut, and keys without Command or Control
/// beep and are waited for again.
@MainActor
final class ShortcutRecorderButton: NSButton {
    static let emptyTitle = "Record Shortcut"
    static let recordingTitle = "Type Shortcut…"

    var shortcut: GlobalShortcut? {
        didSet { updateTitle() }
    }
    private(set) var isRecording = false {
        didSet {
            guard isRecording != oldValue else { return }
            updateTitle()
            onRecordingChange?(isRecording)
        }
    }
    var onChange: ((GlobalShortcut?) -> Void)?
    var onRecordingChange: ((Bool) -> Void)?

    init(title: String) {
        super.init(frame: .zero)
        bezelStyle = .push
        setButtonType(.momentaryPushIn)
        target = self
        action = #selector(press)
        setAccessibilityLabel(title)
        updateTitle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Without Full Keyboard Access, a button doesn't take the keyboard.
    override var acceptsFirstResponder: Bool { true }

    @objc private func press() {
        if isRecording {
            isRecording = false
        } else if window?.makeFirstResponder(self) == true {
            isRecording = true
        }
    }

    func apply(_ input: ShortcutRecorderInput) {
        switch input {
        case .cancel:
            isRecording = false
        case .clear:
            isRecording = false
            onChange?(nil)
        case .reject:
            NSSound.beep()
        case let .record(newShortcut):
            isRecording = false
            onChange?(newShortcut)
        }
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else { return super.keyDown(with: event) }
        apply(event)
    }

    /// Command combinations come here, before the menus see them.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording else { return super.performKeyEquivalent(with: event) }
        apply(event)
        return true
    }

    private func apply(_ event: NSEvent) {
        apply(ShortcutRecorderInput.interpret(
            keyCode: event.keyCode,
            modifiers: event.modifierFlags,
            character: event.characters(byApplyingModifiers: [])
        ))
    }

    // MARK: - Leaving

    override func resignFirstResponder() -> Bool {
        isRecording = false
        return super.resignFirstResponder()
    }

    /// Another pane, or another window, ends recording too.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        isRecording = false
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let newWindow {
            center.addObserver(
                self, selector: #selector(windowDidResignKey), name: NSWindow.didResignKeyNotification, object: newWindow
            )
        }
    }

    @objc private func windowDidResignKey(_ notification: Notification) {
        isRecording = false
    }

    private func updateTitle() {
        title = isRecording ? Self.recordingTitle : shortcut?.displayString ?? Self.emptyTitle
        // The label names the setting, so VoiceOver needs the keys as a value.
        setAccessibilityValue(title)
    }
}
