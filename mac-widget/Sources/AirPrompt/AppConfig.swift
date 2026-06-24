import Foundation

struct AppConfig: Decodable {
    let mobileURL: String
    let backendURL: String

    static var backendBaseURL: String {
        if let loaded = AppConfigLoader.load()?.backendURL, !loaded.isEmpty {
            return loaded
        }
        if let env = ProcessInfo.processInfo.environment["AIR_PROMPT_BACKEND_URL"], !env.isEmpty {
            return env
        }
        return "http://localhost:8787"
    }
}

enum AppConfigLoader {
    // Stable per-machine override, independent of the repo. A second Mac running
    // the installed .app has no repo on disk, so the dev path below resolves to
    // nothing and the app falls back to localhost. Drop a config.json here to
    // point that Mac at the backend (e.g. http://Aakashs-MacBook-Air.local:8787)
    // with no rebuild. Checked before the repo path so it always wins when set.
    static var userConfigPath: String {
        "\(NSHomeDirectory())/Library/Application Support/Air Prompt/config.json"
    }

    // Dev path: widget bundle lives at <REPO>/.airprompt/Air Prompt Widget.app,
    // so two levels up from bundlePath is the repo root.
    static var path: String {
        let bundle = Bundle.main.bundlePath as NSString
        let airpromptDir = bundle.deletingLastPathComponent as NSString
        let repoRoot = airpromptDir.deletingLastPathComponent
        return "\(repoRoot)/.run/demo-config.json"
    }

    static func load() -> AppConfig? {
        for candidate in [userConfigPath, path] {
            if let data = try? Data(contentsOf: URL(fileURLWithPath: candidate)),
               let cfg = try? JSONDecoder().decode(AppConfig.self, from: data) {
                return cfg
            }
        }
        return nil
    }
}
