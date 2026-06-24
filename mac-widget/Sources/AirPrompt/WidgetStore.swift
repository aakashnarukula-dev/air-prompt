import AppKit
import AudioToolbox
import AVFoundation
import Combine
import CoreAudio
import CoreImage.CIFilterBuiltins
import Foundation
import ServiceManagement
import Speech

@MainActor
final class WidgetStore: ObservableObject {
    static let defaultPrompt = "Tap mic to talk."

    @Published var sessionId: String = "default"
    @Published var pairToken: String = ""
    @Published var joinURL = ""
    private var mobileBaseURL: String = ""
    @Published var state = "idle"
    @Published var liveText = defaultPrompt
    @Published var lastText = ""
    @Published var copiedShareLink = false
    @Published var mobileConnected = false
    @Published var showQRCode = false
    @Published var isRecording = false
    @Published var micPermissionDenied = false
    @Published var cleanGlow = false
    @Published var isProcessing = false
    @Published var isSpeaking = false
    private var lastSpeechTime: TimeInterval = 0
    private var speechHangoverTimer: Timer?

    // Single-user no-auth mode: there is no login. The backend treats every Mac
    // hello without a token as the fixed local user.

    private var socket: URLSessionWebSocketTask?
    private var config = AppConfigLoader.load()
    private var currentBackendBase = ""
    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    // Recreated at the start of each beginRecognition. AVAudioEngine doesn't
    // recover cleanly from input-device disconnect/reconnect cycles — after a
    // USB mic round-trips, start() returns success but isRunning stays false
    // and no buffers ever arrive. A fresh engine rebinds to the current
    // default input and works reliably.
    private var audioEngine = AVAudioEngine()
    private var currentSeq: Int = 0
    // STT engine for the current recording, resolved at beginRecognition from the
    // menu-bar setting. `.mac` = on-device SFSpeechRecognizer; `.deepgram` =
    // stream mic PCM to the backend (Deepgram, same path as mobile, gets keyterm
    // biasing). Default deepgram — the on-device recognizer has no vocabulary
    // biasing and mangles dev terms.
    enum STTEngine: String { case mac, deepgram }
    private var activeEngine: STTEngine = .deepgram
    static var preferredEngine: STTEngine {
        STTEngine(rawValue: UserDefaults.standard.string(forKey: "sttEngine") ?? "") ?? .deepgram
    }
    // Accumulated finalized segments during a single recording session. Apple's
    // SFSpeechRecognizer auto-finalizes on silence and resets its transcript;
    // we stitch segments together so pauses don't wipe earlier text.
    private var committedText: String = ""
    private var userStoppedRecording: Bool = false
    // True while the async permission chain in startRecording is in flight but
    // beginRecognition has not yet set isRecording. Dedupes overlapping presses
    // and lets stopRecording mark a "should abort" intent via wantsToRecord.
    private var startingRecording: Bool = false
    // User's intent, set by the mic-button monitor and by manual toggle calls.
    // Diverges from isRecording during the async permission chain; the chain
    // checks this before calling beginRecognition so a release during startup
    // doesn't leave an orphan recording.
    private var wantsToRecord: Bool = false

    private var didBootstrap = false
    private var configPollTimer: Timer?
    private var hotKey: GlobalHotKey?
    private var micButtonMonitor: MicButtonMonitor?
    private var micDeviceMonitor: MicDeviceMonitor?
    // True after MicDeviceMonitor sees any USB input device. Such users have a
    // USB-disconnect mic (button physically unplugs/replugs USB), so the
    // signal-RMS-based MicButtonMonitor is redundant AND its persistent engine
    // bound to the cycling USB device leaves the audio HAL in a state where
    // freshly-created engines start with isRunning=true but receive no tap
    // buffers. See /tmp/airprompt.log analysis 2026-05-24.
    private var micButtonMonitorDisabled = false
    private var firstBufferReceived = false
    // Count of tap buffers in the current recording. A healthy engine streams
    // ~10/sec even during silence; a stalled engine delivers one zero buffer then
    // nothing. The buffer watchdog checks sustained count, not just "got one".
    private var tapBufferCount = 0
    private var bufferWatchdog: Timer?
    private var recoveryAttempts = 0
    // systemUptime of the last finalizeRecording. A device-add (MicDeviceMonitor
    // onPress) landing right after our own engine teardown is almost certainly a
    // HAL re-enumeration we caused, not a deliberate button press — see
    // deviceTriggeredStart.
    private var lastFinalizeTime: TimeInterval = 0
    // Safety net for the SnakeBorder spinner. isProcessing is set when a
    // transcript is sent and is only cleared by an incoming `final`/`error`.
    // If the backend is unreachable (socket dead, no server on :8787) that
    // message never arrives and the spinner runs forever. This timer forces it
    // off and surfaces an error so the user isn't stuck staring at a dead bar.
    private var processingWatchdog: Timer?
    private static let processingTimeout: TimeInterval = 30

    // Liveness + reconnect-and-replay after idle/sleep. URLSessionWebSocketTask
    // keeps reporting .running on a half-open socket: the Mac slept (our keepalive
    // timer froze), Fly idle-stopped the machine, the TCP died — but the OS hasn't
    // surfaced a write error yet. A transcript fired at that socket vanishes (the
    // send completion returns success because the kernel buffered it), no `final`
    // ever comes back, and the SnakeBorder spins until the 30s watchdog. We track
    // real proof-of-life (any inbound frame) and, when the socket is stale, rebuild
    // it and replay the held transcript once `session_created` confirms the fresh
    // connection. lastFinalizeTime-style uptime clock so it survives wall-clock changes.
    private var lastRecvAt: TimeInterval = 0
    private var pendingTranscript: String?
    private static let livenessWindow: TimeInterval = 26  // 2× keepalive + margin
    private var socketHealthy: Bool {
        socket?.state == .running
            && ProcessInfo.processInfo.systemUptime - lastRecvAt < Self.livenessWindow
    }

