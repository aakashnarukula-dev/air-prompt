import AppKit
import ApplicationServices

struct WidgetPlacement {
    static func origin(size: CGSize, visible: CGRect, saved: CGPoint?,
                       screen: CGRect, dock: @autoclosure () -> CGRect?) -> CGPoint {
        let right = max(visible.minX, visible.maxX - size.width)
        let top = max(visible.minY, visible.maxY - size.height)
        let point = saved ?? CGPoint(x: right - 12, y: visible.minY + 12)
        let x = min(right, max(visible.minX, point.x))
        var bottom = visible.minY
        // visibleFrame excludes the whole bottom strip. Only query the Dock
        // for drops or restores in that strip, never during pointer movement.
        let strip = CGRect(x: screen.minX, y: screen.minY, width: screen.width,
                           height: visible.minY - screen.minY)
        if point.y < bottom, strip.height > 0, let dock = dock(), strip.intersects(dock),
           x + size.width <= dock.minX || x >= dock.maxX {
            bottom = screen.minY
        }
        return CGPoint(x: x, y: min(top, max(bottom, point.y)))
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

    // The Dock's accessibility list bounds cover the icons and their margins.
    // If access or geometry is unavailable, keep the safe visibleFrame limit.
    private static func dockFrame() -> CGRect? {
        guard AXIsProcessTrusted(), let primary = NSScreen.screens.first,
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else { return nil }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.1)
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXChildrenAttribute as CFString, &children) == .success,
              let elements = children as? [AXUIElement] else { return nil }
        for element in elements {
            AXUIElementSetMessagingTimeout(element, 0.1)
            var role: CFTypeRef?
            var value: CFTypeRef?
            var rect = CGRect.zero
            guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success,
                  role as? String == kAXListRole as String,
                  AXUIElementCopyAttributeValue(element, "AXFrame" as CFString, &value) == .success,
                  let value, CFGetTypeID(value) == AXValueGetTypeID(),
                  AXValueGetValue(value as! AXValue, .cgRect, &rect), !rect.isEmpty else { continue }
            // Accessibility measures down from the primary display's top edge.
            rect.origin.y = primary.frame.maxY - rect.maxY
            return rect
        }
        return nil
    }

    static func savePosition(of window: NSWindow) {
        guard let screen = window.screen else { return }
        let frame = screen.frame
        let point = WidgetPlacement.origin(size: window.frame.size, visible: screen.visibleFrame,
                                           saved: window.frame.origin, screen: frame, dock: dockFrame())
        window.setFrameOrigin(point)
        // Anchor to the display so resizing or hiding the Dock doesn't move the widget.
        UserDefaults.standard.set(["x": point.x - frame.minX, "y": point.y - frame.minY], forKey: key(screen))
        UserDefaults.standard.set(key(screen), forKey: "widgetLastDisplay")
    }

    private func position(on screen: NSScreen) {
        guard let window else { return }
        let visible = screen.visibleFrame
        let frame = screen.frame
        let saved = UserDefaults.standard.object(forKey: Self.key(screen))
        var point: CGPoint?
        if let offset = saved as? [String: Double], let x = offset["x"], let y = offset["y"] {
            point = CGPoint(x: frame.minX + x, y: frame.minY + y)
        } else if let offset = saved as? [Double], offset.count == 2 {
            // Earlier versions stored offsets from visibleFrame.
            point = CGPoint(x: visible.minX + offset[0], y: visible.minY + offset[1])
        }
        window.setFrameOrigin(WidgetPlacement.origin(size: window.frame.size, visible: visible,
                                                      saved: point, screen: frame, dock: Self.dockFrame()))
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
