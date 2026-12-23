import Speech
import os

// Core Audio calls the tap off the main actor. Take a short snapshot so a
// recognition restart can swap requests without racing buffer delivery.
final class AudioTap: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (request: SFSpeechAudioBufferRecognitionRequest?.none, count: 0))

    var count: Int { state.withLock { $0.count } }

    func start(_ request: SFSpeechAudioBufferRecognitionRequest) {
        state.withLock { $0 = (request, 0) }
    }

    func replace(_ request: SFSpeechAudioBufferRecognitionRequest) {
        state.withLock { $0.request = request }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        let request = state.withLock {
            $0.count += 1
            return $0.request
        }
        request?.append(buffer)
    }

    func finish() {
        let request = state.withLock {
            defer { $0.request = nil }
            return $0.request
        }
        request?.endAudio()
    }
}
