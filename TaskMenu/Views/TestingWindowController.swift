import AppKit

@MainActor
final class TestingWindowController: NSWindowController {
    private let networkToggle: TestingWindowNetworkToggle?
    private var networkButton: NSButton?

    init(appState: AppState, networkToggle: TestingWindowNetworkToggle? = nil) {
        self.networkToggle = networkToggle
        let window = NSWindow(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: TaskMenuMetrics.popoverWidth,
                height: TaskMenuMetrics.signedInPopoverHeight
            ),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = Self.title(
            bundleName: Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String,
            besideNetworkButton: networkToggle != nil
        )
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.center()

        super.init(window: window)

        window.delegate = self
        window.contentViewController = TaskPopoverViewController(
            appState: appState,
            onRequestClose: {},
            onContentSizeChanged: { [weak self] size in
                self?.resizeWindowContent(to: size)
            },
            // A clear window background also clears the title bar, and clicks
            // fall through clear pixels, so the window could not be dragged.
            clearsWindowBackground: false
        )
        if networkToggle != nil {
            addNetworkButton(to: window)
        }
    }

    /// `--offline-queue`: a title-bar button that cuts or restores the fake
    /// network, so queuing, the sync progress bar, and conflicts can be seen.
    private func addNetworkButton(to window: NSWindow) {
        let button = NSButton(title: "", target: self, action: #selector(toggleNetwork))
        button.bezelStyle = .rounded
        button.controlSize = .small
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .trailing
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 96, height: 28))
        button.frame = NSRect(x: 4, y: 3, width: 88, height: 22)
        container.addSubview(button)
        accessory.view = container
        window.addTitlebarAccessoryViewController(accessory)
        networkButton = button
        updateNetworkButton()
        networkToggle?.onChange = { [weak self] in
            self?.updateNetworkButton()
        }
    }

    private func updateNetworkButton() {
        guard let networkToggle else { return }
        networkButton?.title = networkToggle.isOnline ? "Go Offline" : "Go Online"
    }

    @objc private func toggleNetwork() {
        guard let networkToggle else { return }
        Task {
            await networkToggle.setOnline(!networkToggle.isOnline)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Test copies made by the review-pr skill carry their own bundle name
    /// (e.g. "TaskMenuTest-pr46"), which tells several open copies apart.
    /// Beside the network button a long name would run under it, so only the
    /// part that tells the copies apart is shown.
    static func title(bundleName: String?, besideNetworkButton: Bool = false) -> String {
        guard let bundleName, bundleName != "TaskMenu" else { return "TaskMenu Testing" }
        let prefix = "TaskMenuTest-"
        if besideNetworkButton, bundleName.count > 18, bundleName.hasPrefix(prefix) {
            return String(bundleName.dropFirst(prefix.count))
        }
        return bundleName
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
    }

    private func resizeWindowContent(to size: NSSize) {
        guard let window, size.width > 0, size.height > 0 else { return }

        let currentFrame = window.frame
        let contentRect = NSRect(origin: .zero, size: size)
        var frame = window.frameRect(forContentRect: contentRect)
        frame.origin.x = currentFrame.midX - frame.width / 2
        frame.origin.y = currentFrame.maxY - frame.height
        window.setFrame(frame, display: true, animate: false)
    }
}

extension TestingWindowController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        NSApplication.shared.terminate(nil)
    }
}
