import AppKit

/// Metrics of the grouped form System Settings and SwiftUI's
/// `.formStyle(.grouped)` draw, so the panes match other Mac apps.
@MainActor
enum SettingsFormMetrics {
    static let paneWidth: CGFloat = 500
    static let paneMargin: CGFloat = 20
    static let sectionSpacing: CGFloat = 20
    static let headerSpacing: CGFloat = 8
    static let groupCornerRadius: CGFloat = 10
    static let rowInset: CGFloat = 10
    static let rowVerticalInset: CGFloat = 11
    static var groupWidth: CGFloat { paneWidth - paneMargin * 2 }
}

/// A pane's content: sections stacked from the top at a fixed width. Rows stay
/// in place for the life of the pane and are only refreshed, so changing a
/// setting never drops keyboard focus or the VoiceOver cursor.
@MainActor
final class SettingsFormView: NSView {
    private let stack = NSStackView()

    init(sections: [NSView]) {
        super.init(frame: .zero)
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = SettingsFormMetrics.sectionSpacing
        stack.setViews(sections, in: .top)
        addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let margin = SettingsFormMetrics.paneMargin
        // No bottom constraint: the window follows `contentSize`, and must be
        // free to pass through other heights while it animates between panes.
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: margin),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: margin),
            stack.widthAnchor.constraint(equalToConstant: SettingsFormMetrics.groupWidth)
        ])
        for section in sections {
            section.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The size that shows every visible row without scrolling.
    var contentSize: NSSize {
        stack.layoutSubtreeIfNeeded()
        return NSSize(
            width: SettingsFormMetrics.paneWidth,
            height: ceil(stack.fittingSize.height) + SettingsFormMetrics.paneMargin * 2
        )
    }
}

/// A row in a `SettingsSectionView`, which draws the hairline above itself.
@MainActor
protocol SettingsSectionRow: NSView {
    var showsSeparator: Bool { get set }
}

/// A titled group of rows, with an optional explanation under it.
@MainActor
final class SettingsSectionView: NSStackView {
    convenience init(title: String? = nil, rows: [any SettingsSectionRow], footer: String? = nil) {
        self.init(title: title, group: SettingsGroupView(rows: rows), footer: footer)
    }

    /// A group with one view that lays out its own rows.
    convenience init(title: String? = nil, content: NSView, footer: String? = nil) {
        self.init(title: title, group: SettingsGroupView(content: content), footer: footer)
    }

    private init(title: String?, group: SettingsGroupView, footer: String?) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = SettingsFormMetrics.headerSpacing
        translatesAutoresizingMaskIntoConstraints = false

        if let title {
            let header = TaskMenuAppKit.label(title, font: .boldSystemFont(ofSize: NSFont.systemFontSize))
            addArrangedSubview(inset(header))
        }

        group.setAccessibilityElement(true)
        group.setAccessibilityRole(.group)
        group.setAccessibilityLabel(title)
        addArrangedSubview(group)
        group.widthAnchor.constraint(equalTo: widthAnchor).isActive = true

        if let footer {
            addArrangedSubview(inset(SettingsRowView.detailLabel(footer)))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Lines headers and footers up with the text inside the group.
    private func inset(_ label: NSTextField) -> NSView {
        let container = NSView()
        container.addSubview(label)
        let inset = SettingsFormMetrics.rowInset
        TaskMenuAppKit.pin(label, to: container, insets: NSEdgeInsets(top: 0, left: inset, bottom: 0, right: inset))
        container.widthAnchor.constraint(equalToConstant: SettingsFormMetrics.groupWidth).isActive = true
        return container
    }
}

/// The rounded box behind a section's rows. `NSBox` resolves its fill at draw
/// time, so it follows light, dark and increased-contrast changes by itself.
@MainActor
private final class SettingsGroupView: NSBox {
    convenience init(rows: [any SettingsSectionRow]) {
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        self.init(content: stack)
        for (index, row) in rows.enumerated() {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            row.showsSeparator = index > 0
        }
    }

