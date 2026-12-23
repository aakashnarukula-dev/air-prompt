import AppKit
import SwiftUI
import ServiceManagement
import os

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    // Owned manually instead of via SwiftUI MenuBarExtra: SwiftUI does not
    // reliably tear down its NSStatusItem on quit, leaving a ghost icon in the
    // menu bar after the process is gone. We remove it ourselves on terminate.
    private var statusItem: NSStatusItem?

    private weak var store: WidgetStore?
    private var notch: NotchController?
    private var useNotch: Bool {
        get { UserDefaults.standard.bool(forKey: "useNotch") }
        set { UserDefaults.standard.set(newValue, forKey: "useNotch") }
    }

    func attach(_ store: WidgetStore) {
        guard self.store !== store else { return }
        self.store = store
        if useNotch {
            // Let SwiftUI finish ordering its initial scene before hiding it.
            DispatchQueue.main.async { [weak self] in self?.showNotch() }
        }
    }

    private func showNotch() {
        guard useNotch, let store else { return }
        DemoControl.mainWindow()?.orderOut(nil)
        if notch == nil { notch = NotchController(store: store) }
        notch?.show()
    }

    @objc private func toggleNotch() {
        useNotch.toggle()
        if useNotch {
            showNotch()
        } else {
            notch?.hide()
            notch = nil
            openApp()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if useNotch { showNotch(); return false }
        return true
    }

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        if let store {
            if let notice = store.cleanupNotice {
                menu.addItem(withTitle: notice, action: nil, keyEquivalent: "")
            }
            if let fallback = store.fallbackReason {
                menu.addItem(withTitle: fallback, action: nil, keyEquivalent: "")
            }
            let title = store.useChatGPT ? "Mac dictation · ChatGPT (GPT-6.2 Sol, low effort)" : "Mac dictation · Gemini backend"
            menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            let chat = menu.addItem(withTitle: "Use ChatGPT for Mac Dictation", action: #selector(toggleCleanup), keyEquivalent: "")
            chat.target = self
            chat.state = store.useChatGPT ? .on : .off
            let phone = menu.addItem(withTitle: "Connect Phone Backend", action: #selector(togglePhone), keyEquivalent: "")
            phone.target = self
            phone.state = store.phoneEnabled ? .on : .off
            if store.phoneEnabled || !store.useChatGPT {
                menu.addItem(withTitle: store.backendReady ? "Backend connected" : "Backend offline", action: nil, keyEquivalent: "")
            }
        }
        menu.addItem(.separator())
        let modeTitle = useNotch ? "Use Widget" : "Use Notch Mode"
        menu.addItem(withTitle: modeTitle, action: #selector(toggleNotch), keyEquivalent: "").target = self
        if let store {
            let sounds = menu.addItem(withTitle: "Microphone Sounds", action: #selector(toggleMicSounds), keyEquivalent: "")
            sounds.target = self
            sounds.state = store.micSoundsEnabled ? .on : .off
        }
        if useNotch {
            let character = menu.addItem(withTitle: "Character Sounds", action: #selector(toggleCharacterSounds), keyEquivalent: "")
            character.target = self
            character.state = BuddySounds.enabled ? .on : .off
            let visible = notch?.isVisible == true
            menu.addItem(withTitle: visible ? "Hide Notch" : "Show Notch",
                         action: visible ? #selector(hideNotch) : #selector(openApp), keyEquivalent: "").target = self
        } else {
            let visible = DemoControl.mainWindowIsOpen
            menu.addItem(withTitle: visible ? "Hide Widget" : "Show Widget",
                         action: visible ? #selector(hideWidget) : #selector(openApp), keyEquivalent: "").target = self
        }
        if !AccessibilityService.shared.isTrusted() {
            menu.addItem(withTitle: "Enable Auto-Paste…", action: #selector(requestPasteAccess), keyEquivalent: "").target = self
        }
        let login = menu.addItem(withTitle: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(withTitle: "Quit Air Prompt", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q").target = NSApp
        return menu
    }

    @objc private func requestPasteAccess() { AccessibilityService.shared.requestIfNeeded() }
    @objc private func toggleCharacterSounds() { BuddySounds.enabled.toggle() }
    @objc private func toggleMicSounds() { store?.micSoundsEnabled.toggle() }
    @objc private func toggleCleanup() { store?.useChatGPT.toggle() }
    @objc private func togglePhone() { store?.phoneEnabled.toggle() }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() }
            else { try service.register() }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    // Set by the SwiftUI scene so AppKit can reopen the (possibly closed) window.
    var openMainWindow: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // .accessory: widget shows windows + menu bar item but never steals
        // frontmost from the user's target app — required so Cmd+V (auto-paste)
        // lands in the field the user was using.
        NSApp.setActivationPolicy(.accessory)
        let trusted = AccessibilityService.shared.requestIfNeeded()
        setupStatusItem()
        Logger(subsystem: "com.airprompt.widget", category: "paste").notice("Auto-paste permission: \(trusted, privacy: .public)")
        // Only the configured repo launcher supports the optional phone demo.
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
        if useNotch { showNotch(); return }
        if let window = DemoControl.mainWindow() {
            window.orderFrontRegardless()
        } else {
            openMainWindow?()
        }
    }

    @objc private func hideNotch() {
        notch?.hide()
    }

    @objc private func hideWidget() {
        DemoControl.closeMainWindow()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        store?.cancelLocalCleanup()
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
    @StateObject private var store = WidgetStore(playMicCue: MicSounds().play)

    var body: some Scene {
        // Single-instance Window (NOT WindowGroup): WindowGroup lets each app
        // activation / URL open spawn another widget bar — pressing the launch
        // shortcut repeatedly stacked multiple bars. Window enforces exactly one.
        Window("Air Prompt", id: "main") {
            WidgetView()
                .environmentObject(store)
                .background(WindowOpenRegistrar(delegate: delegate))
                .onAppear {
                    delegate.attach(store)
                    store.bootstrap()
                }
                // airprompt://record — opened by a macOS Shortcut bound to a
                // global combo (e.g. ⌃⌥Space). Launches the app from a fully-quit
                // state (the OS routes the URL here) and starts the mic. The delay
                // lets a cold launch finish bootstrap/permission setup first.
                .onOpenURL { url in
                    guard url.scheme == "airprompt", url.host == "record" else { return }
                    if store.isRecording {
                        store.stopRecording()
                        return
                    }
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
