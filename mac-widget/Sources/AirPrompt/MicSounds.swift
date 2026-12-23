import AppKit

enum MicCue: CaseIterable {
    case start, stop

    // A quick rising pair and a downward glide with progressively wider gaps.
    // Render once, in memory, independently of the speech input engine.
    var wav: Data {
        let rate = 24_000
        let duration = self == .start ? 0.17 : 0.32
        var samples = [Int16]()
        let count = Int(duration * Double(rate))
        samples.reserveCapacity(count)

        func ping(_ time: Double, _ pitch: Double, _ length: Double) -> Double {
            guard time > 0, time < length else { return 0 }
            let x = time / length
            let attack = min(1, time / 0.006)
            let envelope = attack * pow(1 - x, 2)
            // Short glassy overtone, with a small pitch bend on the attack.
            let phase = 2 * Double.pi * pitch * time * (1 - 0.07 * (1 - x))
            return envelope * (sin(phase) + 0.19 * (1 - x) * sin(2.01 * phase))
        }

        for frame in 0..<count {
            let t = Double(frame) / Double(rate)
            let sample: Double
            switch self {
            case .start:
                sample = ping(t, 622, 0.105) + 0.83 * ping(t - 0.047, 988, 0.123)
            case .stop:
                let x = t / duration
                // The instantaneous pitch coasts from 830 Hz down to 311 Hz.
                let phase = 2 * Double.pi * t * (311 + 519 * (1 - x + x*x/3))
                let glide = min(1, t / 0.008) * pow(1 - x, 1.7) * sin(phase)
                sample = 0.55 * glide + 0.50 * ping(t, 988, 0.085)
                    + 0.44 * ping(t - 0.062, 622, 0.110) + 0.40 * ping(t - 0.165, 370, 0.155)
            }
            samples.append(Int16(sample * 6_000).littleEndian)
        }

        return CueAudio.wav(samples, rate: rate)
    }
}

@MainActor
final class MicSounds {
    private let start = NSSound(data: MicCue.start.wav)
    private let stop = NSSound(data: MicCue.stop.wav)

    func play(_ cue: MicCue) {
        let sound = cue == .start ? start : stop
        // A rapid second toggle should immediately replace the previous cue.
        if start?.isPlaying == true { start?.stop() }
        if stop?.isPlaying == true { stop?.stop() }
        sound?.currentTime = 0
        sound?.play()
    }
}

enum CueAudio {
    static func wav(_ samples: [Int16], rate: Int) -> Data {
        // PCM WAV, mono, 16-bit. No bundled files or disk I/O.
        var data = Data()
        func write<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let size = UInt32(samples.count * 2)
        data.append(contentsOf: "RIFF".utf8)
        write(36 + size)
        data.append(contentsOf: "WAVEfmt ".utf8)
        write(UInt32(16))
        write(UInt16(1))
        write(UInt16(1))
        write(UInt32(rate))
        write(UInt32(rate * 2))
        write(UInt16(2))
        write(UInt16(16))
        data.append(contentsOf: "data".utf8)
        write(size)
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}
