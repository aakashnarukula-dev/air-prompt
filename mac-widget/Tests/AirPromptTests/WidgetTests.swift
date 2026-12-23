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

@Test @MainActor func dragAnywhereMovesAndRestoresWindow() async throws {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 167, height: 58),
                          styleMask: [.titled], backing: .buffered, defer: false)
    let host = NSHostingView(rootView: WidgetView().environmentObject(WidgetStore()))
    window.contentView = host
    window.orderFrontRegardless()
    defer { window.orderOut(nil) }
    try await Task.sleep(for: .milliseconds(250))
    #expect(window.level == .floating)
    #expect(window.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]))
    let drag = try #require(host.gestureRecognizers.compactMap { $0 as? WidgetDrag }.first)
    #expect(abs(window.frame.width - 166.4) < 1)
    let screen = try #require(window.screen)
    window.center()
    let from = window.frame.origin
    func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws {
        let event = try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1,
            clickCount: 1, pressure: 1))
        window.sendEvent(event)
    }

    // Both margins, all four buttons (including disabled clipboards) and a gap.
    for x: CGFloat in [17, 36, 54, 71, 102, 134, 150] {
        window.setFrameOrigin(from)
        try send(.leftMouseDown, x, 29)
        try send(.leftMouseDragged, x + 24, 39)
        try await Task.sleep(for: .milliseconds(30))
        try send(.leftMouseUp, x, 29)
        var clicked = false
        drag.click { clicked = true }
        #expect(!clicked)
        #expect(abs(window.frame.minX - from.x - 24) <= 1)
        #expect(abs(window.frame.minY - from.y - 10) <= 1)
        try await Task.sleep(for: .milliseconds(30))
    }

    let moved = window.frame.origin
    try send(.leftMouseDown, 17, 29)
    try send(.leftMouseDragged, 18, 30)
    try send(.leftMouseUp, 18, 30)
    var clicked = false
    drag.click { clicked = true }
    #expect(clicked)
    #expect(window.frame.origin == moved)
    #expect(screen.visibleFrame.contains(window.frame))
    window.setFrameOrigin(from)
    let follower = ScreenFollower(window: window)
    #expect(window.frame.origin == moved)
    withExtendedLifetime(follower) {}
}

@Test @MainActor func capturedPillHasNoDetachedSideStrokes() async throws {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 167, height: 58),
                          styleMask: [.titled], backing: .buffered, defer: false)
    let host = NSHostingView(rootView: WidgetView().environmentObject(WidgetStore()))
    window.contentView = host
    window.orderFrontRegardless()
    defer { window.orderOut(nil) }
    try await Task.sleep(for: .milliseconds(250))
    let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: image)

    // Above and below the midpoint, each rounded end should enter the pill
    // just once. A detached vertical stroke creates an extra opaque run.
    let width = image.pixelsWide
    for y in [image.pixelsHigh / 3, image.pixelsHigh * 2 / 3] {
        for edge in [0, width - 1] {
            var runs = 0
            var inside = false
            for offset in 0..<(width / 6) {
                let color = try #require(image.colorAt(x: abs(edge - offset), y: y))
                let visible = color.alphaComponent > 0.02
                if visible && !inside { runs += 1 }
                inside = visible
            }
            #expect(runs == 1)
        }
    }
}