    func bootstrap() {
        if didBootstrap { Self.log("bootstrap skipped: already bootstrapped"); return }
        didBootstrap = true
        if hotKey == nil {
            hotKey = GlobalHotKey { [weak self] in
                self?.toggleRecording()
            }
            Self.log("hotkey registered: \(HotKeyBinding.display)")
        }
        registerLoginItem()
        // Order matters: device monitor's start() snapshots existing USB inputs
        // and may immediately fire onUSBDetected, flipping micButtonMonitorDisabled
        // so the button monitor never starts in the first place.
        startMicDeviceMonitorIfNeeded()
        startMicButtonMonitorIfNeeded()
        let mobileBase = config?.mobileURL
            ?? ProcessInfo.processInfo.environment["AIR_PROMPT_MOBILE_URL"]
            ?? ""
        currentBackendBase = config?.backendURL
            ?? ProcessInfo.processInfo.environment["AIR_PROMPT_BACKEND_URL"]
            ?? AppConfig.backendBaseURL
        mobileBaseURL = mobileBase
        showQRCode = false
        mobileConnected = false
        liveText = Self.defaultPrompt
        state = "connecting"
        // Only encode a mobile URL the phone can actually reach. Localhost won't
        // resolve from a phone, so leave joinURL empty (spinner) until the
        // watchdog writes demo-config.json with the ngrok tunnel URL.
        joinURL = isPhoneReachable(mobileBase) ? mobileBase : ""
        installFrontmostTracker()
        installWakeObserver()
        startConfigPolling()
        connect()
    }

