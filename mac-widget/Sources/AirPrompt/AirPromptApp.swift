import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Owned manually instead of via SwiftUI MenuBarExtra: SwiftUI does not
    // reliably tear down its NSStatusItem on quit, leaving a ghost icon in the
    // menu bar after the process is gone. We remove it ourselves on terminate.
    private var statusItem: NSStatusItem?

    // Radio items for the speech-engine picker; kept so their checkmarks can be
    // refreshed after a selection.
    private var engineItems: [NSMenuItem] = []

    // Right-click menu (left-click opens the app directly instead).
    private lazy var contextMenu: NSMenu = {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Open App", action: #selector(openApp), keyEquivalent: ""))
        menu.addItem(.separator())

        let header = NSMenuItem(title: "Speech Engine", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        let deepgram = NSMenuItem(title: "Deepgram (Cloud)", action: #selector(selectEngine(_:)), keyEquivalent: "")
        deepgram.representedObject = "deepgram"
        let onDevice = NSMenuItem(title: "On-Device (Mac)", action: #selector(selectEngine(_:)), keyEquivalent: "")
        onDevice.representedObject = "mac"
        menu.addItem(deepgram)
        menu.addItem(onDevice)
        engineItems = [deepgram, onDevice]
        refreshEngineChecks()

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: "q"))
        return menu
    }()

    // Single source of truth for the engine setting; WidgetStore reads the same
    // key at the start of each recording. Default deepgram.
    private func currentEngine() -> String {
        UserDefaults.standard.string(forKey: "sttEngine") ?? "deepgram"
    }

    private func refreshEngineChecks() {
        let cur = currentEngine()
        for item in engineItems {
            item.state = (item.representedObject as? String == cur) ? .on : .off
        }
    }

    @objc private func selectEngine(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String else { return }
        UserDefaults.standard.set(value, forKey: "sttEngine")
        refreshEngineChecks()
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
            item.menu = contextMenu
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

    @objc private func quit() {
        NSApp.terminate(nil)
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
