import AVFoundation
import CoreAudio
import Foundation

// Watches the default audio input continuously and fires onPress / onRelease
// when the audio signal crosses a noise-floor threshold. This is how we detect
// the user toggling a hardware-mute switch on a generic USB mic — the button
// physically interrupts the analog signal, so the only observable change is
// "audio appears" vs "audio is flat zero".
final class MicButtonMonitor {
    private let engine = AVAudioEngine()
    private let onPress: () -> Void
    private let onRelease: () -> Void

    // Matches `speechThreshold` in WidgetStore.beginRecognition. Ambient room
    // tone on a live mic usually runs ~0.001–0.003; a physically muted mic
    // sits at ~0. Spoken voice is well above 0.006.
    private let threshold: Float = 0.006

    // Press fires fast so the recording starts before the user finishes their
    // first syllable. Release waits longer so mid-sentence pauses don't end
    // the recording.
    private let pressHangover: TimeInterval = 0.15
    private let releaseHangover: TimeInterval = 1.5

    private var isActive = false
    private var aboveSince: Date?
    private var belowSince: Date?
    private var isRunning = false

    init(onPress: @escaping () -> Void, onRelease: @escaping () -> Void) {
        self.onPress = onPress
        self.onRelease = onRelease
    }

    func start() {
        if isRunning { return }
        // This monitor's signal-RMS button detection only ever acts on USB mics
        // (see the defaultInputIsUSB() gate in process()). On Bluetooth or
        // built-in inputs it fires nothing — but its persistent capture engine
        // still grabs the device. On a Bluetooth headset that pins it in A2DP
        // (output-only, 44100 Hz), so the recording engine's next start binds to
        // a stream with no mic and gets zero buffers — the "mic works only once
        // per launch" bug. Only run the engine when the input is actually USB.
        guard Self.defaultInputIsUSB() else {
            Self.log("start skipped: default input not USB (\(Self.defaultInputDeviceName() ?? "unknown")) — nothing to watch, engine would contend for the device")
            return
        }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            Self.log("invalid input format sampleRate=\(format.sampleRate) channels=\(format.channelCount)")
            return
        }
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.process(buffer: buffer)
        }
        engine.prepare()
        do {
            try engine.start()
            isRunning = true
            Self.log("started, format=\(format), default_input=\(Self.defaultInputDeviceName() ?? "unknown")")
        } catch {
            Self.log("start failed: \(error.localizedDescription)")
            input.removeTap(onBus: 0)
        }
    }

    func stop() {
        if !isRunning { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
        aboveSince = nil
        belowSince = nil
        isActive = false
        Self.log("stopped")
    }

    private func process(buffer: AVAudioPCMBuffer) {
        guard let channelData = buffer.floatChannelData?[0] else { return }
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return }
        // AC RMS: subtract the DC mean before computing RMS. Many cheap USB ADCs
        // report a constant offset even when the analog input is muted — using
        // raw RMS would treat that offset as "audio". Variance around the mean
        // is what actually represents signal activity.
        var sumX: Float = 0
        for i in 0..<frames { sumX += channelData[i] }
        let mean = sumX / Float(frames)
        var sumSq: Float = 0
        for i in 0..<frames {
            let d = channelData[i] - mean
            sumSq += d * d
        }
        let rms = sqrt(sumSq / Float(frames))
        let now = Date()
        if rms > threshold {
            belowSince = nil
            if aboveSince == nil { aboveSince = now }
            if !isActive, let since = aboveSince, now.timeIntervalSince(since) >= pressHangover {
                isActive = true
                // Gate firing on transport type. When the user's USB mic
                // physically disconnects (e.g. via a hard-disconnect button —
                // see MicDeviceMonitor), the default input falls back to the
                // built-in mic, which has noise well above our threshold. Without
                // this gate, every USB disconnect would fire a spurious press.
                if !Self.defaultInputIsUSB() {
                    Self.log("press suppressed: default input is not USB (rms=\(String(format: "%.4f", rms)))")
                } else {
                    Self.log("press (rms=\(String(format: "%.4f", rms)))")
                    DispatchQueue.main.async { [weak self] in self?.onPress() }
                }
            }
        } else {
            aboveSince = nil
            if belowSince == nil { belowSince = now }
            if isActive, let since = belowSince, now.timeIntervalSince(since) >= releaseHangover {
                isActive = false
                if !Self.defaultInputIsUSB() {
                    Self.log("release suppressed: default input is not USB (rms=\(String(format: "%.4f", rms)))")
                } else {
                    Self.log("release (rms=\(String(format: "%.4f", rms)))")
                    DispatchQueue.main.async { [weak self] in self?.onRelease() }
                }
            }
        }
    }

    private static func defaultInputIsUSB() -> Bool {
        guard let deviceID = defaultInputDeviceID() else { return false }
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &transport) == noErr else { return false }
        return transport == kAudioDeviceTransportTypeUSB
    }

    private static func defaultInputDeviceID() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID) == noErr else { return nil }
        return deviceID == 0 ? nil : deviceID
    }

    private static func defaultInputDeviceName() -> String? {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID) == noErr else { return nil }
        var nameSize = UInt32(0)
        addr.mSelector = kAudioObjectPropertyName
        addr.mScope = kAudioObjectPropertyScopeGlobal
        guard AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &nameSize) == noErr else { return nil }
        var name: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &nameSize, &name) == noErr else { return nil }
        return name?.takeRetainedValue() as String?
    }

    private static func log(_ msg: String) {
        let line = "\(Date()) MicButtonMonitor: \(msg)\n"
        guard let data = line.data(using: .utf8) else { return }
        let url = URL(fileURLWithPath: "/tmp/airprompt.log")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
}
