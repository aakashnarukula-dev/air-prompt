import AppKit

/// Speech may finish with a partial result followed by a cancellation or a
/// silence error. Keep the most recent hypothesis per segment until committed.
struct Dictation {
    private var segments: [String] = []
    private var partial = ""

    mutating func update(_ text: String?) {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
        partial = text
    }

    mutating func commit() {
        guard !partial.isEmpty else { return }
        segments.append(partial)
        partial = ""
    }

    var text: String { (segments + [partial]).filter { !$0.isEmpty }.joined(separator: " ") }
}

enum PasteResult {
    case sent, permissionRequired, changed, failed
}

@MainActor
protocol TranscriptOutput: AnyObject {
    var revision: Int { get }
    func copy(_ text: String)
    func deliver(to app: NSRunningApplication?, revision: Int) async -> PasteResult
}
