import AppKit

/// Speech may finish with a partial result followed by a cancellation or a
/// silence error. Keep the most recent hypothesis per segment until committed.
struct Dictation {
    private var segments: [String] = []
    private var partial = ""

    /// A repeated partial or a final punctuation pass is not new speech.
    @discardableResult
    mutating func update(_ text: String?) -> Bool {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty, text != partial else { return false }
        let previous = partial
        partial = text
        return text.trimmingCharacters(in: .punctuationCharacters)
            .caseInsensitiveCompare(previous.trimmingCharacters(in: .punctuationCharacters)) != .orderedSame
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
