import AppKit
import Testing
@testable import AirPrompt

@Test func notchLeavesCameraClearAtFractionalInset() {
    let layout = NotchLayout(frame: CGRect(x: 0, y: 0, width: 1710, height: 1112), inset: 37.5,
        left: CGRect(x: 0, y: 1074.5, width: 751, height: 37.5),
        right: CGRect(x: 959, y: 1074.5, width: 751, height: 37.5))
    #expect(layout.frame.minX + NotchLayout.wing == 751)
    #expect(layout.frame.maxX - NotchLayout.wing == 959)
    #expect(layout.frame.maxY == 1112)
    #expect(layout.height == 38)
    #expect(layout.frame.minY == 1074)
}

@Test func notchlessDisplayHasCompactCenteredStrip() {
    let screen = CGRect(x: -1440, y: 80, width: 1440, height: 800)
    let layout = NotchLayout(frame: screen, inset: 0, left: nil, right: nil)
    #expect(layout.frame.midX == screen.midX)
    #expect(layout.frame.maxY == screen.maxY)
    #expect(layout.frame.width == 2 * NotchLayout.wing)
    #expect(layout.gap == 0)
    #expect(layout.frame.height == layout.height)
}

@Test @MainActor func notchStaysNonactivatingAcrossHideAndShow() throws {
    _ = NSApplication.shared
    let screen = try #require(NotchController.screen)
    let controller = NotchController(store: WidgetStore())
    controller.show()
    defer { controller.hide() }
    let panel = try #require(NSApp.windows.first { $0.identifier?.rawValue == "airprompt-notch" })
    #expect(panel.styleMask.contains(.nonactivatingPanel))
    #expect(!panel.canBecomeKey && !panel.canBecomeMain)
    #expect(panel.level.rawValue > NSWindow.Level.statusBar.rawValue)
    #expect(panel.frame == NotchLayout(screen: screen).frame)
    controller.hide()
    #expect(!controller.isVisible)
    controller.show()
    #expect(panel.isVisible)
    #expect(!panel.isKeyWindow)
}
