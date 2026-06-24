import CoreAudio
import Foundation

// Detects USB input devices appearing or disappearing from the system. Use
// case: a mic whose physical button is a hardware USB disconnect (not a mute
// switch) — when the button is off the device vanishes from the audio HAL,
// when on it reappears. The initial snapshot at start is treated as "no
// trigger"; only subsequent add/remove events fire onPress / onRelease.
final class MicDeviceMonitor {
    private let onPress: () -> Void
    private let onRelease: () -> Void
    private let onUSBDetected: () -> Void
    private var knownUSBInputs: Set<AudioDeviceID> = []
    private var isRunning = false
    private var didNotifyUSBDetected = false

    var hasUSBDevices: Bool { !knownUSBInputs.isEmpty }

    init(
        onPress: @escaping () -> Void,
        onRelease: @escaping () -> Void,
        onUSBDetected: @escaping () -> Void = {}
    ) {
        self.onPress = onPress
        self.onRelease = onRelease
        self.onUSBDetected = onUSBDetected
    }

    deinit { stop() }

    func start() {
        if isRunning { return }
        knownUSBInputs = Self.currentUSBInputDevices()
        let names = knownUSBInputs.compactMap { Self.deviceName($0) }.joined(separator: ", ")
        Self.log("started, initial snapshot: [\(names)] (\(knownUSBInputs.count) devices)")
        if !knownUSBInputs.isEmpty && !didNotifyUSBDetected {
            didNotifyUSBDetected = true
            onUSBDetected()
        }
        var addr = Self.devicesAddr
        let status = AudioObjectAddPropertyListener(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            Self.listenerProc,
            Unmanaged.passUnretained(self).toOpaque()
        )
        if status == noErr {
            isRunning = true
        } else {
            Self.log("AddPropertyListener failed: \(status)")
        }
    }

    func stop() {
        if !isRunning { return }
        var addr = Self.devicesAddr
        AudioObjectRemovePropertyListener(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            Self.listenerProc,
            Unmanaged.passUnretained(self).toOpaque()
        )
        isRunning = false
        Self.log("stopped")
    }

    private static let devicesAddr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )

    private static let listenerProc: AudioObjectPropertyListenerProc = { _, _, _, ctx in
        guard let ctx = ctx else { return 0 }
        let monitor = Unmanaged<MicDeviceMonitor>.fromOpaque(ctx).takeUnretainedValue()
        DispatchQueue.main.async { monitor.handleDeviceChange() }
        return 0
    }

    private func handleDeviceChange() {
        let current = Self.currentUSBInputDevices()
        let added = current.subtracting(knownUSBInputs)
        let removed = knownUSBInputs.subtracting(current)
        knownUSBInputs = current
        if !added.isEmpty {
            let names = added.compactMap { Self.deviceName($0) }.joined(separator: ", ")
            Self.log("press: added [\(names)]")
            if !didNotifyUSBDetected {
                didNotifyUSBDetected = true
                onUSBDetected()
            }
            onPress()
        }
        if !removed.isEmpty {
            // Names aren't queryable after the device is gone — log IDs only.
            let ids = removed.map { String($0) }.joined(separator: ", ")
            Self.log("release: removed [\(ids)]")
            onRelease()
        }
    }

    private static func currentUSBInputDevices() -> Set<AudioDeviceID> {
        var size: UInt32 = 0
        var addr = devicesAddr
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &devices) == noErr else { return [] }
        return Set(devices.filter { isUSBInputDevice($0) })
    }

    private static func isUSBInputDevice(_ id: AudioDeviceID) -> Bool {
        guard hasInputChannels(id) else { return false }
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &transport) == noErr else { return false }
        return transport == kAudioDeviceTransportTypeUSB
    }

    private static func hasInputChannels(_ id: AudioDeviceID) -> Bool {
        var size: UInt32 = 0
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return false }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, raw) == noErr else { return false }
        let listPtr = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        var totalChannels: UInt32 = 0
        for buf in listPtr { totalChannels += buf.mNumberChannels }
        return totalChannels > 0
    }

    private static func deviceName(_ id: AudioDeviceID) -> String? {
        var size = UInt32(0)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr else { return nil }
        var name: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &name) == noErr else { return nil }
        return name?.takeRetainedValue() as String?
    }

    private static func log(_ msg: String) {
        let line = "\(Date()) MicDeviceMonitor: \(msg)\n"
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
