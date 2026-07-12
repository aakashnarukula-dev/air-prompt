import AppKit

// Multi-monitor "follow the cursor" for the widget pill — ported from SyncShot's
// floating pill. Polls which display the mouse cursor is on and, when the cursor
// crosses to a DIFFERENT display, moves the widget to that display's bottom-right
// corner (the widget's existing anchor). It only repositions on a screen change,
// preserves the window size, and pauses while the widget is focused or the cursor
// is inside it so it never yanks the pill out from under an interaction.
//
// Uses `NSEvent.mouseLocation` + `NSScreen` (both global, bottom-left-origin
// points) — no Accessibility/Screen-Recording permission required, matching
// SyncShot's `CGEventCreate(NULL)` approach.
@MainActor
final class ScreenFollower {
    private weak var window: NSWindow?
    var size: CGSize

    private let margin: CGFloat = 12
    private let pollInterval: TimeInterval = 0.4  // SyncShot's POLL_MS
    private var timer: Timer?
    private var lastScreenNumber: NSNumber?

    init(window: NSWindow, size: CGSize) {
        self.window = window
        self.size = size
        // Seed with the launch screen so we don't snap on the very first tick.
        lastScreenNumber = Self.screenNumber(window.screen)
        start()
    }

    private func start() {
        timer?.invalidate()
        let t = Timer(timeInterval: pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        guard let window else { return }
        // Don't move the pill mid-interaction.
        if window.isKeyWindow { return }
        let mouse = NSEvent.mouseLocation
        if window.frame.contains(mouse) { return }
        guard let screen = Self.screen(containing: mouse) else { return }
        let num = Self.screenNumber(screen)
        // Same display as last time → cursor hasn't crossed monitors, do nothing.
        if let num, num == lastScreenNumber { return }
        lastScreenNumber = num
        reposition(window: window, to: screen)
    }

    private func reposition(window: NSWindow, to screen: NSScreen) {
        let visible = screen.visibleFrame
        let full = screen.frame
        let originX = visible.maxX - size.width - margin
        // Anchor to the true screen bottom so it sits level with the dock.
        let originY = full.minY + margin
        window.setFrameOrigin(NSPoint(x: originX, y: originY))
    }

    private static func screen(containing point: NSPoint) -> NSScreen? {
        NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
    }

    private static func screenNumber(_ screen: NSScreen?) -> NSNumber? {
        screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
    }

    deinit {
        timer?.invalidate()
    }
}
