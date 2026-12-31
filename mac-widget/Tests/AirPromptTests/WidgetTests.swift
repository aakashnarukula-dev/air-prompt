import SwiftUI
import AppKit
import Testing
@testable import AirPrompt

@Test func positionSurvivesRelaunchAndScreenChanges() {
    let visible = CGRect(x: -1440, y: 80, width: 1440, height: 800)
    let size = CGSize(width: 189, height: 58)
    let screen = CGRect(x: -1440, y: 0, width: 1440, height: 900)
    func origin(_ saved: CGPoint?) -> CGPoint {
        WidgetPlacement.origin(size: size, visible: visible, saved: saved, screen: screen, dock: nil)
    }
    #expect(origin(nil) == CGPoint(x: -201, y: 92))
    let saved = CGPoint(x: -700, y: 173)
    #expect(origin(saved) == saved)
    #expect(origin(CGPoint(x: -1600, y: 920)) == CGPoint(x: -1440, y: 822))
    #expect(origin(.zero) == CGPoint(x: -189, y: 80))
}

@Test func widgetFitsBesideBottomDock() {
    let screen = CGRect(x: 0, y: 0, width: 1710, height: 1112)
    let visible = CGRect(x: 0, y: 80, width: 1710, height: 994)
    let dock = CGRect(x: 336, y: 10, width: 1038, height: 74)
    let size = CGSize(width: 136, height: 58)
    func place(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        WidgetPlacement.origin(size: size, visible: visible, saved: CGPoint(x: x, y: y),
                               screen: screen, dock: dock)
    }
    #expect(place(1527, 10) == CGPoint(x: 1527, y: 10))
    #expect(place(85, 10) == CGPoint(x: 85, y: 10))
    #expect(place(1600, -20) == CGPoint(x: 1574, y: 0))
    #expect(place(201, 10).y == 80)
    #expect(place(1373, 10).y == 80)
    #expect(place(850, 10).y == 80)
    #expect(place(1527, 1100).y == 1016)
    #expect(WidgetPlacement.origin(size: size, visible: visible, saved: nil,
                                   screen: screen, dock: dock) == CGPoint(x: 1562, y: 92))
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
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 135, height: 58),
                          styleMask: [.titled], backing: .buffered, defer: false)
    let host = NSHostingView(rootView: WidgetView().environmentObject(WidgetStore()))
    window.contentView = host
    window.orderFrontRegardless()
    defer { window.orderOut(nil) }
    try await Task.sleep(for: .milliseconds(250))
    #expect(window.level == .floating)
    #expect(window.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]))
    let drag = try #require(host.gestureRecognizers.compactMap { $0 as? WidgetDrag }.first)
    #expect(abs(window.frame.width - 135.2) < 1)
    // AppKit may center on another display than the one restored at launch.
    let target = try #require(NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? window.screen)
    window.setFrameOrigin(CGPoint(x: target.visibleFrame.midX - window.frame.width / 2,
                                  y: target.visibleFrame.midY - window.frame.height / 2))
    let screen = try #require(window.screen)
    #expect(screen == target)
    let from = window.frame.origin
    func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) throws {
        let event = try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1,
            clickCount: 1, pressure: 1))
        window.sendEvent(event)
    }

    // Both margins, all three buttons (including disabled clipboards) and a gap.
    for x: CGFloat in [17, 36, 54, 71, 87, 102, 120] {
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
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 135, height: 58),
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
