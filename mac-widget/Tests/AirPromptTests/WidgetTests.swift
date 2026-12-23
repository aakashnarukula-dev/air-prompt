import SwiftUI
import AppKit
import Testing
@testable import AirPrompt

@Test func positionSurvivesRelaunchAndScreenChanges() {
    let visible = CGRect(x: -1440, y: 80, width: 1440, height: 800)
    let size = CGSize(width: 189, height: 58)
    #expect(WidgetPlacement.origin(size: size, visible: visible, saved: nil) == CGPoint(x: -201, y: 92))
    let saved = CGPoint(x: -700, y: 173)
    #expect(WidgetPlacement.origin(size: size, visible: visible, saved: saved) == saved)
    #expect(WidgetPlacement.origin(size: size, visible: visible, saved: CGPoint(x: -1600, y: 920)) == CGPoint(x: -1440, y: 822))
    #expect(WidgetPlacement.origin(size: size, visible: visible, saved: .zero) == CGPoint(x: -189, y: 80))
}

@Test func noPollingWhenHiddenOrOnASingleDisplay() {
    #expect(!WidgetPlacement.shouldPoll(displayCount: 1, visible: true))
    #expect(!WidgetPlacement.shouldPoll(displayCount: 2, visible: false))
    #expect(WidgetPlacement.shouldPoll(displayCount: 2, visible: true))
}

@Test func retriesBackOffUntilSessionReady() {
    var delay = ReconnectDelay()
    #expect((0..<7).map { _ in delay.next() } == [2, 4, 8, 16, 32, 60, 60])
    delay.reset()
    #expect(delay.next() == 2)
}

@Test @MainActor func floatingGripMovesAndRestoresWindow() async throws {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 189, height: 58),
                          styleMask: [.titled], backing: .buffered, defer: false)
    let host = NSHostingView(rootView: WidgetView().environmentObject(WidgetStore()))
    window.contentView = host
    window.orderFrontRegardless()
    defer { window.orderOut(nil) }
    try await Task.sleep(for: .milliseconds(250))
    #expect(window.level == .floating)
    #expect(window.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]))
    func grip(in view: NSView) -> DragNSView? {
        if let grip = view as? DragNSView { return grip }
        for child in view.subviews {
            if let grip = grip(in: child) { return grip }
        }
        return nil
    }
    let handle = try #require(grip(in: host))
    let start = handle.convert(CGPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
    #expect(host.hitTest(start) === handle)
    let screen = try #require(window.screen)
    let target = CGPoint(x: screen.visibleFrame.midX - 100, y: screen.visibleFrame.midY)
    window.setFrameOrigin(CGPoint(x: screen.visibleFrame.minX + 20, y: screen.visibleFrame.minY + 20))
    let from = window.frame.origin
    let drag = CGPoint(x: start.x + target.x - from.x, y: start.y + target.y - from.y)
    func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                        windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                                        clickCount: 1, pressure: 1))
    }
    handle.mouseDown(with: try event(.leftMouseDown, start))
    handle.mouseDragged(with: try event(.leftMouseDragged, drag))
    handle.mouseUp(with: try event(.leftMouseUp, start))
    #expect(abs(window.frame.minX - target.x) <= 1)
    #expect(abs(window.frame.minY - target.y) <= 1)
    let moved = window.frame.origin
    window.setFrameOrigin(from)
    let follower = ScreenFollower(window: window)
    #expect(window.frame.origin == moved)
    withExtendedLifetime(follower) {}
}
