import AppKit

/// Sizes for a menu bar popover dragged by its edges. The popover stays under
/// its icon, so its top never moves and it widens on both sides, until one of
/// them meets the edge of the screen.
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
            size.width = width(dragging: edge.direction, from: start, by: pointer.x - start.pointer.x)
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

    private static func width(dragging direction: CGFloat, from start: Start, by offset: CGFloat) -> CGFloat {
        let isRight = direction > 0
        let near = isRight ? start.frame.maxX - start.anchorX : start.anchorX - start.frame.minX
        let far = start.frame.width - near
        // The dragged edge is already at the screen's: it can't go further,
        // and comes back only once the popover is narrow enough.
        if far > near + 1 {
            return start.frame.width + direction * offset
        }
        // The far side follows as long as it has room; then it stays put.
        let farRoom = near > far + 1 ? far : isRight ? start.anchorX - start.screen.minX : start.screen.maxX - start.anchorX
        let distance = near + direction * offset
        return distance <= farRoom ? 2 * distance : distance + farRoom
    }
}

/// An invisible strip inside the popover's border that resizes it.
@MainActor
final class PopoverResizeHandle: NSView {
    static let thickness: CGFloat = 5
    static let cornerLength: CGFloat = 14

    let edge: PopoverResizing.Edge
    /// In screen coordinates: the window moves while it is resized.
    var onBegin: (NSPoint) -> Void = { _ in }
    var onDrag: (NSPoint) -> Void = { _ in }
    var onEnd: () -> Void = {}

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
            let isCorner = edge.direction != 0 && edge.movesBottom
            var constraints = [handle.bottomAnchor.constraint(equalTo: view.bottomAnchor)]
            if edge.direction <= 0 {
                constraints.append(handle.leadingAnchor.constraint(equalTo: view.leadingAnchor))
            }
            if edge.direction >= 0 {
                constraints.append(handle.trailingAnchor.constraint(equalTo: view.trailingAnchor))
            }
            if edge.direction != 0 {
                constraints.append(handle.widthAnchor.constraint(equalToConstant: isCorner ? cornerLength : thickness))
            }
            constraints.append(edge.movesBottom
                ? handle.heightAnchor.constraint(equalToConstant: isCorner ? cornerLength : thickness)
                : handle.topAnchor.constraint(equalTo: view.topAnchor))
            NSLayoutConstraint.activate(constraints)
            return handle
        }
    }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }

    private var cursor: NSCursor {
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
