import AppKit
import Testing
@testable import AirPrompt

@Test func notchLeavesCameraClearAtFractionalInset() {
    let layout = NotchLayout(frame: CGRect(x: 0, y: 0, width: 1710, height: 1112), inset: 37.5,
        left: CGRect(x: 0, y: 1074.5, width: 751, height: 37.5),
        right: CGRect(x: 959, y: 1074.5, width: 751, height: 37.5))
    #expect(layout.frame.minX + layout.wing == 751)
    #expect(layout.frame.maxX - layout.wing == 959)
    #expect(layout.frame.maxY == 1112)
    #expect(layout.height == 38)
    #expect(layout.frame.minY == 1074)
}

@Test func externalDisplayUsesTwoAdjacentControlSlots() {
    let screen = CGRect(x: -122, y: 1112, width: 1920, height: 1080)
    for bar: CGFloat in [0, 1, 24, 30, 38] {
        let layout = NotchLayout(frame: screen, inset: 0, left: nil, right: nil, menuHeight: bar)
        #expect(layout.frame.midX == screen.midX)
        #expect(layout.frame.maxY == screen.maxY)
        #expect(layout.frame.width == 88)
        #expect(layout.gap == 0)
        #expect(layout.height == max(22, bar))
        #expect(layout.frame.minX == screen.midX - 44)
        #expect(layout.frame.maxX == screen.midX + 44)
    }
}

@Test @MainActor func notchTracksDisplaysAndRespectsHide() throws {
    _ = NSApplication.shared
    let screens = NSScreen.screens
    let first = try #require(screens.first)
    let controller = NotchController(store: WidgetStore())
    func visible() -> [NSWindow] {
        NSApp.windows.filter { $0.identifier?.rawValue == "airprompt-notch" && $0.isVisible }
    }
    controller.show()
    defer { controller.hide() }
    controller.show()
    #expect(visible().count == screens.count)
    for screen in screens {
        let panel = try #require(visible().first { $0.frame == NotchLayout(screen: screen).frame })
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(!panel.canBecomeKey && !panel.canBecomeMain && !panel.isKeyWindow)
        #expect(panel.level.rawValue > NSWindow.Level.statusBar.rawValue)
    }
    controller.updateDisplays([first])
    #expect(visible().count == 1)
    controller.updateDisplays([])
    #expect(visible().isEmpty)
    controller.updateDisplays(screens)
    #expect(visible().count == screens.count)
    controller.hide()
    controller.updateDisplays(screens)
    #expect(!controller.isVisible && visible().isEmpty)
    controller.show()
    #expect(visible().count == screens.count)
}
