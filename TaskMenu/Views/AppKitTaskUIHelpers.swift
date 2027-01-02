import AppKit
import Observation

@MainActor
enum TaskMenuMetrics {
    /// Width of one task-list pane, and of the popover in every single-pane state.
    static let popoverWidth: CGFloat = 320
    /// Hairline between the two panes of the side-by-side layout.
    static let paneDividerWidth: CGFloat = 1
    /// Popover width while two panes are shown: two panes plus the divider.
    static var sideBySidePopoverWidth: CGFloat { popoverWidth * 2 + paneDividerWidth }
    static let signedInPopoverHeight: CGFloat = 480
    /// The signed-in popover's size until it is dragged, and the least it
    /// can be dragged to.
    static func minimumPopoverSize(sideBySide: Bool) -> NSSize {
        NSSize(width: sideBySide ? sideBySidePopoverWidth : popoverWidth, height: signedInPopoverHeight)
    }
    static let signedOutPopoverHeight: CGFloat = 324
    static let loadingPopoverHeight: CGFloat = 180
    static let errorStripHeight: CGFloat = 34
    static let syncStripHeight: CGFloat = 36
    static let demoBannerHeight: CGFloat = 34
    static let taskIndentWidth: CGFloat = 20
}

@MainActor
enum TaskMenuAppKit {
    static func symbol(
        _ name: String,
        pointSize: CGFloat,
        weight: NSFont.Weight = .regular,
        accessibilityDescription: String? = nil
    ) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: accessibilityDescription)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight))
    }

    static func pin(
        _ view: NSView,
        to container: NSView,
        insets: NSEdgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
    ) {
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: insets.left),
            view.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -insets.right),
            view.topAnchor.constraint(equalTo: container.topAnchor, constant: insets.top),
            view.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -insets.bottom)
        ])
    }

    static func label(
        _ text: String,
        font: NSFont = .systemFont(ofSize: NSFont.systemFontSize),
        color: NSColor = .labelColor,
        lines: Int = 1
    ) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = font
        label.textColor = color
        label.maximumNumberOfLines = lines
        label.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    static func spacer() -> NSView {
        let view = NSView()
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    static func separator() -> NSView {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        return box
    }

    static func configureTaskListScrollIndicators(_ scrollView: NSScrollView) {
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
    }

    static func observeAppState(
        _ track: @escaping @MainActor () -> Void,
        onChange: @escaping @MainActor () -> Void
    ) {
        withObservationTracking {
            MainActor.assumeIsolated {
                track()
            }
        } onChange: {
            Task { @MainActor in
                onChange()
            }
        }
    }
}

@MainActor
final class TaskMenuAppStateObserver {
    private var observationToken = 0

    func observe(
        _ track: @escaping @MainActor () -> Void,
        onChange: @escaping @MainActor () -> Void
    ) {
        observationToken += 1
        let token = observationToken
        TaskMenuAppKit.observeAppState(track) { [weak self] in
            guard let self, self.observationToken == token else { return }
            onChange()
            self.observe(track, onChange: onChange)
        }
    }

    func invalidate() {
        observationToken += 1
    }
}

@MainActor
final class TaskMenuActionButton: NSButton {
    var onPress: (() -> Void)?
    var onHoverChanged: ((Bool) -> Void)?
    /// Shows the pointing-hand cursor while the mouse is over the button.
    var usesPointingHandCursor = false {
        didSet {
            guard usesPointingHandCursor != oldValue else { return }
            updateTrackingAreas()
        }
    }
    private var hoverTrackingArea: NSTrackingArea?

