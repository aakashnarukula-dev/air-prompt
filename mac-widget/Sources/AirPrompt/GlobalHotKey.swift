import AppKit

// Fires onPress when the user double-taps the Control (⌃) key — the same gesture
// style as Apple's built-in Dictation. A "tap" is a brief press-and-release of
// Control alone; two taps within doubleTapWindow trigger the action. Holding
// Control, or combining it with another key/click, is treated as a modifier and
// never fires (so ⌃C etc. are unaffected).
final class GlobalHotKey {
    private let onPress: () -> Void
    private let maxTapDuration: TimeInterval
    private let doubleTapWindow: TimeInterval
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var controlDownAt: Date?
    private var lastTapAt: Date?

    init(maxTapDuration: TimeInterval = 0.35, doubleTapWindow: TimeInterval = 0.45, onPress: @escaping () -> Void) {
        self.onPress = onPress
        self.maxTapDuration = maxTapDuration
        self.doubleTapWindow = doubleTapWindow

        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handle(event)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handle(event)
            return event
        }
    }

    deinit {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
    }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .flagsChanged:
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags == .control {
                // Control pressed alone — start timing a potential tap.
                controlDownAt = Date()
            } else if flags.isEmpty {
                // All modifiers released. A brief Control press = one tap.
                if let down = controlDownAt, Date().timeIntervalSince(down) <= maxTapDuration {
                    registerTap()
                }
                controlDownAt = nil
            } else {
                // Control combined with another modifier → it's a chord, not a tap.
                controlDownAt = nil
                lastTapAt = nil
            }
        case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown:
            // A key/click while Control is held means Control is a modifier, not a tap.
            controlDownAt = nil
            lastTapAt = nil
        default:
            break
        }
    }

    private func registerTap() {
        let now = Date()
        if let last = lastTapAt, now.timeIntervalSince(last) <= doubleTapWindow {
            lastTapAt = nil
            DispatchQueue.main.async { self.onPress() }
        } else {
            lastTapAt = now
        }
    }
}

enum HotKeyBinding {
    static let display = "Double-tap ⌃"
}
