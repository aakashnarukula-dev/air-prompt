import Foundation
import os

/// One private stdio server per dictation. Start the handshake during recording
/// and send exactly one turn when Apple Speech has finished the transcript.
final class PreparedCleanup: @unchecked Sendable {
    private typealias Failure = ChatGPTCleaner.Failure
    private typealias Object = [String: Any]
    private let cleaner: ChatGPTCleaner
    private let queue = DispatchQueue(label: "com.airprompt.cleanup", qos: .userInitiated)
    private let child = Process()
    private let input = Pipe()
    private let output = Pipe()
    // Only accessed on queue. Process termination can also be requested from
    // the cancellation handler or deadline, to unblock a pending pipe read.
    private var buffer = Data()
    private var threadID: String?
    private var consumed = false
    private var closed = false
    private let cancelled = OSAllocatedUnfairLock(initialState: false)

    init(_ cleaner: ChatGPTCleaner = ChatGPTCleaner()) {
        self.cleaner = cleaner
        queue.async { [weak self] in
            guard let self else { return }
            do { self.threadID = try self.prepare() }
            catch { self.close() }
        }
    }

    deinit { close() }

    private func close() {
        guard !closed else { return }
        closed = true
        try? input.fileHandleForWriting.close()
        guard child.isRunning else { return }
        // Return the completed answer immediately, without waiting for CLI shutdown.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { [child] in
            Self.stop(child)
        }
    }

    private static func stop(_ child: Process) {
        guard child.isRunning else { return }
        child.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.75) {
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        }
    }

    private func deadline() -> DispatchWorkItem {
        let item = DispatchWorkItem { [child] in Self.stop(child) }
        DispatchQueue.global().asyncAfter(deadline: .now() + cleaner.timeout, execute: item)
        return item
    }

    func clean(_ text: String) async throws -> String {
        try Task.checkCancellation()
        let result: String? = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    defer { close() }
                    guard !cancelled.withLock({ $0 }) else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    guard !consumed else {
                        continuation.resume(throwing: Failure.failed)
                        return
                    }
                    consumed = true
                    guard let threadID, child.isRunning else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let timer = deadline()
                    defer { timer.cancel() }
                    do { continuation.resume(returning: try turn(text, thread: threadID)) }
                    catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { [child, cancelled] in
            cancelled.withLock { $0 = true }
            Self.stop(child)
        }
        try Task.checkCancellation()
        if let result { return result }
        // Older CLIs may not support the handshake. Only use exec before a
        // turn was attempted, so a dropped response never costs another turn.
        return try await cleaner.clean(text)
    }

    private func prepare() throws -> String {
        guard let executable = cleaner.executable else { throw Failure.unavailable }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        child.executableURL = executable
        child.currentDirectoryURL = dir
        child.environment = ChatGPTCleaner.environment
        let overrides = ["project_doc_max_bytes=0", "web_search=\"disabled\"", "notify=[]",
                         "developer_instructions=\"\"", "model_provider=\"openai\"",
                         "approval_policy=\"never\"", "sandbox_mode=\"read-only\""]
        child.arguments = ["app-server", "--stdio", "--forced-login-method", "chatgpt", "--log-dir", dir.path]
            + overrides.flatMap { ["-c", $0] }
            + (ChatGPTCleaner.disabled + ["memories"]).flatMap { ["--disable", $0] }
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        child.terminationHandler = { _ in try? FileManager.default.removeItem(at: dir) }
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do { try child.run() } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
        let timer = deadline()
        defer { timer.cancel() }
        _ = try request(1, "initialize", ["clientInfo": ["name": "air_prompt", "version": "2.0.4"]])
        try send(["method": "initialized", "params": Object()])
        let account = try request(2, "account/read", ["refreshToken": false])
        guard (account["account"] as? Object)?["type"] as? String == "chatgpt" else {
            throw Failure.loginRequired
        }
        // app-server loads local config. Disable configured MCP servers for
        // this ephemeral thread and reject custom API endpoints.
        let config = try request(3, "config/read", [:])
        guard let settings = config["config"] as? Object,
              settings["openai_base_url"] as? String == nil else { throw Failure.failed }
        let servers = (settings["mcp_servers"] as? Object ?? [:]).mapValues { _ in ["enabled": false] }
        let response = try request(4, "thread/start", [
            "model": ChatGPTCleaner.model, "modelProvider": "openai", "serviceTier": "default",
            "ephemeral": true, "sandbox": "read-only", "approvalPolicy": "never",
            "baseInstructions": ChatGPTCleaner.instructions, "cwd": dir.path,
            "config": ["mcp_servers": servers]
        ])
        guard response["model"] as? String == ChatGPTCleaner.model,
              response["approvalPolicy"] as? String == "never",
              response["modelProvider"] as? String == "openai",
              response["serviceTier"] as? String == "default",
              (response["sandbox"] as? Object)?["type"] as? String == "readOnly",
              let thread = response["thread"] as? Object, thread["ephemeral"] as? Bool == true,
              let id = thread["id"] as? String else { throw Failure.failed }
        return id
    }

    private func turn(_ text: String, thread: String) throws -> String {
        let encoded = String(decoding: try JSONEncoder().encode(text), as: UTF8.self)
        let schema = try JSONSerialization.jsonObject(with: Data(ChatGPTCleaner.schema.utf8))
        guard !cancelled.withLock({ $0 }) else { throw CancellationError() }
        let response = try request(5, "turn/start", [
            "threadId": thread, "effort": "low", "serviceTier": "default",
            "input": [["type": "text", "text": encoded]], "outputSchema": schema
        ])
        guard let id = (response["turn"] as? Object)?["id"] as? String else { throw Failure.failed }
        var answer: String?
        while true {
            let event = try read()
            guard let params = event["params"] as? Object, params["threadId"] as? String == thread else { continue }
            switch event["method"] as? String {
            case "item/completed":
                if params["turnId"] as? String == id, let item = params["item"] as? Object,
                   item["type"] as? String == "agentMessage", item["phase"] as? String != "commentary" {
                    answer = item["text"] as? String
                }
            case "turn/completed":
                guard let turn = params["turn"] as? Object, turn["id"] as? String == id,
                      turn["status"] as? String == "completed", let answer else { throw Failure.failed }
                return try ChatGPTCleaner.decode(Data(answer.utf8))
            case "model/rerouted": throw Failure.failed
            default: continue
            }
        }
    }

    private func request(_ id: Int, _ method: String, _ params: Object) throws -> Object {
        try send(["id": id, "method": method, "params": params])
        while true {
            let msg = try read()
            guard let reply = msg["id"] as? Int else { continue }
            guard reply == id, let result = msg["result"] as? Object else { throw Failure.failed }
            return result
        }
    }

    private func send(_ object: Object) throws {
        var message = try JSONSerialization.data(withJSONObject: object)
        message.append(10)
        try input.fileHandleForWriting.write(contentsOf: message)
    }

    private func read() throws -> Object {
        while buffer.firstIndex(of: 10) == nil {
            let chunk = output.fileHandleForReading.availableData
            guard !chunk.isEmpty, buffer.count + chunk.count <= 4_194_304 else { throw Failure.failed }
            buffer.append(chunk)
        }
        let end = buffer.firstIndex(of: 10)!
        let line = buffer[..<end]
        buffer.removeSubrange(...end)
        guard let msg = try JSONSerialization.jsonObject(with: line) as? Object,
              msg["error"] == nil, msg["id"] == nil || msg["method"] == nil else { throw Failure.failed }
        return msg
    }
}
