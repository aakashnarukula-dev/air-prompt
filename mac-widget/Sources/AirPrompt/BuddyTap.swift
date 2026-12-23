import AppKit
import Combine

struct BuddyTap {
    enum Mood: CaseIterable {
        case delighted, surprised, irritated
        var duration: TimeInterval {
            switch self {
            case .delighted: return 0.85
            case .surprised: return 0.95
            case .irritated: return 1.6
            }
        }
    }

    private let streak: Int
    let time: TimeInterval

    var mood: Mood {
        switch streak {
        case 1: return .delighted
        case 2, 3: return .surprised
        default: return .irritated
        }
    }

    init(after previous: BuddyTap?, at time: TimeInterval) {
        self.time = time
        guard let previous else {
            streak = 1
            return
        }
        let gap = time - previous.time
        if previous.mood == .irritated && gap < previous.mood.duration {
            streak = previous.streak
        } else {
            streak = gap <= 0.5 ? previous.streak + 1 : 1
        }
    }
}

extension BuddyTap.Mood {
    // Little cartoon syllables. Each pitch glides between two notes, with
    // stronger harmonics and a fluttering pitch for the grumpy voice.
    var wav: Data {
        let rate = 24_000
        var samples = [Int16]()
        func squeak(_ start: Double, _ end: Double, _ length: Double, rasp: Double = 0) {
            let count = Int(Double(rate) * length)
            var phase = 0.0
            for i in 0..<count {
                let t = Double(i) / Double(rate)
                let x = Double(i) / Double(count - 1)
                let wobble = sin(2 * .pi * 26 * t)
                let pitch = start + (end - start) * x + 100 * sin(.pi * x) + rasp * 32 * wobble
                phase += 2 * .pi * pitch / Double(rate)
                let envelope = min(1, t / 0.009) * pow(1 - x*x, 2)
                let voice = sin(phase + 0.4 * sin(2 * phase)) + 0.28 * sin(2 * phase)
                let buzz = rasp * (0.38 * sin(3 * phase) + 0.16 * sin(5 * phase))
                samples.append(Int16(5_200 * envelope * (voice + buzz)).littleEndian)
            }
        }
        switch self {
        case .delighted:
            squeak(455, 1190, 0.18)
        case .surprised:
            squeak(890, 500, 0.085)
            squeak(690, 1540, 0.21)
        case .irritated:
            squeak(310, 155, 0.13, rasp: 1)
            squeak(250, 112, 0.33, rasp: 1)
        }
        return CueAudio.wav(samples, rate: rate)
    }
}

@MainActor
enum BuddySounds {
    static var enabled: Bool {
        get { !UserDefaults.standard.bool(forKey: "muteCharacterSounds") }
        set {
            UserDefaults.standard.set(!newValue, forKey: "muteCharacterSounds")
            if !newValue { stop() }
        }
    }

    // Lazily cache only the reactions actually used. Never stack tap sounds.
    private static var cache: [BuddyTap.Mood: NSSound] = [:]
    private static var current: NSSound?

    static func play(_ mood: BuddyTap.Mood) {
        guard enabled else { return }
        stop()
        if cache[mood] == nil { cache[mood] = NSSound(data: mood.wav) }
        current = cache[mood]
        current?.currentTime = 0
        current?.play()
    }

    static func stop() {
        current?.stop()
        current = nil
    }
}

@MainActor
final class BuddyReactions: ObservableObject {
    @Published private(set) var current: BuddyTap?
    private var cooldown: Task<Void, Never>?

    func tap(recording: Bool) {
        let next = BuddyTap(after: current, at: ProcessInfo.processInfo.systemUptime)
        current = next
        if !recording { BuddySounds.play(next.mood) }
        cooldown?.cancel()
        cooldown = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(next.mood.duration)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.current = nil
        }
    }

    func reset() {
        cooldown?.cancel()
        current = nil
        BuddySounds.stop()
    }
}
