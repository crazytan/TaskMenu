import AppKit

/// The one-time thank-you card between the task list and the add-task field.
/// `SupportCard` decides when it shows.
@MainActor
final class SupportCardView: NSView {
    var onLeaveTip: (() -> Void)?
    var onDecline: (() -> Void)?
    private let message = TaskMenuAppKit.label(
        "TaskMenu is free and open source. If it helps you, you can leave a tip.",
        font: .systemFont(ofSize: 15),
        lines: 0
    )

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        // Without this the pane would shrink around the card's text. A
        // minimum, so that the card doesn't hold a bigger popover back.
        let minimumWidth = widthAnchor.constraint(greaterThanOrEqualToConstant: TaskMenuMetrics.popoverWidth)
        minimumWidth.priority = .defaultHigh
        minimumWidth.isActive = true

        // The list scrolls under this line, like under the header's.
        let separator = TaskMenuAppKit.separator()
        addSubview(separator)
        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: topAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])

        // `NSBox` resolves its fill as it draws, so it follows light and dark.
        let box = NSBox()
        box.boxType = .custom
        box.titlePosition = .noTitle
        box.borderWidth = 0
        box.cornerRadius = 12
        box.fillColor = .quaternarySystemFill
        box.contentViewMargins = .zero
        addSubview(box)
        TaskMenuAppKit.pin(box, to: self, insets: NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10))

        let heart = NSImageView(image: TaskMenuAppKit.symbol("heart.fill", pointSize: 28) ?? NSImage())
        heart.contentTintColor = .systemPink
        heart.setAccessibilityElement(false)
        heart.setContentHuggingPriority(.required, for: .horizontal)
        heart.setContentCompressionResistancePriority(.required, for: .horizontal)

        message.preferredMaxLayoutWidth = Self.messageWidth(in: TaskMenuMetrics.popoverWidth)
        message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let top = NSStackView(views: [heart, message])
        top.alignment = .centerY
        top.spacing = 12

        let leaveTip = TaskMenuActionButton(title: "Leave a Tip") { [weak self] in self?.onLeaveTip?() }
        let decline = TaskMenuActionButton(title: "No Thanks") { [weak self] in self?.onDecline?() }
        for button in [leaveTip, decline] {
            button.isBordered = true
            button.bezelStyle = .rounded
            button.controlSize = .large
            button.font = .systemFont(ofSize: 14)
        }
        let buttons = NSStackView(views: [decline, leaveTip])
        buttons.distribution = .fillEqually
        buttons.spacing = 10

        let stack = NSStackView(views: [top, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        buttons.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        box.addSubview(stack)
        TaskMenuAppKit.pin(stack, to: box, insets: NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16))

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Support TaskMenu")
        // The list gives up the room, not the card.
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }

    /// What the card's margins and the heart leave for the text.
    private static func messageWidth(in width: CGFloat) -> CGFloat { width - 98 }

    override func layout() {
        let width = Self.messageWidth(in: max(bounds.width, TaskMenuMetrics.popoverWidth))
        if message.preferredMaxLayoutWidth != width { message.preferredMaxLayoutWidth = width }
        super.layout()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
