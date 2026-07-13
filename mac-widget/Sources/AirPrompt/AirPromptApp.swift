import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Owned manually instead of via SwiftUI MenuBarExtra: SwiftUI does not
    // reliably tear down its NSStatusItem on quit, leaving a ghost icon in the
    // menu bar after the process is gone. We remove it ourselves on terminate.
    private var statusItem: NSStatusItem?

    // Right-click menu (left-click opens the app directly instead). Rebuilt on
    // every right-click so it reflects the CURRENT pill-window state. The two
    // items are mutually exclusive: when the pill is open show only "Quit" (it
    // closes the pill); when it's closed show only "Open App" (nothing to close,
    // so "Quit" would be a no-op).
    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        if DemoControl.mainWindowIsOpen {
            menu.addItem(NSMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: "q"))
        } else {
            menu.addItem(NSMenuItem(title: "Open App", action: #selector(openApp), keyEquivalent: ""))
        }
        return menu
    }

    // Set by the SwiftUI scene so AppKit can reopen the (possibly closed) window.
    var openMainWindow: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // .accessory: widget shows windows + menu bar item but never steals
        // frontmost from the user's target app — required so Cmd+V (auto-paste)
        // lands in the field the user was using.
        NSApp.setActivationPolicy(.accessory)
        setupStatusItem()
        // Make standalone launch (e.g. Finder double-click) actually work: kick off
        // watchdog so backend + ngrok tunnel come up and write demo-config.json.
        DemoControl.startDemoIfNeeded()
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Air Prompt")
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
    }

    // Left-click opens the app directly; right-click pops the context menu.
    @objc private func statusItemClicked() {
        guard let item = statusItem else { return }
        if NSApp.currentEvent?.type == .rightMouseUp {
            // Attach the menu only for this click, then clear it so the next
            // left-click fires the action again instead of opening the menu.
            item.menu = makeContextMenu()
            item.button?.performClick(nil)
            item.menu = nil
        } else {
            openApp()
        }
    }

    @objc private func openApp() {
        NSApp.activate(ignoringOtherApps: true)
        openMainWindow?()
    }

    // "Quit" no longer terminates the process — it just closes the pill window
    // (like the ✕ button) so the app stays resident and the menu-bar icon remains.
    @objc private func quit() {
        DemoControl.closeMainWindow()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Guarantees the menu bar icon disappears the instant the app quits.
        if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@main
struct AirPromptApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = WidgetStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        // Single-instance Window (NOT WindowGroup): WindowGroup lets each app
        // activation / URL open spawn another widget bar — pressing the launch
        // shortcut repeatedly stacked multiple bars. Window enforces exactly one.
        Window("Air Prompt", id: "main") {
            WidgetView()
                .environmentObject(store)
                .background(WindowOpenRegistrar(delegate: delegate))
                .onAppear { store.bootstrap() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        store.presentPairingIfIdle()
                    }
                }
                // airprompt://record — opened by a macOS Shortcut bound to a
                // global combo (e.g. ⌃⌥Space). Launches the app from a fully-quit
                // state (the OS routes the URL here) and starts the mic. The delay
                // lets a cold launch finish bootstrap/permission setup first.
                .onOpenURL { url in
                    guard url.scheme == "airprompt", url.host == "record" else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        store.toggleRecording()
                    }
                }
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 280, height: 360)
    }
}

// Captures SwiftUI's openWindow action into the AppDelegate so a menu-bar
// click can reopen the main window even after it has been closed. The action
// stays valid once captured — it routes through the scene graph, not this view.
private struct WindowOpenRegistrar: View {
    let delegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear { delegate.openMainWindow = { openWindow(id: "main") } }
    }
}