    // The single highest-value fix for "dictation loads forever after the Mac has
    // been idle": when the system wakes, the existing socket is almost always a
    // dead half-open connection (Fly idle-stopped, TCP dropped during sleep) that
    // still reports .running. Proactively tear it down and rebuild so a fresh,
    // live socket is ready before the user taps the mic.
    private func installWakeObserver() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                Self.log("system woke — rebuilding socket")
                self.socket?.cancel()
                self.socket = nil
                self.connect()
            }
        }
    }

    // Launch at login so the global double-tap-⌃ shortcut is always live: the
    // menu-bar app sits ready and the shortcut both "wakes" it and starts the
    // mic. Idempotent; no-op if already enabled.
    private func registerLoginItem() {
        if #available(macOS 13.0, *) {
            let svc = SMAppService.mainApp
            guard svc.status != .enabled else { return }
            do {
                try svc.register()
                Self.log("registered as login item")
            } catch {
                Self.log("login item register failed: \(error.localizedDescription)")
            }
        }
    }

    private func isPhoneReachable(_ url: String) -> Bool {
        guard !url.isEmpty else { return false }
        let lower = url.lowercased()
        if lower.contains("localhost") || lower.contains("127.0.0.1") { return false }
        return true
    }

    // Poll for demo-config.json. Watchdog writes this once ngrok comes up
    // (~5-15s on a cold launch). When it appears, refresh joinURL + reconnect.
    private func startConfigPolling() {
        configPollTimer?.invalidate()
        let started = Date()
        configPollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self = self else { timer.invalidate(); return }
                if Date().timeIntervalSince(started) > 120 {
                    timer.invalidate()
                    self.configPollTimer = nil
                    return
                }
                guard let fresh = AppConfigLoader.load() else { return }
                let mobileChanged = fresh.mobileURL != self.mobileBaseURL
                let backendChanged = fresh.backendURL != self.currentBackendBase
                if !mobileChanged && !backendChanged { return }
                Self.log("config updated mobile=\(fresh.mobileURL) backend=\(fresh.backendURL)")
                self.config = fresh
                self.mobileBaseURL = fresh.mobileURL
                self.currentBackendBase = fresh.backendURL
                self.joinURL = self.buildJoinURL(serverJoinURL: nil)
                if backendChanged {
                    self.socket?.cancel()
                    self.socket = nil
                    self.connect()
                }
                if self.isPhoneReachable(fresh.mobileURL) {
                    timer.invalidate()
                    self.configPollTimer = nil
                }
            }
        }
    }

    private func installFrontmostTracker() {
        // Continuously remember the last non-widget frontmost app so auto-paste
        // works even when the transcript originates from the mobile peer (no
        // local toggleRecording call to capture previousApp).
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            if app.bundleIdentifier == Bundle.main.bundleIdentifier { return }
            Task { @MainActor in
                self?.previousApp = app
            }
        }
        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            self.previousApp = front
        }
    }

    func presentPairingIfIdle() {
        guard state != "receiving" else { return }
        if liveText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || liveText == lastText {
            liveText = Self.defaultPrompt
        }
    }

    func connect() {
        // Idempotent: if a healthy socket already exists, keep using it.
        if let s = socket, s.state == .running {
            Self.log("connect skipped: socket already running")
            return
        }
        config = AppConfigLoader.load()
        let backendBase = config?.backendURL
            ?? ProcessInfo.processInfo.environment["AIR_PROMPT_BACKEND_URL"]
            ?? AppConfig.backendBaseURL
        currentBackendBase = backendBase
        let mobileBase = config?.mobileURL
            ?? ProcessInfo.processInfo.environment["AIR_PROMPT_MOBILE_URL"]
            ?? ""
        mobileBaseURL = mobileBase
        if joinURL.contains("localhost") || joinURL.isEmpty {
            joinURL = isPhoneReachable(mobileBase) ? mobileBase : ""
        }
        let wsBase = backendBase.replacingOccurrences(of: "http", with: "ws", options: .anchored, range: nil)
        guard let url = URL(string: "\(wsBase)/ws") else { return }
        Self.log("connecting to \(url.absoluteString)")
        socket?.cancel()
        socket = URLSession.shared.webSocketTask(with: url)
        socket?.resume()
        // Optimistic proof-of-life: a brand-new task hasn't received a frame yet,
        // so without this a dictation in the first keepalive window would be judged
        // stale and trigger a redundant reconnect. session_created/pong refresh it.
        lastRecvAt = ProcessInfo.processInfo.systemUptime

        // v2 protocol: send hello, then create_session. No token — backend treats
        // every Mac hello as the fixed local user.
        let hello: [String: Any] = [
            "type": "hello",
            "protocolVersion": "2",
            "device": "mac"
        ]
        if let data = try? JSONSerialization.data(withJSONObject: hello) {
            self.socket?.send(.string(String(data: data, encoding: .utf8) ?? "")) { _ in }
        }

        let createMsg: [String: Any] = [
            "type": "create_session",
            "protocolVersion": "2"
        ]
        if let data = try? JSONSerialization.data(withJSONObject: createMsg) {
            self.socket?.send(.string(String(data: data, encoding: .utf8) ?? "")) { _ in }
        }

        state = "idle"
        receive()
        startKeepalive()
    }

    private var keepaliveTimer: Timer?

    private func startKeepalive() {
        keepaliveTimer?.invalidate()
        // 12s: tighter than before. URLSession does NOT send WS protocol pings
        // automatically, so we drive both a native ping (detects dead TCP fast)
        // and an app-level ping (so the server sees activity).
        keepaliveTimer = Timer.scheduledTimer(withTimeInterval: 12.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                if self.socket?.state == .running {
                    // Native WebSocket ping — if it errors, the underlying connection is dead.
                    self.socket?.sendPing { [weak self] err in
                        if let err = err {
                            Task { @MainActor in
                                guard let self = self else { return }
                                Self.log("sendPing failed: \(err.localizedDescription) — reconnecting")
                                self.socket?.cancel()
                                self.socket = nil
                                self.connect()
                            }
                        }
                    }
                    let ping: [String: Any] = ["type": "ping", "protocolVersion": "2", "ts": Int(Date().timeIntervalSince1970 * 1000)]
                    if let data = try? JSONSerialization.data(withJSONObject: ping),
                       let str = String(data: data, encoding: .utf8) {
                        self.socket?.send(.string(str)) { _ in }
                    }
                } else {
                    Self.log("keepalive: socket dead, reconnecting")
                    self.connect()
                }
            }
        }
    }

    func pasteLast() {
        guard !lastText.isEmpty else { return }
        AccessibilityService.shared.copy(lastText)
        let ok = attemptPaste()
        state = ok ? "ready" : "clipboard"
    }

    func copyShareLink() {
        guard !joinURL.isEmpty else { return }
        DemoControl.copy(joinURL)
        copiedShareLink = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            self.copiedShareLink = false
        }
    }

    func stopDemo() {
        DemoControl.stopDemo()
    }

    private func triggerCleanGlow() {
        cleanGlow = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            self?.cleanGlow = false
        }
    }

    private func buildJoinURL(serverJoinURL: String?) -> String {
        // Personal-project flow: QR encodes just the bare tunnel URL. Phone hits
        // `/api/active-session` on load to grab the current pair token, so one
        // bookmarked URL works as long as the Mac widget is open. If we have a
        // server-supplied joinURL we strip the query string and keep the origin.
        if let s = serverJoinURL, !s.isEmpty, let u = URL(string: s) {
            return "\(u.scheme ?? "https")://\(u.host ?? "")"
        }
        let base = mobileBaseURL
        // Trim trailing slash for a cleaner-looking QR target.
        return base.hasSuffix("/") ? String(base.dropLast()) : base
    }

    func revealQRCode() {
        showQRCode = true
    }

    func hideQRCode() {
        showQRCode = false
    }

    func toggleQRCode() {
        showQRCode.toggle()
    }

    func toggleRecording() {
        Self.log("toggleRecording called, isRecording=\(isRecording)")
        if isRecording {
            stopRecording()
        } else {
            startRecording()
        }
    }

    private var previousApp: NSRunningApplication?

    private static func log(_ msg: String) {
        let line = "\(Date()) \(msg)\n"
        if let data = line.data(using: .utf8) {
            if let handle = try? FileHandle(forWritingTo: URL(fileURLWithPath: "/tmp/airprompt.log")) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: URL(fileURLWithPath: "/tmp/airprompt.log"))
            }
        }
    }

    func startRecording() {
        wantsToRecord = true
        if isRecording || startingRecording {
            Self.log("startRecording dedup: isRecording=\(isRecording) startingRecording=\(startingRecording)")
            return
        }
        Self.log("startRecording called")
        showQRCode = false
        // Capture the frontmost non-widget app so we can restore focus before paste.
        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != "com.airprompt.widget" {
            previousApp = front
            Self.log("captured previousApp: \(front.bundleIdentifier ?? "?")")
        }
        startingRecording = true
        Task { @MainActor in
            defer { self.startingRecording = false }
            let status = await Self.requestSpeechAuth()
            Self.log("speech auth status = \(status.rawValue)")
            guard status == .authorized else {
                self.micPermissionDenied = true
                self.liveText = "Enable Speech Recognition in System Settings > Privacy."
                return
            }
            let micOK: Bool
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: micOK = true
            case .notDetermined: micOK = await Self.requestMicAccess()
            default: micOK = false
            }
            guard micOK else {
                self.micPermissionDenied = true
                self.liveText = "Enable mic in System Settings > Privacy."
                return
            }
            // Permission may have just been granted; the monitor that tried to
            // start in bootstrap would have run with no input. Kick it now.
            self.startMicButtonMonitorIfNeeded()
            // Honor a release that arrived while we were awaiting auth: SFSpeech
            // requestAuthorization can take many seconds on first call, and the
            // monitor's onRelease may have fired in the meantime. Don't begin a
            // recording the user no longer wants.
            guard self.wantsToRecord else {
                Self.log("startRecording aborted: user released during auth")
                return
            }
            self.beginRecognition()
        }
    }

    private nonisolated static func requestSpeechAuth() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status)
            }
        }
    }

    private nonisolated static func requestMicAccess() async -> Bool {
        await withCheckedContinuation { cont in
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                cont.resume(returning: granted)
            }
        }
    }

    private func startMicButtonMonitorIfNeeded() {
        if micButtonMonitorDisabled {
            Self.log("MicButtonMonitor start skipped: USB-disconnect mic in use")
            return
        }
        if micButtonMonitor == nil {
            micButtonMonitor = MicButtonMonitor(
                onPress: { [weak self] in self?.startRecording() },
                onRelease: { [weak self] in self?.stopRecording() }
            )
        }
        micButtonMonitor?.start()
    }

    private func disableMicButtonMonitor() {
        if micButtonMonitorDisabled { return }
        micButtonMonitorDisabled = true
        micButtonMonitor?.stop()
        micButtonMonitor = nil
        Self.log("MicButtonMonitor disabled: USB-disconnect mic detected")
    }

    // Watches USB input device add/remove events (does NOT require mic
    // permission, so safe to call from bootstrap regardless of grant state).
    // Handles mics whose physical button is a hardware USB disconnect.
    private func startMicDeviceMonitorIfNeeded() {
        if micDeviceMonitor == nil {
            micDeviceMonitor = MicDeviceMonitor(
                onPress: { [weak self] in self?.deviceTriggeredStart() },
                onRelease: { [weak self] in self?.stopRecording() },
                onUSBDetected: { [weak self] in self?.disableMicButtonMonitor() }
            )
        }
        micDeviceMonitor?.start()
    }

    // A USB device-add event isn't always a deliberate button press. A flaky USB
    // mic re-enumerates on its own (the AudioDeviceID churns 155→169→192… in the
    // logs), and our own engine teardown in finalizeRecording can make the HAL
    // drop and re-add the device — both surface here as onPress and look like the
    // mic "turning on by itself." Suppress an auto-start that lands inside the
    // engine-churn window right after we tore the engine down. Log the gap on
    // every add so any genuinely-idle phantom re-add stays diagnosable.
    private func deviceTriggeredStart() {
        let gap = lastFinalizeTime > 0
            ? ProcessInfo.processInfo.systemUptime - lastFinalizeTime
            : .greatestFiniteMagnitude
        Self.log("device-add start: \(String(format: "%.2f", gap))s since finalize, isRecording=\(isRecording), starting=\(startingRecording)")
        if gap < 1.2 {
            Self.log("device-add start SUPPRESSED: phantom re-add inside engine-churn window")
            return
        }
        startRecording()
    }

    private func beginRecognition() {
        activeEngine = Self.preferredEngine
        Self.log("beginRecognition engine=\(activeEngine.rawValue)")

        // Mac (on-device) engine needs SFSpeechRecognizer + a recognition request.
        // Deepgram engine streams raw mic PCM to the backend instead, so neither is
        // built — the shared AVAudioEngine + tap + watchdog below cover both paths.
        var recognizer: SFSpeechRecognizer?
        if activeEngine == .mac {
            // Try current locale first (handles en-IN, etc.), fall back to en-US.
            let r = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
            guard let r else {
                Self.log("recognizer nil for locale \(Locale.current.identifier)")
                state = "error"
                liveText = "Speech recognizer unavailable for your locale."
                return
            }
            Self.log("recognizer locale=\(r.locale.identifier) available=\(r.isAvailable) onDevice=\(r.supportsOnDeviceRecognition)")
            guard r.isAvailable else {
                Self.log("recognizer unavailable — dictation likely disabled")
                state = "error"
                liveText = "Enable Dictation in System Settings > Keyboard, then try again."
                return
            }
            self.speechRecognizer = r
            recognizer = r

            recognitionTask?.cancel()
            recognitionTask = nil

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.taskHint = .dictation
            // Let Apple pick on-device vs server. Forcing on-device fails if the model
            // isn't downloaded for the user's locale.
            self.recognitionRequest = request
        }

        // Fresh engine each cycle — see audioEngine declaration for rationale.
        audioEngine = AVAudioEngine()
        let inputNode = audioEngine.inputNode
        // Capture from the system default input device (select the MacBook mic in
        // System Settings ▸ Sound ▸ Input). NOTE: do NOT force a device via the
        // input AU's kAudioOutputUnitProperty_CurrentDevice — verified that it does
        // NOT update AVAudioEngine's node format (stays a stale 44100), so the tap
        // mismatches the hardware and gets zero buffers (engine stalls, mic/QR
        // blink). Letting the engine bind the default device reports the real rate.
        let format = inputNode.outputFormat(forBus: 0)
        Self.log("input format: \(format)")
        // Guard: installTap crashes on invalid format (sample rate 0 or 0 channels).
        guard format.sampleRate > 0, format.channelCount > 0 else {
            state = "error"
            liveText = "No microphone input available."
            return
        }
        inputNode.removeTap(onBus: 0)
        let speechThreshold: Float = 0.006
        firstBufferReceived = false
        tapBufferCount = 0
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.tapBufferCount += 1
            if self?.activeEngine == .deepgram {
                self?.sendAudioChunk(buffer)
            } else {
                self?.recognitionRequest?.append(buffer)
            }
            let bufN = self?.tapBufferCount ?? 0
            if bufN == 1 {
                // First buffer arrived — but DON'T disarm the watchdog here. A
                // stalled input delivers exactly one (zero) buffer then nothing
                // (the "works once per launch" bug); let the watchdog confirm
                // sustained flow at 800ms before trusting the engine.
                DispatchQueue.main.async { [weak self] in
                    self?.firstBufferReceived = true
                }
            }
            // Voice activity detection: compute RMS + peak of this buffer; treat
            // either above threshold as "currently speaking". Hangover timer
            // clears the flag 0.35s after silence.
            var rms: Float = 0
            var peak: Float = 0
            if let channelData = buffer.floatChannelData?[0] {
                let frames = Int(buffer.frameLength)
                if frames > 0 {
                    var sum: Float = 0
                    for i in 0..<frames {
                        let s = channelData[i]
                        sum += s * s
                        let absS = abs(s)
                        if absS > peak { peak = absS }
                    }
                    rms = sqrt(sum / Float(frames))
                    if rms > speechThreshold || peak > speechThreshold * 3 {
                        DispatchQueue.main.async { [weak self] in
                            self?.markSpeechDetected()
                        }
                    }
                }
            }
            if bufN == 1 || bufN % 25 == 0 {
                Self.log("tap #\(bufN), frames=\(buffer.frameLength), rms=\(String(format: "%.6f", rms)), peak=\(String(format: "%.6f", peak))")
            }
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            state = "error"
            liveText = "Mic error: \(error.localizedDescription)"
            inputNode.removeTap(onBus: 0)
            return
        }

        // A fresh engine bound to a still-settling USB device reports start()
        // success but isRunning=false and never delivers buffers (the 44100→16000
        // format churn in the logs). Catch it now rather than waiting out the
        // 800ms watchdog; recoverEngine rebuilds after a settle delay.
        guard audioEngine.isRunning else {
            Self.log("engine isRunning=false right after start() (format=\(format)) — recovering")
            inputNode.removeTap(onBus: 0)
            recognitionRequest?.endAudio()
            recognitionRequest = nil
            recoverEngine(reason: "isRunning=false after start")
            return
        }

        isRecording = true
        userStoppedRecording = false
        committedText = ""
        state = "receiving"
        liveText = "Listening…"

        if activeEngine == .deepgram {
            // Open the backend Deepgram stream at the tap's actual hardware rate;
            // the tap callback then forwards linear16 PCM frames over the socket.
            sendAudioStart(sampleRate: format.sampleRate)
            Self.log("deepgram stream started, sampleRate=\(format.sampleRate), audioEngine.isRunning=\(audioEngine.isRunning)")
        } else if let recognizer {
            startRecognitionTask(recognizer: recognizer, request: recognitionRequest ?? SFSpeechAudioBufferRecognitionRequest())
            Self.log("recognitionTask installed, audioEngine.isRunning=\(audioEngine.isRunning), format=\(format)")
        }
        armBufferWatchdog()
    }

    // Defense against macOS AVAudioEngine bug: after USB input cycles, a fresh
    // engine's start() returns success and isRunning=true but the tap callback
    // never fires. If no buffer arrives within 800ms, tear down and rebuild the
    // engine once. If the retry also fails, surface an error rather than leave
    // the user staring at a mic icon that isn't listening.
    private func armBufferWatchdog() {
        bufferWatchdog?.invalidate()
        bufferWatchdog = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                guard self.isRecording else { return }
                // A healthy engine streams ~10 buffers/sec even in silence. Fewer
                // than 3 by 800ms means the input stalled (start() succeeded,
                // isRunning=true, but the HAL feeds one zero buffer then nothing) —
                // recover instead of leaving the user a dead "Listening…".
                if self.tapBufferCount < 3 {
                    Self.log("WATCHDOG: input stalled — \(self.tapBufferCount) buffer(s) in 800ms (engine.isRunning=\(self.audioEngine.isRunning))")
                    self.recoverEngine(reason: "input stalled (\(self.tapBufferCount) buffers/800ms)")
                } else {
                    self.recoveryAttempts = 0
                }
            }
        }
    }

    // Tear down the current engine and rebuild it after a short settle delay.
    // The delay is the point: a USB mic that just re-enumerated reports a stale
    // default format (44100 Hz in the logs) for a beat before settling to its
    // real rate (16000 Hz). Rebuilding immediately re-hits the stale format and
    // fails again; waiting lets outputFormat(forBus:) return the right one.
    // Allow two attempts (the device sometimes needs more than one cycle), then
    // surface an error rather than leave the user with a dead mic icon.
    private func recoverEngine(reason: String) {
        if recoveryAttempts >= 3 {
            Self.log("WATCHDOG: \(recoveryAttempts) recoveries exhausted (\(reason)) — aborting")
            recoveryAttempts = 0
            liveText = "Mic unresponsive. Toggle the mic again or restart the app."
            state = "error"
            finalizeRecording()
            return
        }
        recoveryAttempts += 1
        Self.log("WATCHDOG: recovery attempt \(recoveryAttempts) (\(reason)) — rebuilding after settle delay")
        bufferWatchdog?.invalidate()
        bufferWatchdog = nil
        if audioEngine.isRunning { audioEngine.stop() }
        audioEngine.inputNode.removeTap(onBus: 0)
        // Drop the stalled engine immediately so its HAL input releases during the
        // settle delay below; otherwise the rebuilt engine re-binds the occupied
        // input and stalls again.
        audioEngine = AVAudioEngine()
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        isRecording = false
        // Bluetooth headsets need ~1s to renegotiate from A2DP (output-only,
        // 44100) to HFP (mic, 16000) when input is requested; 0.3s rebuilt before
        // the switch finished and re-hit A2DP. Wait long enough for HFP to engage.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self else { return }
            // The user may have released the button during the settle delay.
            guard self.wantsToRecord else {
                Self.log("WATCHDOG: recovery aborted — user released during settle delay")
                self.recoveryAttempts = 0
                return
            }
            self.beginRecognition()
        }
    }

    private func startRecognitionTask(recognizer: SFSpeechRecognizer, request: SFSpeechAudioBufferRecognitionRequest) {
        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let errMsg = error?.localizedDescription
            let errDomain = (error as NSError?)?.domain ?? ""
            let errCode = (error as NSError?)?.code ?? 0
            Self.log("recognitionTask callback: text=\(text ?? "nil"), isFinal=\(isFinal), err=\(errMsg ?? "nil") [\(errDomain) \(errCode)]")
            let nsError = error as NSError?
            // Only dictation-disabled and service-unreachable are fatal. Apple
            // ends a recognition task with RECOVERABLE codes on a silence gap or
            // internal cancellation — most commonly "No speech detected" (1110)
            // the moment the user pauses. Treating those as fatal (the old
            // behavior) tore the whole session down on the first pause: the audio
            // engine stopped, the tap stopped feeding `markSpeechDetected` (frozen
            // waveform), and only the pre-pause segment in committedText survived.
            // Recoverable errors must restart the task, not finalize.
            let fatalMessage: String? = {
                guard let e = nsError else { return nil }
                if e.domain == "kLSRErrorDomain" && e.code == 201 {
                    return "Enable Dictation in System Settings > Keyboard > Dictation, then try again."
                }
                if e.domain == "kAFAssistantErrorDomain" && (e.code == 1700 || e.code == 1101) {
                    return "Speech service unreachable. Check your internet or enable Dictation."
                }
                // 1110 No speech detected; 203/216/301 cancellations → recoverable.
                if e.domain == "kAFAssistantErrorDomain"
                    && (e.code == 1110 || e.code == 203 || e.code == 216 || e.code == 301) {
                    return nil
                }
                return "Speech error: \(e.localizedDescription)"
            }()
            // The current task is done once Apple reports isFinal OR ends it with
            // any error (fatal handled above; recoverable falls through to here).
            let taskEnded = isFinal || nsError != nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self = self else { return }
                    if let fatalMessage = fatalMessage {
                        self.liveText = fatalMessage
                        self.finalizeRecording()
                        return
                    }
                    let segment = text ?? ""
                    if !segment.isEmpty {
                        self.liveText = self.committedText.isEmpty ? segment : self.committedText + " " + segment
                    }
                    if taskEnded {
                        if !segment.isEmpty {
                            self.committedText = self.committedText.isEmpty ? segment : self.committedText + " " + segment
                            self.liveText = self.committedText
                        }
                        if self.userStoppedRecording {
                            let full = self.committedText
                            if !full.isEmpty {
                                self.sendTranscript(text: full)
                                self.lastText = full
                            }
                            self.finalizeRecording()
                        } else if self.isRecording {
                            // Recoverable end (silence gap) while still recording:
                            // keep the engine + tap + committedText, swap in a fresh
                            // recognition task so the user can keep talking.
                            self.restartRecognitionTask()
                        }
                    }
                    _ = errMsg; _ = errDomain; _ = errCode
                }
            }
        }
    }

    // Apple's recognitionTask ends after each isFinal (silence-triggered segment
    // break). Restart it with a fresh request so the user can keep talking; the
    // audio engine + tap stay running so we don't drop any frames.
    private func restartRecognitionTask() {
        guard isRecording, let recognizer = speechRecognizer else { return }
        recognitionTask?.cancel()
        recognitionTask = nil
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        recognitionRequest = request
        startRecognitionTask(recognizer: recognizer, request: request)
    }

    func stopRecording() {
        wantsToRecord = false
        guard isRecording else { return }
        userStoppedRecording = true
        audioEngine.stop()
        if activeEngine == .deepgram {
            // No local recognition task to flush — tell the backend to close the
            // Deepgram stream, clean up, and return `final`. Drive the processing
            // spinner locally until that arrives — unless an STT error already
            // landed (no `final` is coming, so don't spin forever).
            sendAudioStop()
            isRecording = false
            if state != "error" { beginProcessing() }
            finalizeRecording()
            return
        }
        recognitionRequest?.endAudio()
        isRecording = false
        // Recognition task will fire final result, then finalizeRecording.
    }

    private func finalizeRecording() {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        // Release the just-used engine NOW, not at the next beginRecognition. A
        // stopped engine left assigned keeps its input audio unit attached to the
        // HAL; the next fresh engine then binds to a still-occupied input and gets
        // one zero buffer then silence — the "mic works only once per launch" bug.
        // Swapping in a fresh idle engine forces the old one's HAL teardown now.
        audioEngine = AVAudioEngine()
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.finish()
        recognitionTask = nil
        isRecording = false
        speechHangoverTimer?.invalidate()
        speechHangoverTimer = nil
        isSpeaking = false
        bufferWatchdog?.invalidate()
        bufferWatchdog = nil
        recoveryAttempts = 0
        firstBufferReceived = false
        lastFinalizeTime = ProcessInfo.processInfo.systemUptime
        if state == "receiving" { state = "idle" }
        Self.log("recording finalized")
    }

    private func beginProcessing() {
        isProcessing = true
        processingWatchdog?.invalidate()
        processingWatchdog = Timer.scheduledTimer(withTimeInterval: Self.processingTimeout, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isProcessing else { return }
                Self.log("processing watchdog fired — no final within \(Int(Self.processingTimeout))s")
                self.processingWatchdog = nil
                self.isProcessing = false
                self.state = "error"
                self.liveText = "No response from the Air Prompt server. Raw transcript copied to clipboard."
            }
        }
    }

    private func endProcessing() {
        processingWatchdog?.invalidate()
        processingWatchdog = nil
        isProcessing = false
    }

    private func markSpeechDetected() {
        lastSpeechTime = ProcessInfo.processInfo.systemUptime
        if !isSpeaking { isSpeaking = true }
        if speechHangoverTimer == nil {
            let timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
                guard let self else { return }
                if !self.isRecording {
                    self.isSpeaking = false
                    self.speechHangoverTimer?.invalidate()
                    self.speechHangoverTimer = nil
                    return
                }
                if ProcessInfo.processInfo.systemUptime - self.lastSpeechTime > 0.35 {
                    self.isSpeaking = false
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            speechHangoverTimer = timer
        }
    }

    private func sendTranscript(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // Always copy raw transcript to clipboard immediately, before any network
        // work — if the cleanup round-trip fails the user still has their text.
        AccessibilityService.shared.copy(trimmed)
        self.lastText = trimmed
        // Widget-mic path: backend doesn't emit `state: processing` for already-
        // finalized transcripts, so drive the SnakeBorder locally until `final`.
        self.beginProcessing()

        if socketHealthy {
            dispatchTranscript(trimmed)
            return
        }
        // Stale socket (idle/sleep half-open: still reports .running but the TCP is
        // dead). Rebuild and replay once the fresh connection's session is confirmed
        // — don't fire into a dead socket where the send silently "succeeds" and the
        // transcript vanishes, leaving the spinner stuck until the 30s watchdog.
        Self.log("socket stale (state=\(socket?.state.rawValue ?? -1), sinceRecv=\(String(format: "%.1f", ProcessInfo.processInfo.systemUptime - lastRecvAt))s) — reconnecting before send")
        pendingTranscript = trimmed
        socket?.cancel()
        socket = nil
        connect()
        // Backstop: if session_created is slow (Fly cold start), send anyway after a
        // few seconds — URLSession buffers until the socket opens. Guarded so this and
        // the session_created flush can't both fire (both run on the MainActor).
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            guard let self, let pending = self.pendingTranscript else { return }
            self.pendingTranscript = nil
            Self.log("pendingTranscript backstop flush (no session_created within 3s)")
            self.dispatchTranscript(pending)
        }
    }

    private func dispatchTranscript(_ trimmed: String) {
        currentSeq += 1
        let msg: [String: Any] = [
            "type": "transcript",
            "protocolVersion": "2",
            "text": trimmed,
            "mode": "prompt",
            "seq": currentSeq
        ]
        Self.log("dispatchTranscript seq=\(currentSeq) len=\(trimmed.count) socketState=\(socket?.state.rawValue ?? -1)")
        rawSendTranscript(msg: msg)
    }

    private func flushPendingTranscript() {
        guard let pending = pendingTranscript else { return }
        pendingTranscript = nil
        Self.log("flushing pendingTranscript on session_created")
        dispatchTranscript(pending)
    }

    private func rawSendTranscript(msg: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: msg),
           let str = String(data: data, encoding: .utf8) {
            socket?.send(.string(str)) { [weak self] err in
                guard let err = err else { return }
                Self.log("sendTranscript error: \(err.localizedDescription)")
                Task { @MainActor in
                    guard let self, self.isProcessing else { return }
                    self.endProcessing()
                    self.state = "error"
                    self.liveText = "Couldn't reach the Air Prompt server. Raw transcript copied to clipboard."
                }
            }
        }
    }

    // ── Deepgram streaming (engine == .deepgram) ──────────────────────────────
    // The Mac taps its mic and forwards raw audio to the backend, which opens a
    // Deepgram stream (keyterm-biased) and returns `interim`/`final` like mobile.

    private func sendAudioStart(sampleRate: Double) {
        let msg: [String: Any] = [
            "type": "audio_start",
            "protocolVersion": "2",
            "sampleRate": Int(sampleRate.rounded())
        ]
        if let data = try? JSONSerialization.data(withJSONObject: msg),
           let str = String(data: data, encoding: .utf8) {
            socket?.send(.string(str)) { err in
                if let err = err { Self.log("audio_start send error: \(err.localizedDescription)") }
            }
        }
    }

    // Convert one Float32 PCM buffer (channel 0) to linear16 little-endian and send
    // it as a binary WS frame. The backend pipes binary frames straight to Deepgram.
    private nonisolated func sendAudioChunk(_ buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0] else { return }
        let n = Int(buffer.frameLength)
        guard n > 0 else { return }
        var pcm = [Int16](repeating: 0, count: n)
        for i in 0..<n {
            let v = max(-1.0, min(1.0, channel[i]))
            pcm[i] = Int16(v * 32767.0)
        }
        let data = pcm.withUnsafeBufferPointer { Data(buffer: $0) }
        Task { @MainActor in self.socket?.send(.data(data)) { _ in } }
    }

    private func sendAudioStop() {
        let msg: [String: Any] = ["type": "audio_stop", "protocolVersion": "2"]
        if let data = try? JSONSerialization.data(withJSONObject: msg),
           let str = String(data: data, encoding: .utf8) {
            socket?.send(.string(str)) { err in
                if let err = err { Self.log("audio_stop send error: \(err.localizedDescription)") }
            }
        }
    }

    private func receive() {
        socket?.receive { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                switch result {
                case .failure(let err):
                    Self.log("receive failure: \(err.localizedDescription)")
                    // Guard against the cancelled-by-newer-connect() race by checking socket state.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                        guard let self = self else { return }
                        Task { @MainActor in
                            if self.socket?.state == .running { return }
                            self.connect()
                        }
                    }
                case .success(let message):
                    if case let .string(text) = message {
                        self.handle(text: text)
                    }
                    self.receive()
                }
            }
        }
    }

    private func handle(text: String) {
        Self.log("WS recv: \(text.prefix(200))")
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else { return }
        // Any inbound frame (pong included) is proof the socket is alive.
        self.lastRecvAt = ProcessInfo.processInfo.systemUptime
        switch type {
        case "session_created":
            if let sessionId = json["sessionId"] as? String {
                self.sessionId = sessionId
            }
            if let pt = json["pairToken"] as? String {
                self.pairToken = pt
            }
            self.joinURL = self.buildJoinURL(serverJoinURL: json["joinUrl"] as? String)
            // A transcript that arrived while the socket was being rebuilt is held
            // until the fresh session is confirmed; send it now.
            self.flushPendingTranscript()
        case "session":
            if let sessionId = json["sessionId"] as? String {
                self.sessionId = sessionId
            }
            if let pt = json["pairToken"] as? String {
                self.pairToken = pt
            }
            self.joinURL = self.buildJoinURL(serverJoinURL: json["joinUrl"] as? String)
            self.flushPendingTranscript()
        case "paired":
            let connected = json["peerConnected"] as? Bool ?? false
            self.mobileConnected = connected
            if connected {
                self.showQRCode = false
            }
            if !connected {
                self.state = "ready"
            }
            if connected, self.state != "error" {
                self.state = "ready"
            }
        case "state":
            let newState = json["value"] as? String ?? self.state
            self.state = newState
            if newState == "receiving" {
                self.showQRCode = false
            }
            if newState == "processing" {
                self.beginProcessing()
                self.showQRCode = false
            } else {
                self.endProcessing()
            }
        case "partial":
            self.liveText = json["text"] as? String ?? self.liveText
            self.showQRCode = false
        case "interim":
            // Deepgram running transcript while the user holds the mic.
            let t = json["text"] as? String ?? ""
            if !t.isEmpty { self.liveText = t }
            self.showQRCode = false
        case "error":
            self.state = "error"
            self.endProcessing()
            let message = json["message"] as? String ?? ""
            self.liveText = message.isEmpty ? self.liveText : message
        case "final":
            let value = json["text"] as? String ?? ""
            let replayed = json["replayed"] as? Bool ?? false
            Self.log("final handler: text=\(value.prefix(80)), replayed=\(replayed)")
            self.endProcessing()
            if replayed {
                self.lastText = value
                self.state = "ready"
            } else {
                self.liveText = value
                self.lastText = value
                self.showQRCode = false
                AccessibilityService.shared.copy(value)
                Self.log("clipboard now contains: \(NSPasteboard.general.string(forType: .string)?.prefix(80) ?? "?")")
                self.state = attemptPaste() ? "ready" : "clipboard"
                self.triggerCleanGlow()
            }
            if let deliveryId = json["deliveryId"] as? String {
                self.send(["type": "ack", "protocolVersion": "2", "deliveryId": deliveryId])
            }
        default:
            break
        }
    }

    private func send(_ payload: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: data, encoding: .utf8) else { return }
        socket?.send(.string(text)) { _ in }
    }

    private func attemptPaste() -> Bool {
        let trusted = AccessibilityService.shared.isTrusted()
        Self.log("attemptPaste: AXtrusted=\(trusted), previousApp=\(previousApp?.bundleIdentifier ?? "nil")")
        if !trusted {
            _ = AccessibilityService.shared.requestIfNeeded()
            return false
        }
        // Bring user's previous app back to front so Cmd+V lands there.
        // Empty-options activate() is a no-op on macOS 14+; .activateAllWindows
        // is the cooperative-activation replacement that actually steals focus.
        if let app = previousApp {
            app.activate(options: [.activateAllWindows])
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            _ = AccessibilityService.shared.paste()
        }
        return true
    }

}

enum QRCode {
    static func make(from text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)) else { return nil }
        let context = CIContext()
        guard let cgImage = context.createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: 200, height: 200))
    }
}
