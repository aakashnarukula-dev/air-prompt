import SwiftUI
import AppKit

struct WindowAccessor: NSViewRepresentable {
    let size: CGSize
    let drag: WidgetDrag

    func makeNSView(context: Context) -> NSView { WindowAnchor(size: size, drag: drag) }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

// The pill has a fixed size. Configure once per window attachment, never per transcript update.
private final class WindowAnchor: NSView {
    private let size: CGSize
    private var follower: ScreenFollower?
    private let drag: WidgetDrag

    init(size: CGSize, drag: WidgetDrag) {
        self.drag = drag
        self.size = size
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        drag.view?.removeGestureRecognizer(drag)
        follower = nil
        guard let window else { return }
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window, self.follower == nil else { return }
            window.styleMask = [.borderless, .fullSizeContentView]
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
            window.setContentSize(self.size)
            self.drag.delaysPrimaryMouseButtonEvents = true
            window.contentView?.addGestureRecognizer(self.drag)
            self.follower = ScreenFollower(window: window)
        }
    }
}
