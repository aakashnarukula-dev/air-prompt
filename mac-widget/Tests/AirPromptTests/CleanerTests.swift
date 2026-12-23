import Foundation
import Testing
@testable import AirPrompt

private func fakeCLI(_ body: String) throws -> URL {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try ("#!/bin/sh\nset -eu\n" + body).write(to: path, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
    return path
}

@Test func subscriptionOnly() async throws {
    let cli = try fakeCLI("""
    if [ "$1" = login ]; then echo "Logged in using an API key" >&2; exit 0; fi
    echo '{"text":"Unexpected paid request"}'
    """)
    defer { try? FileManager.default.removeItem(at: cli) }
    await #expect(throws: ChatGPTCleaner.Failure.loginRequired) {
        try await ChatGPTCleaner(executable: cli).clean("Sample dictation")
    }
    await #expect(throws: ChatGPTCleaner.Failure.unavailable) {
        try await ChatGPTCleaner(executable: nil).clean("Sample dictation")
    }
}

@Test func isolatesTranscriptAndRequiresStructuredOutput() async throws {
    let cli = try fakeCLI("""
    if [ "$1" = login ]; then echo "Logged in using ChatGPT" >&2; exit 0; fi
    [ "$1" = exec ] && [ -z "${OPENAI_API_KEY:-}${CODEX_API_KEY:-}" ] || exit 1
    case "$*" in *"private phrase"*) exit 2;; esac
    case "$*" in *"--ephemeral"*"--sandbox read-only"*"--model gpt-6.2-sol --effort low"*) ;; *) exit 3;; esac
    input="$(cat)"
    if [ "$input" = '"private phrase"' ]; then
      echo '{"text":"Private phrase."}'
    else
      echo 'an unstructured response'
    fi
    """)
    defer { try? FileManager.default.removeItem(at: cli) }
    let cleaner = ChatGPTCleaner(executable: cli)
    let result = try await cleaner.clean("private phrase")
    #expect(result == "Private phrase.")
    await #expect(throws: ChatGPTCleaner.Failure.invalidResponse) {
        try await cleaner.clean("test")
    }
}

@Test func cleanupDeadline() async throws {
    let cli = try fakeCLI("""
    if [ "$1" = login ]; then echo "Logged in using ChatGPT" >&2; exit 0; fi
    cat >/dev/null
    trap '' TERM
    exec sleep 10
    """)
    defer { try? FileManager.default.removeItem(at: cli) }
    await #expect(throws: ChatGPTCleaner.Failure.timeout) {
        try await ChatGPTCleaner(executable: cli, timeout: 0.2).clean("test")
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["AIR_PROMPT_LIVE_TEST"] == "1"))
func liveSubscriptionCleanup() async throws {
    let result = try await ChatGPTCleaner().clean("um can you check the get hub pull request and run the type script tests please")
    #expect(result.contains("GitHub"))
    #expect(result.contains("TypeScript"))
    #expect(result.contains("?"))
}
