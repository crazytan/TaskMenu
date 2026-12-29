import AppKit

/// The "Support TaskMenu" window. It looks the same in both versions; only the
/// way to pay differs, because App Review guideline 3.1.1 wants tips in the Mac
/// App Store version to go through In-App Purchase.
@MainActor
final class SupportWindowController: NSWindowController {
    static let contentWidth: CGFloat = 380

    private let paymentStack = NSStackView()
    #if DIRECT_DOWNLOAD_BUILD
    static let coffeeURL = URL(string: "https://buymeacoffee.com/crazytan")
    private let openURL: (URL) -> Void
    private let onTip: () -> Void
    #else
    private let tipJar: TipJar
    private let observer = TaskMenuAppStateObserver()
    #endif

    #if DIRECT_DOWNLOAD_BUILD
    init(openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) }, onTip: @escaping () -> Void) {
        self.openURL = openURL
        self.onTip = onTip
        super.init(window: Self.makeWindow())
        buildContent()
    }
    #else
    init(tipJar: TipJar) {
        self.tipJar = tipJar
        super.init(window: Self.makeWindow())
        buildContent()
        observer.observe { [tipJar] in
            _ = tipJar.shelf
            _ = tipJar.activity
        } onChange: { [weak self] in
            self?.renderPayment()
        }
    }
    #endif

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func showSupport() {
        guard let window else { return }
        if !window.isVisible { window.center() }
        #if !DIRECT_DOWNLOAD_BUILD
        Task { [tipJar] in await tipJar.windowOpened() }
        #endif
        showWindow(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    /// ⌘W, as in Settings.
    @objc func closeSettingsWindow(_ sender: Any?) {
        window?.performClose(sender)
    }

    /// Esc.
    @objc func cancel(_ sender: Any?) {
        window?.performClose(sender)
    }

    private static func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: contentWidth, height: 280),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Support TaskMenu"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        return window
    }

    private func buildContent() {
        let icon = NSImageView(image: NSApplication.shared.applicationIconImage)
        icon.setAccessibilityElement(false)
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 72),
            icon.heightAnchor.constraint(equalToConstant: 72)
        ])
        let headline = TaskMenuAppKit.label(
            "TaskMenu is free and open source",
            font: .systemFont(ofSize: 17, weight: .semibold)
        )
        let message = centeredLabel("If it helps you, you can leave a tip. Tips help keep it going and don't unlock anything.")

        paymentStack.orientation = .vertical
        paymentStack.alignment = .centerX
        paymentStack.spacing = 10

        let stack = NSStackView(views: [icon, headline, message, paymentStack])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.setCustomSpacing(10, after: icon)
        stack.setCustomSpacing(20, after: message)

        let content = NSView()
        content.addSubview(stack)
        TaskMenuAppKit.pin(stack, to: content, insets: NSEdgeInsets(top: 20, left: 24, bottom: 24, right: 24))
        content.widthAnchor.constraint(equalToConstant: Self.contentWidth).isActive = true
        window?.contentView = content
        renderPayment()
    }

    private func centeredLabel(_ text: String, small: Bool = false) -> NSTextField {
        let label = TaskMenuAppKit.label(
            text,
            font: .systemFont(ofSize: small ? NSFont.smallSystemFontSize : NSFont.systemFontSize),
            color: .secondaryLabelColor,
            lines: 0
        )
        label.alignment = .center
        label.preferredMaxLayoutWidth = Self.contentWidth - 48
        return label
    }

    private func setPayment(_ views: [NSView]) {
        for view in paymentStack.arrangedSubviews {
            paymentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        views.forEach(paymentStack.addArrangedSubview)
        fitWindow()
    }

    /// Follows the content's height, keeping the title bar where it is.
    private func fitWindow() {
        guard let window, let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = window.frameRect(forContentRect: NSRect(origin: .zero, size: content.fittingSize)).size
        var frame = window.frame
        guard frame.size != size else { return }
        frame.origin.y += frame.height - size.height
        frame.size = size
        window.setFrame(frame, display: true)
    }

    #if DIRECT_DOWNLOAD_BUILD
    private func renderPayment() {
        let button = SettingsButton(title: "Buy Me a Coffee") { [weak self] in
            guard let self, let url = Self.coffeeURL else { return }
            openURL(url)
            onTip()
            window?.close()
        }
        button.controlSize = .large
        button.keyEquivalent = "\r"
        setPayment([button, centeredLabel("Opens buymeacoffee.com in your browser.", small: true)])
    }
    #else
    private func renderPayment() {
        if tipJar.activity == .thanked {
            let heart = NSImageView(image: TaskMenuAppKit.symbol("heart.fill", pointSize: 24) ?? NSImage())
            heart.contentTintColor = .systemPink
            heart.setAccessibilityElement(false)
            let thanks = TaskMenuAppKit.label("Thank you for your tip!", font: .systemFont(ofSize: 15, weight: .medium))
            setPayment([heart, thanks])
            announce("Thank you for your tip!")
            return
        }
        switch tipJar.shelf {
        case .loading:
            setPayment([spinner(), centeredLabel("Loading tips…", small: true)])
        case .unavailable(let message):
            let retry = SettingsButton(title: "Try Again") { [tipJar] in
                Task { await tipJar.load() }
            }
            setPayment([centeredLabel(message), retry])
        case .ready(let offers):
            setPayment([offerRow(offers), statusView()])
        }
    }

    private func offerRow(_ offers: [TipOffer]) -> NSView {
        let tiles = offers.map { offer in
            let tile = TipOfferButton(offer: offer) { [weak self] in
                guard let self else { return }
                Task { [tipJar, window] in await tipJar.buy(offer, in: window) }
            }
            tile.isEnabled = tipJar.activity != .buying
            return tile
        }
        let row = NSStackView(views: tiles)
        row.distribution = .fillEqually
        row.spacing = 10
        row.widthAnchor.constraint(equalToConstant: Self.contentWidth - 48).isActive = true
        return row
    }

    private func statusView() -> NSView {
        switch tipJar.activity {
        case .idle, .thanked:
            return centeredLabel("A one-time purchase through the App Store.", small: true)
        case .buying:
            return spinner()
        case .pending:
            let message = "Your tip is waiting for approval. You won't be charged until it's approved."
            announce(message)
            return centeredLabel(message, small: true)
        case .failed(let message):
            announce(message)
            let label = centeredLabel(message, small: true)
            label.textColor = .systemRed
            return label
        }
    }

    private func spinner() -> NSView {
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        return spinner
    }

    private func announce(_ message: String) {
        guard let window, window.isVisible else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
            .announcement: message,
            .priority: NSAccessibilityPriorityLevel.high.rawValue
        ])
    }
    #endif
}

#if !DIRECT_DOWNLOAD_BUILD
/// A tip's name over its price.
@MainActor
final class TipOfferButton: NSButton {
    private let onPress: () -> Void

    init(offer: TipOffer, onPress: @escaping () -> Void) {
        self.onPress = onPress
        super.init(frame: .zero)
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        centered.paragraphSpacing = 2
        let title = NSMutableAttributedString(
            string: offer.name + "\n",
            attributes: [.font: NSFont.systemFont(ofSize: 12), .paragraphStyle: centered]
        )
        title.append(NSAttributedString(
            string: offer.price,
            attributes: [.font: NSFont.systemFont(ofSize: 16, weight: .semibold), .paragraphStyle: centered]
        ))
        attributedTitle = title
        bezelStyle = .regularSquare
        setButtonType(.momentaryPushIn)
        target = self
        action = #selector(press)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 58).isActive = true
        setAccessibilityLabel("\(offer.name), \(offer.price)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func press() {
        onPress()
    }
}
#endif
