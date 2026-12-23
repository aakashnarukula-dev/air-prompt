import SwiftUI
import AppKit

// A dedicated grip keeps mouse tracking separate from the four action buttons.
struct DragRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragNSView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

final class DragNSView: NSView {
    private var offset: CGPoint?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        offset = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let offset else { return }
        let mouse = window.convertPoint(toScreen: event.locationInWindow)
        window.setFrameOrigin(CGPoint(x: mouse.x - offset.x, y: mouse.y - offset.y))
    }

    override func mouseUp(with event: NSEvent) {
        offset = nil
        if let window { ScreenFollower.savePosition(of: window) }
    }
}
