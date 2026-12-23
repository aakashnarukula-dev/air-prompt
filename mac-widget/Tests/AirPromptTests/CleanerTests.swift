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

// Minimal stdio fixture. A failed turn must never be resubmitted through exec.
private func preparedCLI(_ final: String) throws -> URL {
    try fakeCLI(#"""
    if [ "$1" = login ]; then echo 'Logged in using ChatGPT' >&2; exit 0; fi
    if [ "$1" = exec ]; then echo '{"text":"Incorrect retry"}'; exit 0; fi
    [ "$1" = app-server ] || exit 1
    case "$*" in *"private phrase"*) exit 2;; esac
    IFS= read -r init
    echo '{"id":1,"result":{}}'
    IFS= read -r initialized
    IFS= read -r account
    echo '{"id":2,"result":{"account":{"type":"chatgpt"}}}'
    IFS= read -r config
    echo '{"id":3,"result":{"config":{"mcp_servers":{"demo":{}}}}}'
    IFS= read -r thread
    for arg in '"enabled":false' '"ephemeral":true' '"read-only"' '"gpt-6.2-sol"' '"serviceTier":"default"'; do
        case "$thread" in *"$arg"*) ;; *) exit 3;; esac
    done
    echo '{"id":4,"result":{"thread":{"id":"t","ephemeral":true},"model":"gpt-6.2-sol","serviceTier":"default","approvalPolicy":"never","modelProvider":"openai","sandbox":{"type":"readOnly"}}}'
    IFS= read -r turn
    for arg in '"effort":"low"' 'private phrase' 'outputSchema'; do
        case "$turn" in *"$arg"*) ;; *) exit 4;; esac
    done
    echo '{"id":5,"result":{"turn":{"id":"a"}}}'
    echo '{"method":"item/completed","params":{"threadId":"other","turnId":"a","item":{"type":"agentMessage","text":"wrong thread"}}}'
    """# + "\n" + final)
}

@Test func preparedCleanupUsesOneCompletedTurn() async throws {
    let cli = try preparedCLI(#"""
    printf '%s\n' '{"method":"item/completed","params":{"threadId":"t","turnId":"a","item":{"type":"agentMessage","text":"{\"text\":\"Cleaned.\"}"}}}'
    echo '{"method":"turn/completed","params":{"threadId":"t","turn":{"id":"a","status":"completed"}}}'
    """#)
    defer { try? FileManager.default.removeItem(at: cli) }
    let session = PreparedCleanup(ChatGPTCleaner(executable: cli))
    let answer = try await session.clean("private phrase")
    #expect(answer == "Cleaned.")
    await #expect(throws: ChatGPTCleaner.Failure.failed) { try await session.clean("duplicate") }
}

@Test func lostTurnDoesNotResubmit() async throws {
    let cli = try preparedCLI("exit 1")
    defer { try? FileManager.default.removeItem(at: cli) }
    await #expect(throws: ChatGPTCleaner.Failure.failed) {
        try await PreparedCleanup(ChatGPTCleaner(executable: cli)).clean("private phrase")
    }
}

@Test func unsupportedHandshakeUsesPreviousCleaner() async throws {
    let cli = try fakeCLI(#"""
    case "$1" in
       app-server) exit 1;;
       login) echo 'Logged in using ChatGPT' >&2;;
       exec) cat >/dev/null; echo '{"text":"Compatible."}';;
    esac
    """#)
    defer { try? FileManager.default.removeItem(at: cli) }
    let answer = try await PreparedCleanup(ChatGPTCleaner(executable: cli)).clean("test")
    #expect(answer == "Compatible.")
}

@Test func cancelledPreparedTurnStops() async throws {
    let cli = try preparedCLI("exec sleep 10")
    defer { try? FileManager.default.removeItem(at: cli) }
    let session = PreparedCleanup(ChatGPTCleaner(executable: cli))
    let started = ContinuousClock.now
    let task = Task { try await session.clean("private phrase") }
    try await Task.sleep(for: .milliseconds(300))
    task.cancel()
    if case .success = await task.result { Issue.record("Unexpected answer after cancellation") }
    #expect(started.duration(to: .now) < .seconds(3))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["AIR_PROMPT_LIVE_TEST"] == "1"))
func livePreparedCleanup() async throws {
    let session = PreparedCleanup()
    try await Task.sleep(for: .seconds(4)) // Simulated recording time, no audio sent.
    let start = ContinuousClock.now
    let answer = try await session.clean("um move the meeting to Thursday no sorry Friday at three")
    print("Prepared Sol cleanup duration", start.duration(to: .now))
    #expect(answer.contains("Friday") && !answer.contains("Thursday"))
    #expect(answer.localizedCaseInsensitiveContains("three") || answer.contains("3"))
}
