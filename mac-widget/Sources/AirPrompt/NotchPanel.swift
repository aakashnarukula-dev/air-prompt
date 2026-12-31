import AppKit
import SwiftUI

/// All measurements are in global AppKit points. The safe area can include
/// half points on Retina displays. Round outwards so no controls are obscured.
struct NotchLayout: Equatable {
    let centerX: CGFloat
    let top: CGFloat
    let gap: CGFloat
    let height: CGFloat

    init(frame: CGRect, inset: CGFloat, left: CGRect?, right: CGRect?, menuHeight: CGFloat = 30) {
        top = frame.maxY
        if inset > 0, let left, let right, right.minX > left.maxX {
            centerX = (left.maxX + right.minX) / 2
            gap = ceil(right.minX - left.maxX)
            height = ceil(inset)
        } else {
            centerX = frame.midX
            // Match the camera space on the MacBook and leave the outer
            // control slots free for SyncShot and Nudge on external screens.
            gap = 208
            height = max(22, menuHeight)
        }
    }

    init(screen: NSScreen) {
        self.init(frame: screen.frame, inset: screen.safeAreaInsets.top,
                  left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea,
                  menuHeight: screen.frame.maxY - screen.visibleFrame.maxY)
    }

    static let wing: CGFloat = 54

    var frame: CGRect {
        let width = gap + 2 * Self.wing
        return CGRect(x: centerX - width / 2, y: top - height, width: width, height: height)
    }
}

// Leave the editor key even when the user clicks the microphone or pastes.
private final class TopPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // This panel intentionally occupies the menu-bar strip.
        frameRect
    }
}

private final class NotchHost: NSHostingView<NotchView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class NotchController: NSObject {
    private var panels: [NSNumber: TopPanel] = [:]
    private let store: WidgetStore
    private(set) var isVisible = false

    init(store: WidgetStore) {
        self.store = store
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    private func makePanel() -> TopPanel {
        let panel = TopPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.identifier = NSUserInterfaceItemIdentifier("airprompt-notch")
        panel.title = "Air Prompt"
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.animationBehavior = .none
        return panel
    }

    func show() {
        isVisible = true
        updateDisplays(NSScreen.screens)
    }

    // All panels control one recording session. Reuse their hosting views on
    // resolution changes and release disconnected screens and their animations.
    func updateDisplays(_ screens: [NSScreen]) {
        guard isVisible else { return }
        var remaining = panels
        panels.removeAll(keepingCapacity: true)
        for screen in screens {
            guard let id = screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber else { continue }
            let panel = remaining.removeValue(forKey: id) ?? makePanel()
            let layout = NotchLayout(screen: screen)
            let view = NotchView(store: store, layout: layout)
            if let host = panel.contentView as? NotchHost {
                if host.rootView.layout != layout { host.rootView = view }
            } else {
                let host = NotchHost(rootView: view)
                host.sizingOptions = []
                host.safeAreaRegions = []
                panel.contentView = host
            }
            panels[id] = panel
            panel.setFrame(layout.frame, display: true)
            panel.orderFrontRegardless()
        }
        for panel in remaining.values {
            panel.orderOut(nil)
            panel.contentView = nil
        }
    }

    func hide() {
        updateDisplays([])
        isVisible = false
    }

    @objc private func screenChanged() {
        updateDisplays(NSScreen.screens)
    }
}
