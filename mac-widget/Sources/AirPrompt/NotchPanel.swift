import AppKit
import SwiftUI

/// All measurements are in global AppKit points. The safe area can include
/// half points on Retina displays. Round outwards so no controls are obscured.
struct NotchLayout: Equatable {
    let centerX: CGFloat
    let top: CGFloat
    let gap: CGFloat
    let height: CGFloat

    init(frame: CGRect, inset: CGFloat, left: CGRect?, right: CGRect?) {
        top = frame.maxY
        if inset > 0, let left, let right, right.minX > left.maxX {
            centerX = (left.maxX + right.minX) / 2
            gap = ceil(right.minX - left.maxX)
            height = ceil(inset)
        } else {
            centerX = frame.midX
            gap = 0
            height = 30
        }
    }

    init(screen: NSScreen) {
        self.init(frame: screen.frame, inset: screen.safeAreaInsets.top,
                  left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea)
    }

    static let wing: CGFloat = 54

    // The center of the menu bar can be entirely behind the camera.
    // Keep the controls in place and reserve the stroke below that cutout.
    static let rimWidth: CGFloat = 2
    var rimClearance: CGFloat { gap > 0 ? Self.rimWidth : 0 }

    var frame: CGRect {
        let width = gap + 2 * Self.wing
        let panelHeight = height + rimClearance
        return CGRect(x: centerX - width / 2, y: top - panelHeight, width: width, height: panelHeight)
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
    private let panel = TopPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
    private let store: WidgetStore
    var isVisible: Bool { panel.isVisible }

    init(store: WidgetStore) {
        self.store = store
        super.init()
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
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    // Prefer the camera display, even when an external monitor has focus.
    // With the lid closed, use the primary display's top center.
    static var screen: NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens.first
    }

    func show() {
        guard let screen = Self.screen else { return }
        present(NotchLayout(screen: screen))
    }

    func present(_ next: NotchLayout) {
        let host = NotchHost(rootView: NotchView(store: store, layout: next))
        host.sizingOptions = []
        host.safeAreaRegions = []
        panel.contentView = host
        panel.setFrame(next.frame, display: true)
        panel.orderFrontRegardless()
    }

    func hide() {
        panel.orderOut(nil)
        panel.contentView = nil
    }

    @objc private func screenChanged() {
        if isVisible { show() }
    }
}
