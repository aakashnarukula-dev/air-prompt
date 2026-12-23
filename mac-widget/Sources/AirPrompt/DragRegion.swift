import AppKit

/// Attached to the entire hosting view so the buttons and gaps behave alike.
/// A small tolerance lets clicks survive normal hand movement.
final class WidgetDrag: NSGestureRecognizer, ObservableObject {
    private var anchor: CGPoint?
    private var moved = false

    // SwiftUI can also recognize a click when the button travels with the
    // pointer. Block its action for the rest of that mouse-up event.
    func click(_ action: () -> Void) {
        if !moved { action() }
    }

    override func shouldBeRequiredToFail(by otherGestureRecognizer: NSGestureRecognizer) -> Bool { true }
    override func canBePrevented(by preventingGestureRecognizer: NSGestureRecognizer) -> Bool { false }

    override func mouseDown(with event: NSEvent) {
        moved = false
        anchor = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window = view?.window, let anchor else { return }
        let point = event.locationInWindow
        if state == .possible {
            guard hypot(point.x - anchor.x, point.y - anchor.y) >= 3 else { return }
            moved = true
            state = .began
        } else if state == .began || state == .changed {
            state = .changed
        }
        guard state == .began || state == .changed else { return }
        let mouse = window.convertPoint(toScreen: point)
        window.setFrameOrigin(CGPoint(x: mouse.x - anchor.x, y: mouse.y - anchor.y))
    }

    override func mouseUp(with event: NSEvent) {
        guard state == .began || state == .changed else {
            state = .failed
            return
        }
        if let window = view?.window { ScreenFollower.savePosition(of: window) }
        state = .ended
        DispatchQueue.main.async { [weak self] in self?.moved = false }
    }

    override func reset() {
        anchor = nil
        super.reset()
    }
}
