import AppKit

/// A graphical calendar over a page of the popover or window, rather than in
/// an `NSPopover`. A nested popover would live in its own window, which both
/// the status item's `.transient` popover and its outside-click monitors
/// treat as a click elsewhere, closing the whole panel mid-edit.
@MainActor
final class TaskCalendarOverlay {
    let picker = NSDatePicker()
    /// Where macOS draws the six weeks, as parts of the height from the top.
    private static let weeksTop: CGFloat = 0.26
    private static let weekHeight: CGFloat = 0.121
    /// The date before the click being handled.
    private var shownDate: Date
    /// Whether the month of `shownDate` may no longer be the one on screen.
    private var hasTurnedPage = false
    private var clickedPoint: NSPoint?
    private let scrim = TaskCalendarScrimView()
    private let onChoose: (Date) -> Void
    private let onClose: () -> Void

    /// Opens at once, over `host`, next to `anchor` inside it. `onClose` runs
    /// after a choice, a click outside, Escape, or `close()`.
    init(
        date: Date,
        anchor: NSView,
        host: NSView,
        horizontalInset: CGFloat = 10,
        opensAbove: Bool = false,
        onChoose: @escaping (Date) -> Void,
        onClose: @escaping () -> Void
    ) {
        shownDate = date
        self.onChoose = onChoose
        self.onClose = onClose

        scrim.translatesAutoresizingMaskIntoConstraints = false
        scrim.onClose = { [weak self] in
            self?.close()
        }
        scrim.onMouseDown = { [weak self] in
            self?.willClick($0)
        }

        let panel = NSVisualEffectView()
        panel.material = .popover
        panel.blendingMode = .withinWindow
        panel.state = .active
        panel.wantsLayer = true
        panel.layer?.cornerRadius = 8
        panel.layer?.borderWidth = 1
        panel.layer?.borderColor = NSColor.separatorColor.cgColor
        panel.translatesAutoresizingMaskIntoConstraints = false

        picker.datePickerElements = .yearMonthDay
        picker.datePickerStyle = .clockAndCalendar
        picker.drawsBackground = false
        picker.isBordered = false
        picker.dateValue = date
        picker.target = self
        picker.action = #selector(pickerChanged(_:))
        picker.translatesAutoresizingMaskIntoConstraints = false

        panel.addSubview(picker)
        scrim.addSubview(panel)
        host.addSubview(scrim, positioned: .above, relativeTo: nil)

        let besideAnchor = opensAbove
            ? panel.bottomAnchor.constraint(equalTo: anchor.topAnchor, constant: -6)
            : panel.topAnchor.constraint(equalTo: anchor.bottomAnchor, constant: 6)
        NSLayoutConstraint.activate([
            scrim.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            scrim.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            scrim.topAnchor.constraint(equalTo: host.topAnchor),
            scrim.bottomAnchor.constraint(equalTo: host.bottomAnchor),

            picker.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 10),
            picker.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -10),
            picker.topAnchor.constraint(equalTo: panel.topAnchor, constant: 10),
            picker.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -10),

            besideAnchor,
            panel.trailingAnchor.constraint(lessThanOrEqualTo: host.trailingAnchor, constant: -horizontalInset),
            panel.leadingAnchor.constraint(greaterThanOrEqualTo: host.leadingAnchor, constant: horizontalInset)
        ])

        // Prefer right-alignment with the anchor, but let the inset
        // constraints above win if that would overflow the popover.
        let preferredTrailing = panel.trailingAnchor.constraint(equalTo: anchor.trailingAnchor)
        preferredTrailing.priority = .defaultHigh
        preferredTrailing.isActive = true

        host.window?.makeFirstResponder(picker)
    }

    func close() {
        guard scrim.superview != nil else { return }
        scrim.removeFromSuperview()
        onClose()
    }

    @objc private func pickerChanged(_ sender: NSDatePicker) {
        var day: Date? = sender.dateValue
        if let clickedPoint, sender.dateValue == shownDate {
            // Also what macOS reports for a grey day of the month before or
            // after, which it only turns to.
            day = hasTurnedPage ? nil : self.day(at: clickedPoint) ?? shownDate
        }
        guard let day else { return }
        onChoose(day)
        close()
    }

    private func willClick(_ event: NSEvent) {
        let point = picker.convert(event.locationInWindow, from: nil)
        guard picker.bounds.contains(point) else { return }
        clickedPoint = point
        if week(at: point) < 0 { hasTurnedPage = true }
    }

    /// Below 0 for the month's name and arrows, and the names of the days.
    private func week(at point: NSPoint) -> Int {
        let bounds = picker.bounds
        let top = (picker.isFlipped ? point.y - bounds.minY : bounds.maxY - point.y) / bounds.height
        return Int(((top - Self.weeksTop) / Self.weekHeight).rounded(.down))
    }

    /// The day at a point while the month of `shownDate` is on screen.
    private func day(at point: NSPoint) -> Date? {
        let calendar = picker.calendar ?? .current
        let week = week(at: point)
        guard (0..<6).contains(week),
              let first = calendar.dateInterval(of: .month, for: shownDate)?.start else { return nil }
        var column = Int((point.x - picker.bounds.minX) / picker.bounds.width * 7)
        if picker.userInterfaceLayoutDirection == .rightToLeft { column = 6 - column }
        let lead = (calendar.component(.weekday, from: first) - calendar.firstWeekday + 7) % 7
        return calendar.date(byAdding: .day, value: week * 7 + column - lead, to: first)
    }
}

/// Covers the page behind the calendar: a click there closes it.
@MainActor
private final class TaskCalendarScrimView: NSView {
    var onClose: (() -> Void)?
    /// Before a click reaches the calendar.
    var onMouseDown: ((NSEvent) -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        if let event = NSApp.currentEvent, event.type == .leftMouseDown, event.window === window {
            onMouseDown?(event)
        }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {
        onClose?()
    }

    override func rightMouseDown(with event: NSEvent) {
        onClose?()
    }

    override func cancelOperation(_ sender: Any?) {
        onClose?()
    }
}
