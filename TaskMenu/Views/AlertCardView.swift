import AppKit

/// The popover's root view. While a question shows, it covers the rest with
/// an `AlertOverlayView` and sends key equivalents only there: AppKit offers
/// them to every view in the window, not just the focused one.
@MainActor
final class AlertHostView: NSVisualEffectView {
    private var overlay: AlertOverlayView?
    /// What had focus before the question, given it back afterwards.
    private weak var previousFocus: NSView?
    /// The selection when `previousFocus` is a field being edited: focusing a
    /// field selects its whole text, and the next key would replace a draft.
    private var previousSelection: NSRange?

    /// Shows `alert`, replacing any card already up, or takes the card down
    /// when nil.
    func show(_ alert: InAppAlert?, onAnswer: @escaping (InAppAlert.Button) -> Void) {
        if let overlay {
            let hadFocus = overlay.containsFocus
            overlay.removeFromSuperview()
            self.overlay = nil
            if hadFocus { restoreFocus() }
        }
        guard let alert else { return }
        rememberFocus()
        let overlay = AlertOverlayView(alert: alert, onAnswer: onAnswer)
        overlay.onFocusLost = { [weak self, weak overlay] in
            guard let self, let overlay else { return }
            reclaimFocus(for: overlay)
        }
        addSubview(overlay)
        TaskMenuAppKit.pin(overlay, to: self)
        self.overlay = overlay
        overlay.takeFocus()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let overlay else { return super.performKeyEquivalent(with: event) }
        return overlay.performKeyEquivalent(with: event)
    }

    /// A view underneath can still ask for focus, such as an editor closing
    /// when its save lands. The card takes it straight back, so Return and
    /// Escape keep cancelling, and that view gets focus once the card is gone.
    private func reclaimFocus(for overlay: AlertOverlayView) {
        guard overlay === self.overlay, !overlay.containsFocus else { return }
        if focusedView != nil { rememberFocus() }
        overlay.takeFocus()
    }

    private func rememberFocus() {
        previousFocus = focusedView
        let editor = window?.firstResponder as? NSTextView
        previousSelection = editor?.isFieldEditor == true ? editor?.selectedRange() : nil
    }

    /// The focused view; a field being edited stands for its field editor.
    private var focusedView: NSView? {
        let responder = window?.firstResponder
        if let editor = responder as? NSTextView, editor.isFieldEditor {
            return editor.delegate as? NSView
        }
        return responder as? NSView
    }

    private func restoreFocus() {
        guard let window else { return }
        if let previousFocus, previousFocus.window === window, !previousFocus.isHiddenOrHasHiddenAncestor,
           window.makeFirstResponder(previousFocus) {
            if let previousSelection,
               let editor = (previousFocus as? NSControl)?.currentEditor(),
               NSMaxRange(previousSelection) <= editor.string.utf16.count {
                editor.selectedRange = previousSelection
            }
            return
        }
        window.makeFirstResponder(nil)
    }
}

/// An `InAppAlert` as a card centered over a dim layer that takes every click
/// and scroll. Cancel holds focus; Return and Escape cancel whichever button
/// is focused, so any other choice takes a deliberate press.
@MainActor
final class AlertOverlayView: NSView {
    private static let cardWidth: CGFloat = 280
    private static let padding: CGFloat = 16
    /// Leaves part of a line showing when a long message scrolls.
    private static let maxMessageHeight: CGFloat = 150

    /// Called after focus moved off a card button, once the move is complete.
    var onFocusLost: (() -> Void)?

    private let alert: InAppAlert
    private let onAnswer: (InAppAlert.Button) -> Void
    private let card = NSView()
    private let messageScroll = NSScrollView()
    private var buttons: [AlertButton] = []

