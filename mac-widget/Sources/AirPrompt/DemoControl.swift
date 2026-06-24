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
    static var stopScript: String { "\(root)/.airprompt/stop-demo.sh" }
    static var watchdogScript: String { "\(root)/.airprompt/watchdog.sh" }

    static func copy(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(text, forType: .string)
    }

    static func stopDemo() {
        run(script: stopScript)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            NSApplication.shared.terminate(nil)
        }
    }

    // Spawn watchdog detached so backend + tunnel come up automatically whenever
    // the widget app is launched standalone (e.g. from Finder). Stale tunnel
    // config from a prior run would otherwise cause the widget to render a QR
    // pointing at a dead URL until the watchdog publishes a fresh one.
    static func startDemoIfNeeded() {
        let runDir = "\(root)/.run"
        for name in ["demo-config.json", "public_url"] {
            try? FileManager.default.removeItem(atPath: "\(runDir)/\(name)")
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/bash")
        task.arguments = ["-c", "nohup \"\(watchdogScript)\" >/dev/null 2>&1 &"]
        task.currentDirectoryURL = URL(fileURLWithPath: root)
        try? task.run()
    }

    private static func run(script: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/bash")
        task.arguments = [script]
        task.currentDirectoryURL = URL(fileURLWithPath: root)
        try? task.run()
    }
}