    init(content: NSView) {
        super.init(frame: .zero)
        boxType = .custom
        titlePosition = .noTitle
        borderWidth = 0
        cornerRadius = SettingsFormMetrics.groupCornerRadius
        fillColor = .quaternarySystemFill
        contentViewMargins = .zero
        translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        contentView = container
        container.addSubview(content)
        TaskMenuAppKit.pin(content, to: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// One setting: a title and optional detail on the left, a control on the
/// right. The row draws the hairline above itself, so hiding a row hides its
/// separator too.
@MainActor
final class SettingsRowView: NSView, SettingsSectionRow {
    private let titleLabel: NSTextField
    private let detail: NSTextField
    private let separator = TaskMenuAppKit.separator()

    var title: String {
        get { titleLabel.stringValue }
        set { titleLabel.stringValue = newValue }
    }

    /// The whole title, where a long one is cut short.
    var titleToolTip: String? {
        get { titleLabel.toolTip }
        set { titleLabel.toolTip = newValue }
    }

    /// Empty hides the detail line.
    var detailText: String {
        get { detail.stringValue }
        set {
            detail.stringValue = newValue
            detail.isHidden = newValue.isEmpty
        }
    }

    var isDetailAnError = false {
        didSet { detail.textColor = isDetailAnError ? .systemRed : .secondaryLabelColor }
    }

    var showsSeparator: Bool {
        get { !separator.isHidden }
        set { separator.isHidden = !newValue }
    }

    /// `accessory` goes under the title and detail.
    init(
        title: String, detail detailText: String = "", image: NSImage? = nil, control: NSView? = nil,
        accessory: NSView? = nil
    ) {
        titleLabel = TaskMenuAppKit.label(title)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        detail = Self.detailLabel(detailText)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        self.detailText = detailText

        let text = NSStackView(views: [titleLabel, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        if let accessory {
            text.addArrangedSubview(accessory)
            text.setCustomSpacing(6, after: detail)
        }
        text.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(text)
        addSubview(separator)

        let inset = SettingsFormMetrics.rowInset
        let vertical = SettingsFormMetrics.rowVerticalInset
        var textLeading = leadingAnchor
        var constraints = [
            text.topAnchor.constraint(equalTo: topAnchor, constant: vertical),
            text.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -vertical),
            separator.topAnchor.constraint(equalTo: topAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset)
        ]
        if let image {
            let imageView = NSImageView(image: image)
            imageView.contentTintColor = .secondaryLabelColor
            // Decorative: the row's text says everything the picture does.
            imageView.setAccessibilityElement(false)
            imageView.translatesAutoresizingMaskIntoConstraints = false
            imageView.setContentHuggingPriority(.required, for: .horizontal)
            addSubview(imageView)
            constraints += [
                imageView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
                imageView.centerYAnchor.constraint(equalTo: centerYAnchor)
            ]
            textLeading = imageView.trailingAnchor
        }
        constraints.append(text.leadingAnchor.constraint(equalTo: textLeading, constant: inset))

        if let control {
            control.translatesAutoresizingMaskIntoConstraints = false
            control.setContentHuggingPriority(.required, for: .horizontal)
            control.setContentCompressionResistancePriority(.required, for: .horizontal)
            addSubview(control)
            constraints += [
                control.leadingAnchor.constraint(greaterThanOrEqualTo: text.trailingAnchor, constant: 16),
                control.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
                // Beside the title, like the grouped form, unless a picture
                // makes the row one tall unit.
                control.centerYAnchor.constraint(equalTo: image == nil ? titleLabel.centerYAnchor : centerYAnchor)
            ]
        } else {
            constraints.append(text.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -inset))
        }
        NSLayoutConstraint.activate(constraints)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    static func detailLabel(_ text: String) -> NSTextField {
        let label = TaskMenuAppKit.label(
            text,
            font: .systemFont(ofSize: NSFont.smallSystemFontSize),
            color: .secondaryLabelColor,
            lines: 0
        )
        // Room for the widest control beside it.
        label.preferredMaxLayoutWidth = 300
        return label
    }
}

/// A row that is not a title and a control: any view, across the group.
@MainActor
final class SettingsCustomRowView: NSView, SettingsSectionRow {
    private let separator = TaskMenuAppKit.separator()

    var showsSeparator: Bool {
        get { !separator.isHidden }
        set { separator.isHidden = !newValue }
    }

    init(_ content: NSView) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let side = SettingsFormMetrics.rowInset
        let vertical = SettingsFormMetrics.rowVerticalInset
        addSubview(content)
        TaskMenuAppKit.pin(content, to: self, insets: NSEdgeInsets(
            top: vertical, left: side, bottom: vertical, right: side
        ))
        addSubview(separator)
        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: topAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor, constant: side),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -side)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

@MainActor
final class SettingsSwitch: NSSwitch {
    private let onChange: (Bool) -> Void

    init(title: String, help: String, onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)
        controlSize = .mini
        target = self
        action = #selector(changed)
        setAccessibilityLabel(title)
        if !help.isEmpty { setAccessibilityHelp(help) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func changed() {
        onChange(state == .on)
    }
}

@MainActor
final class SettingsPopUpButton: NSPopUpButton {
    private let onChange: (Int) -> Void

    init(title: String, help: String, options: [String], onChange: @escaping (Int) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero, pullsDown: false)
        addItems(withTitles: options)
        target = self
        action = #selector(changed)
        setAccessibilityLabel(title)
        if !help.isEmpty { setAccessibilityHelp(help) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func changed() {
        onChange(indexOfSelectedItem)
    }
}

@MainActor
final class SettingsButton: NSButton {
    private let onPress: () -> Void

    init(title: String, onPress: @escaping () -> Void) {
        self.onPress = onPress
        super.init(frame: .zero)
        self.title = title
        bezelStyle = .push
        setButtonType(.momentaryPushIn)
        target = self
        action = #selector(press)
    }

    /// Link-styled button that opens `url` in the default browser.
    convenience init(link title: String, symbolName: String, url: URL) {
        self.init(title: title) { NSWorkspace.shared.open(url) }
        // Decorative: the title names the link.
        image = TaskMenuAppKit.symbol(symbolName, pointSize: 12)
        imagePosition = .imageLeading
        imageHugsTitle = true
        isBordered = false
        contentTintColor = .linkColor
        toolTip = url.absoluteString
        setAccessibilityRole(.link)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func press() {
        onPress()
    }
}
