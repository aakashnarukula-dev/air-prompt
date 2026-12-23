import AppKit
import AudioToolbox
import AVFoundation
import Combine
import CoreAudio
import os
import Foundation
import Speech

@MainActor
final class WidgetStore: ObservableObject {
    static let defaultPrompt = "Tap mic to talk."

    private var state = "idle"
    private var liveText = defaultPrompt
    @Published var lastText = ""        // Cleaned text
    @Published var lastRawText = ""     // raw transcription (pre-cleanup)
    @Published var isRecording = false {
        didSet {
            meter.update(.quiet)
            if oldValue != isRecording { resetSilenceTimer() }
            // A watchdog retry briefly stops input within the same session.
            if isRecording || recoveryAttempts == 0 || !wantsToRecord {
                updateMicCue(active: isRecording)
            }
        }
    }
    private var micSessionActive = false
    private let playMicCue: (MicCue) -> Void
    var micSoundsEnabled: Bool {
        get { !UserDefaults.standard.bool(forKey: "muteMicSounds") }
        set { UserDefaults.standard.set(!newValue, forKey: "muteMicSounds") }
    }

    private func updateMicCue(active: Bool) {
        guard micSessionActive != active else { return }
        micSessionActive = active
        if micSoundsEnabled { playMicCue(active ? .start : .stop) }
    }

    @Published private(set) var celebratingCleanup = false
    @Published private(set) var successFlashActive = false
    private var glowTask: Task<Void, Never>?
    @Published var isProcessing = false
    private var cleanupTask: Task<Void, Never>?
    private var cleanupDeadline: Task<Void, Never>?
    private var pasteTask: Task<Void, Never>?
    private let output: TranscriptOutput
    private let silenceLimit: Duration
    private var silenceDeadline: ContinuousClock.Instant?
    private var silenceTask: Task<Void, Never>?
    private let cleanupLimit: Duration
    private var prepared: PreparedCleanup?
    private let clean: (@Sendable (String) async throws -> String)?
    @Published private(set) var fallbackReason: String?
    var usedRawFallback: Bool { fallbackReason != nil }

    init(playMicCue: @escaping (MicCue) -> Void = { _ in }, output: TranscriptOutput? = nil,
         silenceLimit: Duration = .seconds(30), cleanupLimit: Duration = .seconds(8),
         clean: (@Sendable (String) async throws -> String)? = nil) {
        self.output = output ?? AccessibilityService.shared
        self.playMicCue = playMicCue
        self.silenceLimit = silenceLimit
        self.cleanupLimit = cleanupLimit
        self.clean = clean
    }

