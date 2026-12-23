import AppKit

struct WidgetPlacement {
    static func origin(size: CGSize, visible: CGRect, saved: CGPoint?) -> CGPoint {
        let right = max(visible.minX, visible.maxX - size.width)
        let top = max(visible.minY, visible.maxY - size.height)
        let point = saved ?? CGPoint(x: right - 12, y: visible.minY + 12)
        return CGPoint(x: min(right, max(visible.minX, point.x)),
                       y: min(top, max(visible.minY, point.y)))
    }

    static func shouldPoll(displayCount: Int, visible: Bool) -> Bool {
        displayCount > 1 && visible
    }
}

@MainActor
final class ScreenFollower: NSObject {
    private weak var window: NSWindow?
    private var timer: Timer?
    private var lastScreen: NSScreen?

    init(window: NSWindow) {
        self.window = window
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(displaysChanged),
                           name: NSApplication.didChangeScreenParametersNotification, object: nil)
        center.addObserver(self, selector: #selector(updatePolling),
                           name: NSWindow.didChangeOcclusionStateNotification, object: window)
        displaysChanged()
    }

    private static func key(_ screen: NSScreen) -> String {
        let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return "widgetOrigin." + (id?.stringValue ?? "main")
    }

    // Store coordinates relative to the display, including for displays left of the main one.
    static func savePosition(of window: NSWindow) {
        guard let screen = window.screen else { return }
        let frame = screen.visibleFrame
        let point = WidgetPlacement.origin(size: window.frame.size, visible: frame, saved: window.frame.origin)
        window.setFrameOrigin(point)
        UserDefaults.standard.set([point.x - frame.minX, point.y - frame.minY], forKey: key(screen))
        UserDefaults.standard.set(key(screen), forKey: "widgetLastDisplay")
    }

    private func position(on screen: NSScreen) {
        guard let window else { return }
        let frame = screen.visibleFrame
        var point: CGPoint?
        if let offset = UserDefaults.standard.array(forKey: Self.key(screen)) as? [Double], offset.count == 2 {
            point = CGPoint(x: frame.minX + offset[0], y: frame.minY + offset[1])
        }
        window.setFrameOrigin(WidgetPlacement.origin(size: window.frame.size, visible: frame, saved: point))
        lastScreen = screen
    }

    @objc private func displaysChanged() {
        let saved = UserDefaults.standard.string(forKey: "widgetLastDisplay")
        let preferred = NSScreen.screens.first { Self.key($0) == saved }
        if let screen = preferred ?? window?.screen ?? NSScreen.main { position(on: screen) }
        updatePolling()
    }

    @objc private func updatePolling() {
        timer?.invalidate()
        timer = nil
        guard WidgetPlacement.shouldPoll(displayCount: NSScreen.screens.count,
                                         visible: window?.occlusionState.contains(.visible) == true) else { return }
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.08
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard let window, !window.isKeyWindow, NSEvent.pressedMouseButtons == 0 else { return }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) else { return }
        if window.frame.contains(mouse) { lastScreen = screen; return }
        guard screen != lastScreen else { return }
        position(on: screen)
    }

    deinit { timer?.invalidate() }
}
