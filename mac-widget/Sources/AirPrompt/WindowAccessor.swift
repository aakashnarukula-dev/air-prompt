import SwiftUI
import AppKit

struct WindowAccessor: NSViewRepresentable {
    let size: CGSize

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let size = self.size
        let coordinator = context.coordinator
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            // Fully borderless — removes the black title bar area
            window.styleMask = [.borderless, .fullSizeContentView]
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.level = .floating
            window.isMovableByWindowBackground = true
            // Visible on every Space + over fullscreen apps, and stationary so it
            // doesn't scroll away when the cursor-follow moves it between displays.
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
            window.setContentSize(size)
            Self.positionBottomRight(window: window, size: size)
            // Start following the cursor across monitors.
            coordinator.attach(window: window, size: size)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let size = self.size
        let coordinator = context.coordinator
        DispatchQueue.main.async {
            guard let window = nsView.window else { return }
            coordinator.updateSize(size)
            if window.contentLayoutRect.size != size {
                let oldFrame = window.frame
                window.setContentSize(size)
                window.setFrameOrigin(NSPoint(x: oldFrame.origin.x + oldFrame.width - size.width, y: oldFrame.origin.y))
            }
        }
    }

    private static func positionBottomRight(window: NSWindow, size: CGSize) {
        guard let screen = window.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let full = screen.frame
        let margin: CGFloat = 12
        let originX = visible.maxX - size.width - margin
        // Anchor to the true screen bottom (full.minY) so the widget sits in the
        // bottom-right corner level with the dock, not above the dock's top edge.
        let originY = full.minY + margin
        window.setFrameOrigin(NSPoint(x: originX, y: originY))
    }

    @MainActor
    final class Coordinator {
        private var follower: ScreenFollower?

        func attach(window: NSWindow, size: CGSize) {
            if follower == nil {
                follower = ScreenFollower(window: window, size: size)
            }
        }

        func updateSize(_ size: CGSize) {
            follower?.size = size
        }
    }
}