    init(alert: InAppAlert, onAnswer: @escaping (InAppAlert.Button) -> Void) {
        self.alert = alert
        self.onAnswer = onAnswer
        super.init(frame: .zero)
        setup()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var containsFocus: Bool {
        (window?.firstResponder as? NSView)?.isDescendant(of: self) ?? false
    }

    func takeFocus() {
        window?.makeFirstResponder(buttons.first { $0.isCancel } ?? buttons.first)
        messageScroll.flashScrollers()
    }

    // MARK: Events

    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    // MARK: Layout

    private func setup() {
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true

        card.translatesAutoresizingMaskIntoConstraints = false
        card.wantsLayer = true
        card.layer?.cornerRadius = 12
        card.layer?.borderWidth = 1
        card.shadow = {
            let shadow = NSShadow()
            shadow.shadowColor = .black.withAlphaComponent(0.3)
            shadow.shadowBlurRadius = 16
            shadow.shadowOffset = NSSize(width: 0, height: -6)
            return shadow
        }()
        card.setAccessibilityElement(true)
        card.setAccessibilityRole(.group)
        card.setAccessibilitySubrole(.dialog)
        card.setAccessibilityLabel(alert.title)
        // Keeps VoiceOver off the views underneath.
        card.setAccessibilityModal(true)
        addSubview(card)

        let title = NSTextField(wrappingLabelWithString: alert.title)
        title.font = .systemFont(ofSize: 13, weight: .bold)
        title.alignment = .center
        title.isSelectable = false
        title.maximumNumberOfLines = 4
        title.cell?.truncatesLastVisibleLine = true
        title.preferredMaxLayoutWidth = Self.cardWidth - 2 * Self.padding

        let icon = NSImageView(image: iconImage ?? NSImage())
        icon.contentTintColor = alert.icon == .sync ? .secondaryLabelColor : .systemRed
        icon.setAccessibilityElement(false)

        let buttonRow = NSStackView(views: makeButtons())
        buttonRow.orientation = alert.buttons.count > 2 ? .vertical : .horizontal
        buttonRow.distribution = .fillEqually
        buttonRow.spacing = 8

        let stack = NSStackView(views: [icon, title, messageView(), buttonRow])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.setCustomSpacing(14, after: messageScroll)
        card.addSubview(stack)
        TaskMenuAppKit.pin(stack, to: card, insets: NSEdgeInsets(
            top: Self.padding, left: Self.padding, bottom: Self.padding, right: Self.padding
        ))
        NSLayoutConstraint.activate([
            card.widthAnchor.constraint(equalToConstant: Self.cardWidth),
            card.centerXAnchor.constraint(equalTo: centerXAnchor),
            card.centerYAnchor.constraint(equalTo: centerYAnchor),
            buttonRow.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ] + (alert.buttons.count > 2 ? buttons.map { $0.widthAnchor.constraint(equalTo: buttonRow.widthAnchor) } : []) + [
            messageScroll.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        applyColors()
    }

    private var iconImage: NSImage? {
        switch alert.icon {
        case .warning:
            return TaskMenuAppKit.symbol("exclamationmark.triangle.fill", pointSize: 24)
        case .sync:
            return TaskMenuAppKit.symbol("arrow.triangle.2.circlepath", pointSize: 24)
        case let .application(url):
            guard let app = NSWorkspace.shared.urlForApplication(toOpen: url) else {
                return TaskMenuAppKit.symbol("arrow.up.forward.app", pointSize: 24)
            }
            let image = NSWorkspace.shared.icon(forFile: app.path)
            image.size = NSSize(width: 40, height: 40)
            return image
        }
    }

    /// The message at its full height, up to a cap past which it scrolls:
    /// a link must be readable to the end before it is opened.
    private func messageView() -> NSView {
        let message = MessageLabel(wrappingLabelWithString: alert.message)
        message.font = .systemFont(ofSize: 11)
        message.textColor = .secondaryLabelColor
        message.alignment = .center
        message.isSelectable = false
        message.preferredMaxLayoutWidth = Self.cardWidth - 2 * Self.padding
        message.translatesAutoresizingMaskIntoConstraints = false
        // The scroll view gives way, never the text.
        message.setContentCompressionResistancePriority(.required, for: .vertical)

        messageScroll.drawsBackground = false
        TaskMenuAppKit.configureTaskListScrollIndicators(messageScroll)
        messageScroll.documentView = message
        let clip = messageScroll.contentView
        let fullHeight = messageScroll.heightAnchor.constraint(equalTo: message.heightAnchor)
        fullHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            message.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            message.topAnchor.constraint(equalTo: clip.topAnchor),
            message.widthAnchor.constraint(equalTo: clip.widthAnchor),
            fullHeight,
            messageScroll.heightAnchor.constraint(lessThanOrEqualToConstant: Self.maxMessageHeight)
        ])
        return messageScroll
    }

    private func makeButtons() -> [AlertButton] {
        buttons = alert.buttons.map { model in
            let button = AlertButton(model) { [onAnswer] in onAnswer(model) }
            button.onCancelKey = { [alert, onAnswer] in
                onAnswer(alert.buttons.first { $0.role == .cancel } ?? .cancel)
            }
            button.onResignFocus = { [weak self] in
                // Mid-change now; the next view has focus only afterwards.
                DispatchQueue.main.async { self?.onFocusLost?() }
            }
            button.onTab = { [weak self] backwards in self?.moveFocus(backwards: backwards) }
            return button
        }
        return buttons
    }

    /// Tab goes round the card's buttons and never out of the card. Like
    /// elsewhere in macOS, buttons take Tab only with keyboard navigation on.
    private func moveFocus(backwards: Bool) {
        guard NSApp.isFullKeyboardAccessEnabled,
              let index = buttons.firstIndex(where: { $0 === window?.firstResponder })
        else { return }
        let next = (index + (backwards ? buttons.count - 1 : 1)) % buttons.count
        window?.makeFirstResponder(buttons[next])
    }

    // MARK: Colors

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    /// Layer colors are resolved CGColors; reapplied when the appearance changes.
    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            layer?.backgroundColor = NSColor.black.withAlphaComponent(isDark ? 0.5 : 0.25).cgColor
            card.layer?.backgroundColor = (isDark ? NSColor(white: 0.2, alpha: 1) : .white).cgColor
            card.layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
}

/// Fills the scroll view exactly; a label's own alignment insets would make
/// it a little wider and let it scroll sideways.
@MainActor
private final class MessageLabel: NSTextField {
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0) }
}

/// A card button. It takes focus even without keyboard navigation, so that
/// Cancel can hold it and show the focus ring.
@MainActor
private final class AlertButton: NSButton {
    let isCancel: Bool
    var onCancelKey: (() -> Void)?
    var onTab: ((_ backwards: Bool) -> Void)?
    var onResignFocus: (() -> Void)?
    private let onPress: () -> Void

    init(_ model: InAppAlert.Button, onPress: @escaping () -> Void) {
        isCancel = model.role == .cancel
        self.onPress = onPress
        super.init(frame: .zero)
        title = model.title
        bezelStyle = .push
        controlSize = .large
        lineBreakMode = .byTruncatingTail
        target = self
        action = #selector(press)
        if model.role == .destructive {
            hasDestructiveAction = true
            bezelColor = .systemRed
        }
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        onResignFocus?()
        return true
    }

    @objc private func press() {
        onPress()
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76, 53: // Return, keypad Enter, Escape
            onCancelKey?()
        case 48: // Tab
            onTab?(event.modifierFlags.contains(.shift))
        case 49: // Space presses the focused button.
            super.keyDown(with: event)
        default:
            NSSound.beep()
        }
    }

    override func cancelOperation(_ sender: Any?) {
        onCancelKey?()
    }
}
