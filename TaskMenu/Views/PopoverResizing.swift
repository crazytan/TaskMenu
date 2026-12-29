import AppKit

/// Sizes for a menu bar popover dragged by its edges. The popover stays under
/// its icon, so its top never moves and it widens on both sides, until one of
/// them meets the edge of the screen. That side is then pinned: only the other
/// one changes the width, until the popover is centered under its icon again.
enum PopoverResizing {
    enum Edge: CaseIterable, Sendable {
        case left, right, bottom, bottomLeft, bottomRight

        /// -1 to the left, 1 to the right, 0 for the bottom.
        var direction: CGFloat {
            switch self {
            case .left, .bottomLeft: -1
            case .right, .bottomRight: 1
            case .bottom: 0
            }
        }

        var movesBottom: Bool {
            switch self {
            case .left, .right: false
            case .bottom, .bottomLeft, .bottomRight: true
            }
        }
    }

    /// How things were when the drag began, in screen coordinates.
    struct Start: Equatable, Sendable {
        /// The popover's content.
        var frame: CGRect
        var pointer: CGPoint
        /// The middle of the icon.
        var anchorX: CGFloat
        /// Where the popover may be.
        var screen: CGRect
    }

    /// The size that keeps the dragged edge under the pointer, between
    /// `minimum` and what fits the screen.
    static func size(dragging edge: Edge, from start: Start, to pointer: CGPoint, minimum: CGSize) -> CGSize {
        var size = start.frame.size
        if edge.direction != 0 {
            size.width = width(dragging: edge, from: start, by: pointer.x - start.pointer.x)
        }
        if edge.movesBottom {
            size.height += start.pointer.y - pointer.y
        }
        // No taller than it may be when it opens again.
        let height = min(start.frame.maxY - start.screen.minY, start.screen.height)
        let maximum = CGSize(width: start.screen.width, height: height)
        return clamped(size, minimum: minimum, maximum: maximum)
    }

    /// `minimum` wins on a screen smaller than that.
    static func clamped(_ size: CGSize, minimum: CGSize, maximum: CGSize?) -> CGSize {
        let maximum = maximum ?? CGSize(width: CGFloat.infinity, height: CGFloat.infinity)
        return CGSize(
            width: max(min(size.width, maximum.width), minimum.width).rounded(),
            height: max(min(size.height, maximum.height), minimum.height).rounded()
        )
    }

    /// Whether the screen's edge holds this side, closer to the icon than the
    /// other one. Dragging it could only move the opposite side.
    static func isPinned(_ edge: Edge, frame: CGRect, anchorX: CGFloat) -> Bool {
        guard edge.direction != 0 else { return false }
        let (near, far) = distances(of: edge, frame: frame, anchorX: anchorX)
        return far > near + 1
    }

    /// From the icon to the edge's own side, and to the opposite one.
    private static func distances(of edge: Edge, frame: CGRect, anchorX: CGFloat) -> (near: CGFloat, far: CGFloat) {
        let left = anchorX - frame.minX
        let right = frame.maxX - anchorX
        return edge.direction > 0 ? (right, left) : (left, right)
    }

    private static func width(dragging edge: Edge, from start: Start, by offset: CGFloat) -> CGFloat {
        guard !isPinned(edge, frame: start.frame, anchorX: start.anchorX) else { return start.frame.width }
        let isRight = edge.direction > 0
        let (near, far) = distances(of: edge, frame: start.frame, anchorX: start.anchorX)
        // The far side follows as long as it has room; then it stays put.
        let farRoom = near > far + 1 ? far : isRight ? start.anchorX - start.screen.minX : start.screen.maxX - start.anchorX
        let distance = near + edge.direction * offset
        return distance <= farRoom ? 2 * distance : distance + farRoom
    }
}

/// An invisible strip inside the popover's border that resizes it; an L in the
/// corners, so what is near them can still be clicked.
@MainActor
final class PopoverResizeHandle: NSView {
    static let thickness: CGFloat = 8
    /// Thinner, to leave the list's scroller usable.
    static let rightThickness: CGFloat = 5
    static let cornerLength: CGFloat = 20

    let edge: PopoverResizing.Edge
    /// In screen coordinates: the window moves while it is resized.
    var onBegin: (NSPoint) -> Void = { _ in }
    var onDrag: (NSPoint) -> Void = { _ in }
    var onEnd: () -> Void = {}
    /// See `PopoverResizing.isPinned`.
    var isPinned: () -> Bool = { false }

    init(edge: PopoverResizing.Edge) {
        self.edge = edge
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Adds a handle for every edge, the corners over the sides.
    static func addAll(to view: NSView) -> [PopoverResizeHandle] {
        PopoverResizing.Edge.allCases.map { edge in
            let handle = PopoverResizeHandle(edge: edge)
            view.addSubview(handle)
            var constraints = [handle.bottomAnchor.constraint(equalTo: view.bottomAnchor)]
            if edge.direction <= 0 {
                constraints.append(handle.leadingAnchor.constraint(equalTo: view.leadingAnchor))
            }
            if edge.direction >= 0 {
                constraints.append(handle.trailingAnchor.constraint(equalTo: view.trailingAnchor))
            }
            if edge.direction != 0 {
                constraints.append(handle.widthAnchor.constraint(equalToConstant: handle.isCorner ? cornerLength : edge == .right ? rightThickness : thickness))
            }
            constraints.append(edge.movesBottom
                ? handle.heightAnchor.constraint(equalToConstant: handle.isCorner ? cornerLength : thickness)
                : handle.topAnchor.constraint(equalTo: view.topAnchor))
            NSLayoutConstraint.activate(constraints)
            return handle
        }
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var isCorner: Bool { edge.direction != 0 && edge.movesBottom }

    /// Where the edge can be grabbed: the whole strip, or a corner's two arms.
    var grabRects: [NSRect] {
        guard isCorner else { return [bounds] }
        let depth = Self.thickness
        return [
            NSRect(x: 0, y: 0, width: bounds.width, height: depth),
            NSRect(x: edge.direction < 0 ? 0 : bounds.width - depth, y: depth, width: depth, height: bounds.height - depth)
        ]
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        let local = convert(point, from: superview)
        return grabRects.contains { $0.contains(local) } ? hit : nil
    }

    /// The popover's place decides the cursor, so it is looked at again
    /// whenever the window moves or changes size.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        guard let window else { return }
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            center.addObserver(self, selector: #selector(windowFrameChanged), name: name, object: window)
        }
    }

    @objc private func windowFrameChanged() {
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        guard let cursor else { return }
        grabRects.forEach { addCursorRect($0, cursor: cursor) }
    }

    /// nil on a side that can't be dragged.
    var cursor: NSCursor? {
        let edge: PopoverResizing.Edge
        if isPinned() {
            guard isCorner else { return nil }
            edge = .bottom
        } else {
            edge = self.edge
        }
        if #available(macOS 15.0, *) {
            let position: NSCursor.FrameResizePosition = switch edge {
            case .left: .left
            case .right: .right
            case .bottom: .bottom
            case .bottomLeft: .bottomLeft
            case .bottomRight: .bottomRight
            }
            return .frameResize(position: position, directions: .all)
        }
        // No diagonal cursor before macOS 15.
        return edge.direction == 0 ? .resizeUpDown : .resizeLeftRight
    }

    override func mouseDown(with event: NSEvent) {
        onBegin(NSEvent.mouseLocation)
    }

    override func mouseDragged(with event: NSEvent) {
        onDrag(NSEvent.mouseLocation)
    }

    override func mouseUp(with event: NSEvent) {
        onEnd()
    }
}
