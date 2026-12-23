import Accelerate
import AVFoundation
import Combine

// Sample seven consecutive slices of the actual PCM buffer. Use fixed-size
// storage on the audio callback, and never retain the input samples.
struct WaveformLevels: Equatable, Sendable {
    private(set) var bars = SIMD8<Float>.zero
    static let quiet = WaveformLevels()

    init() {}

    init(_ buffer: AVAudioPCMBuffer) {
        let frames = Int(buffer.frameLength)
        guard frames >= 7, let channels = buffer.floatChannelData else { return }
        for i in 0..<7 {
            let start = i * frames / 7
            let length = (i + 1) * frames / 7 - start
            var rms: Float = 0
            for channel in 0..<Int(buffer.format.channelCount) {
                let data = buffer.format.isInterleaved ? channels[0] + channel : channels[channel]
                var value: Float = 0
                vDSP_rmsqv(data + start * buffer.stride, buffer.stride, &value, vDSP_Length(length))
                rms = max(rms, value)
            }
            // Gate room noise below -48 dBFS and compress loud peaks.
            if rms > 0.004 {
                bars[i] = min(1, (20 * log10f(rms) + 48) / 34)
            }
        }
    }
}

@MainActor
final class WaveformMeter: ObservableObject {
    @Published private(set) var levels = WaveformLevels.quiet

    func update(_ next: WaveformLevels) {
        if next != levels { levels = next }
    }
}
