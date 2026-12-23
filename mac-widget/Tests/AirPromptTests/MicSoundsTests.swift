import AppKit
import Testing
@testable import AirPrompt

@Test @MainActor func micCuesDecodeAndFadeToSilence() throws {
    for cue in MicCue.allCases {
        let data = cue.wav
        let sound = try #require(NSSound(data: data))
        let duration = cue == .start ? 0.17 : 0.32
        #expect(abs(sound.duration - duration) < 0.001)
        let samples = data.dropFirst(44).withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        #expect(samples.first == 0 && samples.last == 0)
        let peak = samples.map { abs(Int($0)) }.max() ?? 0
        #expect(peak > 3_000 && peak < 12_000)
    }
}

@Test @MainActor func eachMicTransitionPlaysOnce() {
    var cues = [MicCue]()
    let store = WidgetStore(playMicCue: { cues.append($0) })
    let initial = store.micSoundsEnabled
    defer { store.micSoundsEnabled = initial }
    store.micSoundsEnabled = true
    store.stopRecording()
    store.isRecording = false
    #expect(cues.isEmpty)
    store.isRecording = true
    store.isRecording = true
    #expect(cues == [.start])
    store.toggleRecording()
    store.isRecording = false
    store.isProcessing = true
    store.isProcessing = false
    #expect(cues == [.start, .stop])
    store.micSoundsEnabled = false
    store.isRecording = true
    store.isRecording = false
    #expect(cues == [.start, .stop])
}