    init(
        title: String = "",
        symbolName: String? = nil,
        pointSize: CGFloat = 13,
        weight: NSFont.Weight = .regular,
        accessibilityDescription: String? = nil,
        onPress: (() -> Void)? = nil
    ) {
        self.onPress = onPress
        super.init(frame: .zero)
        self.title = title
        self.target = self
        self.action = #selector(press)
        self.bezelStyle = .regularSquare
        self.isBordered = false
        self.translatesAutoresizingMaskIntoConstraints = false
        if let symbolName {
            self.image = TaskMenuAppKit.symbol(
                symbolName,
                pointSize: pointSize,
                weight: weight,
                accessibilityDescription: accessibilityDescription
            )
            self.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        }
        self.toolTip = accessibilityDescription
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func press() {
        onPress?()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea {
            removeTrackingArea(hoverTrackingArea)
            self.hoverTrackingArea = nil
        }
        guard onHoverChanged != nil || usesPointingHandCursor else { return }
        var options: NSTrackingArea.Options = [.activeAlways, .mouseEnteredAndExited, .inVisibleRect]
        if usesPointingHandCursor {
            options.insert(.cursorUpdate)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: options,
            owner: self,
            userInfo: nil
        )
        hoverTrackingArea = area
        addTrackingArea(area)
    }

    override func cursorUpdate(with event: NSEvent) {
        guard usesPointingHandCursor, isEnabled else {
            super.cursorUpdate(with: event)
            return
        }
        NSCursor.pointingHand.set()
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if usesPointingHandCursor {
            NSCursor.arrow.set()
        }
        onHoverChanged?(false)
    }
}

@MainActor
final class TaskMenuTextField: NSTextField, NSTextFieldDelegate {
    var onChange: ((String) -> Void)?
    var onCommit: ((String) -> Void)?
    var onEscape: (() -> Void)?
    var onEndEditing: (() -> Void)?

    init(placeholder: String) {
        super.init(frame: .zero)
        placeholderString = placeholder
        isBordered = false
        drawsBackground = false
        focusRingType = .none
        font = .systemFont(ofSize: NSFont.systemFontSize)
        delegate = self
        target = self
        action = #selector(commit)
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func textDidChange(_ notification: Notification) {
        super.textDidChange(notification)
        onChange?(stringValue)
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        onEndEditing?()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)), let onEscape {
            onEscape()
            return true
        }
        return false
    }

    @objc private func commit() {
        onCommit?(stringValue)
    }
}

@MainActor
class TaskMenuHoverView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
            self.trackingArea = nil
        }
        guard onHoverChanged != nil else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        trackingArea = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHoverChanged?(false)
    }
}

@MainActor
final class ClosureMenuItem: NSMenuItem {
    private let closure: () -> Void

    init(title: String, symbolName: String? = nil, action: @escaping () -> Void) {
        self.closure = action
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        if let symbolName {
            image = TaskMenuAppKit.symbol(symbolName, pointSize: 13)
        }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func run() {
        closure()
    }
}

/// The sign-out / disconnect alert shown while changes are unsynced:
/// Sync and Sign Out, Sign Out Anyway, or Cancel. Acts on the choice.
@MainActor
enum UnsyncedSignOutPrompt {
    /// Returns false when the user cancelled.
    @discardableResult
    static func run(appState: AppState, disconnecting: Bool) -> Bool {
        let content = PendingEditPresentation.signOutConfirmation(
            queuedCount: appState.unsentChangeCount,
            conflictCount: appState.pendingEditConflicts.count,
            action: disconnecting ? "Disconnect" : "Sign Out"
        )
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = content.messageText
        alert.informativeText = content.informativeText
        var choices: [Bool?] = []
        if let syncFirst = content.syncFirstTitle {
            alert.addButton(withTitle: syncFirst)
            choices.append(true)
        }
        alert.addButton(withTitle: content.discardTitle)
        choices.append(false)
        alert.addButton(withTitle: content.cancelTitle)
        choices.append(nil)

        NSApp.activate(ignoringOtherApps: true)
        let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard choices.indices.contains(index), let syncFirst = choices[index] else { return false }
        Task {
            if syncFirst {
                await appState.signOutAfterSync(disconnecting: disconnecting)
            } else if disconnecting {
                await appState.disconnectGoogleAccount()
            } else {
                appState.signOut()
            }
        }
        return true
    }
}

/// Account colors as AppKit draws them.
extension NSColor {
    /// `#RRGGBB`; nil for anything else.
    convenience init?(accountHex hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        self.init(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }

    /// `#RRGGBB` in sRGB.
    var accountHex: String {
        let color = usingColorSpace(.sRGB) ?? self
        func byte(_ component: CGFloat) -> Int { Int((min(max(component, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(color.redComponent), byte(color.greenComponent), byte(color.blueComponent))
    }
}

enum AccountBadge {
    /// The account's icon in its color. Without a description: the name
    /// beside it says whose it is.
    static func icon(_ iconName: String?, colorHex: String?, pointSize: CGFloat) -> NSImage? {
        let color = colorHex.flatMap { NSColor(accountHex: $0) } ?? .secondaryLabelColor
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return NSImage(systemSymbolName: AccountIcon.resolved(iconName), accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
    }
}