    @Published private(set) var cleanupNotice: String?
    var useChatGPT: Bool {
        get { !UserDefaults.standard.bool(forKey: "useServerCleanup") }
        set {
            cancelLocalCleanup()
            pendingTranscript = nil
            endProcessing()
            cleanupNotice = nil
            UserDefaults.standard.set(!newValue, forKey: "useServerCleanup")
            updateBackend()
        }
    }
    var phoneEnabled: Bool {
        get {
            if let saved = UserDefaults.standard.object(forKey: "connectPhone") as? Bool { return saved }
            return Bundle.main.bundleURL.deletingLastPathComponent().lastPathComponent == ".airprompt"
                || AppConfigLoader.load() != nil || ProcessInfo.processInfo.environment["AIR_PROMPT_BACKEND_URL"] != nil
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "connectPhone")
            updateBackend()
        }
    }

    private func updateBackend() {
        if phoneEnabled || !useChatGPT {
            connect()
        } else {
            retry?.invalidate()
            keepaliveTimer?.invalidate()
            socket?.cancel()
            socket = nil
            pendingTranscript = nil
            backendReady = false
        }
    }

    // Single-user no-auth mode: there is no login. The backend treats every Mac
    // hello without a token as the fixed local user.

    private var socket: URLSessionWebSocketTask?
    private var retry: Timer?
    private var reconnectDelay = ReconnectDelay()
    private(set) var backendReady = false
    private var speechRecognizer: SFSpeechRecognizer?
    let meter = WaveformMeter()
    private let audioTap = AudioTap()
    private var recognitionGeneration = 0
    private var recognitionTask: SFSpeechRecognitionTask?
    // Recreated at the start of each beginRecognition. AVAudioEngine doesn't
    // recover cleanly from input-device disconnect/reconnect cycles — after a
    // USB mic round-trips, start() returns success but isRunning stays false
    // and no buffers ever arrive. A fresh engine rebinds to the current
    // default input and works reliably.
    private lazy var audioEngine = AVAudioEngine()
    private var currentSeq: Int = 0
    // Accumulated finalized segments during a single recording session. Apple's
    // SFSpeechRecognizer auto-finalizes on silence and resets its transcript;
    // we stitch segments together so pauses don't wipe earlier text.
    private var dictation = Dictation()
    private var speechDeadline: Task<Void, Never>?
    @Published private(set) var isFinalizingSpeech = false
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
    // off after processingTimeout and surfaces an error (falling back to the raw
    // transcript) so the user isn't stuck staring at a dead bar.
    private var processingWatchdog: Timer?
    // 13s: short enough that a dead backend falls back to raw quickly instead of
    // leaving the user staring at the SnakeBorder spinner. A live cleanup
    // round-trip is well under this.
    private static let processingTimeout: TimeInterval = 13

    // Liveness + reconnect-and-replay after idle/sleep. URLSessionWebSocketTask
    // keeps reporting .running on a half-open socket: the Mac slept (our keepalive
    // timer froze), Fly idle-stopped the machine, the TCP died — but the OS hasn't
    // surfaced a write error yet. A transcript fired at that socket vanishes (the
    // send completion returns success because the kernel buffered it), no `final`
    // ever comes back, and the SnakeBorder spins until the processing watchdog. We track
    // real proof-of-life (any inbound frame) and, when the socket is stale, rebuild
    // it and replay the held transcript once `session_created` confirms the fresh
    // connection. lastFinalizeTime-style uptime clock so it survives wall-clock changes.
    private var lastRecvAt: TimeInterval = 0
    private var pendingTranscript: String?
    // 14s: just over one 12s keepalive interval. Tighter than the old 26s so a
    // socket that went silent (idle/sleep half-open) is judged stale within one
    // missed keepalive — before we send a transcript into a dead connection.
    private static let livenessWindow: TimeInterval = 14
    private var socketHealthy: Bool {
        backendReady && socket?.state == .running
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
        // Order matters: device monitor's start() snapshots existing USB inputs
        // and may immediately fire onUSBDetected, flipping micButtonMonitorDisabled
        // so the button monitor never starts in the first place.
        startMicDeviceMonitorIfNeeded()
        startMicButtonMonitorIfNeeded()
        installFrontmostTracker()
        installWakeObserver()
        updateBackend()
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
                self.updateBackend()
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

    func connect() {
        // Idempotent: if a healthy socket already exists, keep using it.
        if let s = socket, s.state == .running {
            Self.log("connect skipped: socket already running")
            return
        }
        retry?.invalidate()
        retry = nil
        keepaliveTimer?.invalidate()
        backendReady = false
        let backendBase = AppConfig.backendBaseURL
        let wsBase = backendBase.replacingOccurrences(of: "http", with: "ws", options: .anchored, range: nil)
        guard let url = URL(string: "\(wsBase)/ws") else { return }
        Self.log("connecting to \(url.absoluteString)")
        socket?.cancel()
        socket = URLSession.shared.webSocketTask(with: url)
        socket?.resume()
        lastRecvAt = 0

        // v2 protocol: send hello, then create_session. No token — backend treats
        // every Mac hello as the fixed local user.
        send(["type": "hello", "protocolVersion": "2", "device": "mac"])
        send(["type": "create_session", "protocolVersion": "2"])
        state = "idle"
        receive()
        startKeepalive()
    }

    private var keepaliveTimer: Timer?

    private func startKeepalive() {
        // The protocol pong proves liveness and refreshes the session TTL. A
        // second native ping would just duplicate traffic on the same socket.
        keepaliveTimer = Timer.scheduledTimer(withTimeInterval: 12, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.socketHealthy && !self.isProcessing {
                    self.socket?.cancel()
                    self.socket = nil
                    self.connect()
                    return
                }
                self.send(["type": "ping", "protocolVersion": "2", "ts": Int(Date().timeIntervalSince1970 * 1000)])
            }
        }
        keepaliveTimer?.tolerance = 0.5
    }

    private func scheduleReconnect() {
        backendReady = false
        keepaliveTimer?.invalidate()
        socket = nil
        retry?.invalidate()
        retry = Timer.scheduledTimer(withTimeInterval: reconnectDelay.next(), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.connect() }
        }
    }

    func pasteLast() { pasteText(lastText) }        // AI-cleaned
    func pasteRaw() {
        cancelLocalCleanup()
        pasteText(lastRawText)
    }

    private func pasteText(_ text: String, alreadyCopied: Bool = false) {
        guard !text.isEmpty else { return }
        pasteTask?.cancel()
        if !alreadyCopied { output.copy(text) }
        let revision = output.revision
        let target = previousApp
        pasteTask = Task { [weak self, output] in
            guard !Task.isCancelled else { return }
            let result = await output.deliver(to: target, revision: revision)
            guard let self, !Task.isCancelled else { return }
            self.state = result == .sent ? "ready" : "clipboard"
            switch result {
            case .sent:
                self.cleanupNotice = nil
            case .permissionRequired:
                self.cleanupNotice = "Text copied. Choose Enable Auto-Paste… in the widget menu to allow Accessibility access."
            case .changed:
                self.cleanupNotice = "Focus or clipboard changed. Choose a clipboard button to paste."
            case .failed:
                self.cleanupNotice = "Text copied. Press ⌘V to paste."
            }
        }
    }

    func stopDemo() {
        // ✕ only hides the floating pill — it does NOT quit the process. The
        // menu-bar (.accessory) icon stays put and the right-click menu then
        // offers "Open App" again. Only the Quit menu item terminates.
        DemoControl.closeMainWindow()
    }

    private func resetCleanGlow() {
        glowTask?.cancel()
        glowTask = nil
        if successFlashActive { successFlashActive = false }
        if celebratingCleanup { celebratingCleanup = false }
    }

    private func triggerCleanGlow() {
        resetCleanGlow()
        celebratingCleanup = true
        successFlashActive = true
        let start = ContinuousClock.now
        glowTask = Task { [weak self] in
            do {
                // Leave 220 ms for the border and waveform to fade.
                try await Task.sleep(until: start + .milliseconds(380))
                self?.successFlashActive = false
                try await Task.sleep(until: start + .milliseconds(1400))
                self?.celebratingCleanup = false
            } catch {
                // Starting another dictation cancels the prior celebration.
            }
        }
    }

    func toggleRecording() {
        Self.log("toggleRecording called, isRecording=\(isRecording)")
        if isRecording || startingRecording {
            stopRecording()
        } else {
            startRecording()
        }
    }

    private var previousApp: NSRunningApplication?

    private nonisolated static func log(_ msg: @autoclosure () -> String) {
        #if DEBUG
        let message = msg()
        Logger(subsystem: "com.airprompt.widget", category: "dictation").debug("\(message, privacy: .private)")
        #endif
    }

    func startRecording() {
        wantsToRecord = true
        if isRecording || startingRecording {
            Self.log("startRecording dedup: isRecording=\(isRecording) startingRecording=\(startingRecording)")
            return
        }
        resetCleanGlow()
        cancelLocalCleanup()
        pasteTask?.cancel()
        cleanupNotice = nil
        fallbackReason = nil
        Self.log("startRecording called")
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
                self.cleanupNotice = "Enable Speech Recognition in System Settings > Privacy."
                return
            }
            let micOK: Bool
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: micOK = true
            case .notDetermined: micOK = await Self.requestMicAccess()
            default: micOK = false
            }
            guard micOK else {
                self.cleanupNotice = "Enable mic in System Settings > Privacy."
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
        cancelLocalCleanup()
        Self.log("beginRecognition")
        // Try current locale first (handles en-IN, etc.), fall back to en-US.
        let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        guard let recognizer else {
            Self.log("recognizer nil for locale \(Locale.current.identifier)")
            state = "error"
            cleanupNotice = "Speech recognizer unavailable for your locale."
            return
        }
        Self.log("recognizer locale=\(recognizer.locale.identifier) available=\(recognizer.isAvailable) onDevice=\(recognizer.supportsOnDeviceRecognition)")
        guard recognizer.isAvailable else {
            Self.log("recognizer unavailable — dictation likely disabled")
            state = "error"
            cleanupNotice = "Enable Dictation in System Settings > Keyboard, then try again."
            return
        }
        self.speechRecognizer = recognizer
        speechDeadline?.cancel()
        speechDeadline = nil
        isFinalizingSpeech = false

        recognitionGeneration += 1
        recognitionTask?.cancel()
        recognitionTask = nil

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        // Let Apple pick on-device vs server. Forcing on-device fails if the model
        // isn't downloaded for the user's locale.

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
            cleanupNotice = "No microphone input available."
            return
        }
        inputNode.removeTap(onBus: 0)
        audioTap.start(request)
        let meter = self.meter
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [audioTap, weak meter] buffer, _ in
            audioTap.append(buffer)
            let levels = WaveformLevels(buffer)
            DispatchQueue.main.async { [weak meter] in meter?.update(levels) }
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            state = "error"
            cleanupNotice = "Mic error: \(error.localizedDescription)"
            inputNode.removeTap(onBus: 0)
            audioTap.finish()
            return
        }

        // A fresh engine bound to a still-settling USB device reports start()
        // success but isRunning=false and never delivers buffers (the 44100→16000
        // format churn in the logs). Catch it now rather than waiting out the
        // 800ms watchdog; recoverEngine rebuilds after a settle delay.
        guard audioEngine.isRunning else {
            Self.log("engine isRunning=false right after start() (format=\(format)) — recovering")
            inputNode.removeTap(onBus: 0)
            audioTap.finish()
            recoverEngine(reason: "isRunning=false after start")
            return
        }

        if useChatGPT && clean == nil { prepared = PreparedCleanup() }
        isRecording = true
        dictation = Dictation()
        state = "receiving"
        liveText = "Listening…"

        startRecognitionTask(recognizer: recognizer, request: request)
        Self.log("recognitionTask installed, audioEngine.isRunning=\(audioEngine.isRunning), format=\(format)")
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
                if self.audioTap.count < 3 {
                    Self.log("WATCHDOG: input stalled — \(self.audioTap.count) buffer(s) in 800ms (engine.isRunning=\(self.audioEngine.isRunning))")
                    self.recoverEngine(reason: "input stalled (\(self.audioTap.count) buffers/800ms)")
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
            prepared = nil
            cleanupNotice = "Mic unresponsive. Toggle the mic again or restart the app."
            state = "error"
            finalizeRecording()
            return
        }
        prepared = nil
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
        recognitionGeneration += 1
        recognitionTask?.cancel()
        recognitionTask = nil
        audioTap.finish()
        isRecording = false
        let recovery = recognitionGeneration
        // Bluetooth headsets need ~1s to renegotiate from A2DP (output-only,
        // 44100) to HFP (mic, 16000) when input is requested; 0.3s rebuilt before
        // the switch finished and re-hit A2DP. Wait long enough for HFP to engage.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self, recovery == self.recognitionGeneration, !self.isRecording else { return }
            // The user may have released the button during the settle delay.
            guard self.wantsToRecord else {
                Self.log("WATCHDOG: recovery aborted — user released during settle delay")
                self.recoveryAttempts = 0
                return
            }
            let attempt = self.recoveryAttempts
            self.beginRecognition()
            // An input error can end recovery without scheduling another retry.
            if !self.isRecording && self.recoveryAttempts == attempt {
                self.updateMicCue(active: false)
            }
        }
    }

    // One sleeper per recording. Apple can finish and restart recognition
    // segments during a pause, so their lifetimes must not reset the clock.
    private func resetSilenceTimer() {
        silenceTask?.cancel()
        silenceTask = nil
        silenceDeadline = nil
        guard isRecording else { return }
        silenceDeadline = .now + silenceLimit
        silenceTask = Task { [weak self] in
            while let deadline = self?.silenceDeadline {
                do { try await Task.sleep(until: deadline, tolerance: .milliseconds(10), clock: .continuous) }
                catch { return }
                guard !Task.isCancelled, let self, self.isRecording else { return }
                guard self.silenceDeadline == deadline else { continue }
                // A speaker can resume just before the deadline. Give Speech
                // one bounded chance to report those words, even in a noisy room.
                if self.meter.levels != .quiet {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    guard !Task.isCancelled, self.isRecording else { return }
                    guard self.silenceDeadline == deadline else { continue }
                }
                self.stopRecording()
                return
            }
        }
    }

    func receiveSpeech(_ text: String?, taskEnded: Bool, fatalMessage: String?) {
        if dictation.update(text), isRecording {
            silenceDeadline = .now + silenceLimit
        }
        guard taskEnded else { return }
        dictation.commit()
        if isFinalizingSpeech || fatalMessage != nil {
            completeDictation(error: fatalMessage)
        } else if isRecording {
            restartRecognitionTask()
        }
    }

    private func startRecognitionTask(recognizer: SFSpeechRecognizer, request: SFSpeechAudioBufferRecognitionRequest) {
        recognitionGeneration += 1
        let generation = recognitionGeneration
        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let nsError = error as NSError?
            // Apple ends a recognition task with RECOVERABLE codes on a silence gap or
            // internal cancellation — most commonly "No speech detected" (1110)
            // the moment the user pauses. Treating those as fatal (the old
            // behavior) tore the whole session down on the first pause: the audio
            // engine stopped, the waveform froze,
            // and only the pre-pause segment survived.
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
                    guard let self, self.recognitionGeneration == generation else { return }
                    self.receiveSpeech(text, taskEnded: taskEnded, fatalMessage: fatalMessage)
                }
            }
        }
    }

    // Apple's recognitionTask ends after each isFinal (silence-triggered segment
    // break). Restart it with a fresh request so the user can keep talking; the
    // audio engine + tap stay running so we don't drop any frames.
    private func restartRecognitionTask() {
        guard isRecording, let recognizer = speechRecognizer else { return }
        recognitionGeneration += 1
        recognitionTask?.cancel()
        recognitionTask = nil
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        audioTap.replace(request)
        startRecognitionTask(recognizer: recognizer, request: request)
    }

    func stopRecording() {
        wantsToRecord = false
        guard isRecording else {
            // A user can stop during the one-second input recovery delay.
            updateMicCue(active: false)
            return
        }
        isFinalizingSpeech = true
        audioEngine.stop()
        audioTap.finish()
        isRecording = false
        // Some locales never issue a final result after endAudio(). Accept
        // the latest partial rather than losing the recording indefinitely.
        let generation = recognitionGeneration
        speechDeadline = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
            guard let self, self.recognitionGeneration == generation, self.isFinalizingSpeech else { return }
            self.completeDictation(error: nil)
        }
    }

    private func completeDictation(error: String?) {
        let text = dictation.text
        finalizeRecording()
        if text.isEmpty {
            prepared = nil
            cleanupNotice = error ?? "No speech detected. Check the selected input device."
        } else {
            sendTranscript(text: text)
        }
    }

    private func finalizeRecording() {
        isFinalizingSpeech = false
        speechDeadline?.cancel()
        speechDeadline = nil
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
        audioTap.finish()
        recognitionGeneration += 1
        recognitionTask?.finish()
        recognitionTask = nil
        recoveryAttempts = 0
        isRecording = false
        bufferWatchdog?.invalidate()
        bufferWatchdog = nil
        lastFinalizeTime = ProcessInfo.processInfo.systemUptime
        if state == "receiving" { state = "idle" }
        Self.log("recording finalized")
    }

    private func beginProcessing() {
        resetCleanGlow()
        isProcessing = true
        processingWatchdog?.invalidate()
        processingWatchdog = Timer.scheduledTimer(withTimeInterval: Self.processingTimeout, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isProcessing else { return }
                Self.log("processing watchdog fired — no final within \(Int(Self.processingTimeout))s")
                self.pendingTranscript = nil
                self.processingWatchdog = nil
                self.isProcessing = false
                self.state = "error"
                // Cleaning timed out — fall back to the raw transcript so AI-copy
                // and auto-paste still have usable text.
                if self.lastText.isEmpty { self.lastText = self.lastRawText }
                self.liveText = "No response from the Air Prompt server. Raw transcript copied to clipboard."
            }
        }
    }

    private func endProcessing() {
        processingWatchdog?.invalidate()
        processingWatchdog = nil
        isProcessing = false
    }

    func cancelLocalCleanup() {
        prepared = nil
        cleanupDeadline?.cancel()
        cleanupDeadline = nil
        guard let cleanupTask else { return }
        cleanupTask.cancel()
        self.cleanupTask = nil
        endProcessing()
    }

    private func cleanWithChatGPT(_ transcript: String) {
        let session = prepared
        cancelLocalCleanup()
        processingWatchdog?.invalidate()
        isProcessing = true
        let target = previousApp?.processIdentifier
        let clipboard = output.revision
        let finish: @MainActor (String?, ChatGPTCleaner.Failure?) -> Void = { [weak self] result, error in
            guard let self, self.cleanupTask != nil else { return }
            self.cancelLocalCleanup()
            let cleaned = result?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            self.lastText = cleaned
            self.fallbackReason = cleaned.isEmpty ? (error ?? .invalidResponse).fallbackReason : nil
            // Do not paste into a different app, or overwrite something copied
            // while waiting. Both buttons keep their original meanings.
            guard self.output.revision == clipboard, target == self.previousApp?.processIdentifier else {
                self.cleanupNotice = cleaned.isEmpty ? "Raw text ready on the plain clipboard." : "Cleaned text ready on the sparkle button."
                return
            }
            if cleaned.isEmpty {
                self.pasteText(transcript, alreadyCopied: true)
            } else {
                self.triggerCleanGlow()
                self.pasteText(cleaned)
            }
        }
        // Race the whole operation (including login and subprocess shutdown)
        // against a UI deadline. Only one result may claim this dictation.
        cleanupTask = Task { [clean] in
            do {
                let result: String
                if let clean { result = try await clean(transcript) }
                else if let session { result = try await session.clean(transcript) }
                else { result = try await ChatGPTCleaner().clean(transcript) }
                guard !Task.isCancelled else { return }
                finish(result, nil)
            } catch {
                guard !Task.isCancelled else { return }
                finish(nil, error as? ChatGPTCleaner.Failure ?? .failed)
            }
        }
        cleanupDeadline = Task { [cleanupLimit] in
            do { try await Task.sleep(for: cleanupLimit) } catch { return }
            guard !Task.isCancelled else { return }
            finish(nil, .timeout)
        }
    }

    func sendTranscript(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // Always copy raw transcript to clipboard immediately, before any network
        // work — if the cleanup round-trip fails the user still has their text.
        resetCleanGlow()
        output.copy(trimmed)
        fallbackReason = nil
        // Hold ONLY the raw transcript here (raw-copy button + fallback source).
        // lastText is left empty on purpose — it stays cleared until the AI-cleaned
        // `final` arrives (or a fallback fills it from lastRawText), so the AI-copy
        // button doesn't activate while the spinner is still running.
        lastText = ""
        self.lastRawText = trimmed
        cleanupNotice = nil
        if useChatGPT {
            cleanWithChatGPT(trimmed)
            return
        }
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
        // transcript vanishes, leaving the spinner stuck until the processing watchdog.
        Self.log("socket stale (state=\(socket?.state.rawValue ?? -1), sinceRecv=\(String(format: "%.1f", ProcessInfo.processInfo.systemUptime - lastRecvAt))s) — reconnecting before send")
        pendingTranscript = trimmed
        socket?.cancel()
        socket = nil
        connect()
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
                    // Send failed — fall back to the raw transcript so AI-copy and
                    // auto-paste still have usable text.
                    if self.lastText.isEmpty { self.lastText = self.lastRawText }
                    self.liveText = "Couldn't reach the Air Prompt server. Raw transcript copied to clipboard."
                }
            }
        }
    }

    private func receive() {
        guard let source = socket else { return }
        source.receive { [weak self, weak source] result in
            Task { @MainActor in
                guard let self, let source, source === self.socket else { return }
                switch result {
                case .failure(let err):
                    Self.log("receive failure: \(err.localizedDescription)")
                    self.scheduleReconnect()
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
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else { return }
        // Any inbound frame (pong included) is proof the socket is alive.
        self.lastRecvAt = ProcessInfo.processInfo.systemUptime
        switch type {
        case "session_created", "session":
            backendReady = true
            reconnectDelay.reset()
            flushPendingTranscript()
        case "paired":
            if state != "error" { state = "ready" }
        case "state":
            guard cleanupTask == nil else { return }
            let newState = json["value"] as? String ?? self.state
            self.state = newState
            if newState == "processing" {
                self.beginProcessing()
            } else {
                self.endProcessing()
            }
        case "partial":
            self.liveText = json["text"] as? String ?? self.liveText
        case "error":
            guard cleanupTask == nil else { return }
            self.state = "error"
            self.endProcessing()
            let message = json["message"] as? String ?? ""
            self.liveText = message.isEmpty ? self.liveText : message
        case "final":
            cancelLocalCleanup()
            let rawValue = json["text"] as? String ?? ""
            // Fallback (empty/failed cleanup): use the raw transcript so AI-copy
            // and auto-paste still land usable text.
            let value = rawValue.isEmpty ? self.lastRawText : rawValue
            let replayed = json["replayed"] as? Bool ?? false
            self.endProcessing()
            if replayed {
                self.lastText = value
                self.state = "ready"
            } else {
                self.liveText = value
                self.lastText = value
                self.pasteText(value)
                if rawValue.isEmpty || json["fallback"] as? Bool == true {
                    self.resetCleanGlow()
                } else {
                    self.triggerCleanGlow()
                }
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
}
