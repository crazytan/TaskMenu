import SwiftUI

/// Tells when a finger lands on this view, and leaves the touch to whatever
/// is there. A SwiftUI tap gesture around a `List` keeps its rows from
/// being selected.
struct TouchWatcher: UIViewRepresentable {
    let touched: () -> Void

    func makeUIView(context: Context) -> TouchWatcherView { TouchWatcherView() }

    func updateUIView(_ view: TouchWatcherView, context: Context) { view.touched = touched }
}

final class TouchWatcherView: UIView {
    var touched: () -> Void = {}
    private let recognizer = TouchDownRecognizer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        recognizer.began = { [weak self] touch in
            guard let self, bounds.contains(touch.location(in: self)) else { return }
            touched()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    // On the window, which sees the touches of every view in it.
    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        recognizer.view?.removeGestureRecognizer(recognizer)
        newWindow?.addGestureRecognizer(recognizer)
    }
}

/// Never recognizes anything, so it holds up no other recognizer.
private final class TouchDownRecognizer: UIGestureRecognizer {
    var began: (UITouch) -> Void = { _ in }

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = touches.first { began(touch) }
        state = .failed
    }
}
