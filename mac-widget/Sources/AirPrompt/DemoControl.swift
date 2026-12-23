import AppKit
import Foundation

enum DemoControl {
    // Widget bundle lives at <REPO>/.airprompt/Air Prompt Widget.app — derive
    // repo root from bundlePath so the same binary works on any machine.
    static var root: String {
        let bundle = Bundle.main.bundlePath as NSString
        let airpromptDir = bundle.deletingLastPathComponent as NSString
        return airpromptDir.deletingLastPathComponent
    }
    static var watchdogScript: String { "\(root)/.airprompt/watchdog.sh" }

    // The floating pill is SwiftUI's Window(id: "main"). SwiftUI namespaces the
    // runtime identifier (e.g. "main-AppWindow-1"), so match on a contained
    // "main" and exclude the status-bar item's own window.
    static func mainWindow() -> NSWindow? {
        NSApp.windows.first { win in
            guard let id = win.identifier?.rawValue else { return false }
            return id.contains("main")
        }
    }

    static var mainWindowIsOpen: Bool {
        mainWindow()?.isVisible == true
    }

    // Hide the pill without quitting: applicationShouldTerminateAfterLastWindow-
    // Closed returns false, so ordering it out leaves the process (and menu-bar
    // icon) alive. Reopened later via the "Open App" menu item.
    static func closeMainWindow() {
        DispatchQueue.main.async {
            mainWindow()?.orderOut(nil)
        }
    }

    // A standalone client (including /Applications) must never start or
    // modify a demo. Only the repo launcher has a configured watchdog.
    static func startDemoIfNeeded() {
        guard Bundle.main.bundleURL.deletingLastPathComponent().lastPathComponent == ".airprompt",
              FileManager.default.isExecutableFile(atPath: watchdogScript),
              FileManager.default.fileExists(atPath: "\(root)/backend/.env") else { return }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/nohup")
        task.arguments = [watchdogScript]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        task.currentDirectoryURL = URL(fileURLWithPath: root)
        try? task.run()
    }
}
