import AppKit
import AVFoundation
import Testing
@testable import AirPrompt

@Test func microphoneBarsFollowSamplesAndReturnToSilence() throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1400))
    buffer.frameLength = 1400
    let samples = try #require(buffer.floatChannelData)[0]
    func measure(_ amplitude: Float) -> WaveformLevels {
        for i in 0..<1400 {
            samples[i] = amplitude * sin(Float(i) * .pi / 20)
        }
        return WaveformLevels(buffer)
    }
    #expect(measure(0) == .quiet)
    #expect(measure(0.002) == .quiet)
    let quietVoice = measure(0.02)
    let loudVoice = measure(0.12)
    #expect(quietVoice.bars[0] > 0)
    #expect(loudVoice.bars[0] > quietVoice.bars[0])
    #expect(measure(1).bars[0] == 1)
    for i in 0..<1200 { samples[i] = 0 }
    let burst = WaveformLevels(buffer)
    #expect(burst.bars[0] == 0 && burst.bars[6] > 0)
    #expect(measure(0) == .quiet)
}

@Test func partialSpeechSurvivesMissingFinalAndPauses() {
    var speech = Dictation()
    speech.update(" first")
    speech.update("first phrase")
    speech.commit()
    speech.update("second phrase")
    speech.update(nil)
    speech.update(" ")
    #expect(speech.text == "first phrase second phrase")
    speech.commit()
    speech.commit()
    #expect(speech.text == "first phrase second phrase")
}

@MainActor
private final class TestOutput: TranscriptOutput {
    var revision = 0
    var clipboard = ""
    var pasted = [String]()
    var result = PasteResult.sent
    func copy(_ text: String) {
        clipboard = text
        revision += 1
    }
    func deliver(to app: NSRunningApplication?, revision: Int) async -> PasteResult {
        guard revision == self.revision else { return .changed }
        if result == .sent { pasted.append(clipboard) }
        return result
    }
}

@MainActor
private func waitUntil(_ ready: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(2)
    while !ready() && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(ready())
}

@Test @MainActor func normalCleanupPastesOnlyTheCleanResult() async throws {
    let output = TestOutput()
    let store = WidgetStore(output: output) { _ in "Cleaned." }
    store.sendTranscript(text: "um cleaned")
    #expect(output.clipboard == "um cleaned")
    try await waitUntil { !output.pasted.isEmpty }
    #expect(output.pasted == ["Cleaned."])
    #expect(store.lastRawText == "um cleaned" && store.lastText == "Cleaned.")
    #expect(!store.isProcessing && !store.usedRawFallback)
}

@Test @MainActor func stalledCleanupPastesRawOnceEvenIfLateResultArrives() async throws {
    let output = TestOutput()
    let store = WidgetStore(output: output, cleanupLimit: .milliseconds(60)) { _ in
        // Simulate a blocked subprocess whose output arrives after cancellation.
        await withCheckedContinuation { c in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.35) { c.resume(returning: "Too late.") }
        }
    }
    store.sendTranscript(text: "original words")
    try await waitUntil { !output.pasted.isEmpty }
    #expect(output.pasted == ["original words"])
    #expect(!store.isProcessing && store.usedRawFallback && store.lastText.isEmpty)
    try await Task.sleep(for: .milliseconds(400))
    #expect(output.pasted == ["original words"])
    #expect(output.clipboard == "original words")
}

@Test @MainActor func cleanupFailurePreservesRawAndReportsMissingPermission() async throws {
    let output = TestOutput()
    let store = WidgetStore(output: output) { _ in throw ChatGPTCleaner.Failure.failed }
    store.sendTranscript(text: "raw")
    try await waitUntil { !output.pasted.isEmpty }
    #expect(output.pasted == ["raw"] && store.cleanupNotice == nil)
    output.result = .permissionRequired
    store.sendTranscript(text: "another")
    try await waitUntil { store.cleanupNotice != nil }
    #expect(output.pasted == ["raw"] && output.clipboard == "another")
    #expect(store.cleanupNotice?.contains("Accessibility") == true)
}

@Test @MainActor func userCopyAndManualRawPastePreemptCleanup() async throws {
    let output = TestOutput()
    let store = WidgetStore(output: output) { _ in
        try await Task.sleep(for: .milliseconds(60))
        return "Cleaned."
    }
    store.sendTranscript(text: "raw")
    output.copy("user copy")
    try await waitUntil { !store.isProcessing }
    #expect(output.pasted.isEmpty && output.clipboard == "user copy")
    #expect(store.lastText == "Cleaned.")
    store.sendTranscript(text: "next")
    store.pasteRaw()
    try await waitUntil { !output.pasted.isEmpty }
    #expect(output.pasted == ["next"] && !store.isProcessing)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["AIR_PROMPT_LIVE_TEST"] == "1"))
@MainActor func realDeadlinePastesBeforeSlowCleanupReturns() async throws {
    let output = TestOutput()
    let store = WidgetStore(output: output) { _ in
        try await Task.sleep(for: .seconds(31))
        return "Late result"
    }
    let started = ContinuousClock.now
    store.sendTranscript(text: "This was dictated")
    try await Task.sleep(for: .seconds(7))
    #expect(store.isProcessing && output.pasted.isEmpty)
    try await waitUntil { !output.pasted.isEmpty }
    #expect(started.duration(to: .now) < .seconds(9))
    #expect(output.pasted == ["This was dictated"])
    #expect(!store.isProcessing && store.usedRawFallback)
}
