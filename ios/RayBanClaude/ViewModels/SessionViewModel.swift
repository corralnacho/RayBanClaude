import Foundation
import Combine
import SwiftUI
import UIKit
import MWDATCore

enum SessionState: String {
    case disconnected = "Sin conexión"
    case idle = "Lista"
    case standby = "Decí \"Hey Claude\""
    case listening = "Escuchando"
    case thinking = "Pensando"
    case speaking = "Hablando"
}

/// Which route a question is currently taking to Claude
enum Route: Equatable {
    /// Claude Code on the PC
    case pc
    /// PC not reachable
    case none
}

@MainActor
final class SessionViewModel: ObservableObject {
    @Published private(set) var state: SessionState = .disconnected
    @Published private(set) var transcript: [TranscriptMessage] = []
    @Published private(set) var currentTranscription: String = ""
    @Published private(set) var isConnected: Bool = false
    @Published private(set) var isProcessing: Bool = false {
        didSet { if isProcessing != oldValue { setThinkingSound(isProcessing) } }
    }
    @Published var errorMessage: String?
    @Published var notice: String?

    @Published var config: ClaudeConfig {
        didSet {
            guard config != oldValue else { return }
            applyConfig()
            config.save()
            if config.wakeWordEnabled != oldValue.wakeWordEnabled, state == .idle || state == .standby { goIdle() }
            if config.memoryEnabled != oldValue.memoryEnabled { syncMemory() }
        }
    }

    /// Connected via Tailscale (away) instead of the home Wi-Fi
    @Published private(set) var viaTailscale = false

    @Published var activeFrameSource: FrameSourceType = .iPhone {
        didSet { if activeFrameSource != oldValue { switchFrameSource() } }
    }
    @Published private(set) var frameSourceStatus: FrameSourceStatus = .disconnected

    /// Pairing from QR code – waiting for confirmation
    @Published var pendingPairing: PairingRequest?
    /// Read-back of a risky action – waiting for the spoken "confirm" (anything else is a no)
    @Published private(set) var pendingPermission: PermissionRequest?

    /// Live watching: frames are sampled and sent to Claude until it is stopped or times out
    @Published private(set) var isWatching = false
    @Published private(set) var watchGoal: String?
    /// Interval, timeout and resolution as configured on the PC
    @Published private(set) var watchSettings = WatchSettings()

    /// Live mode: the camera stays on and every question goes out with the current image
    @Published private(set) var isLive = false
    /// Photos taken in advance for the next question ("sumá otra foto")
    @Published private(set) var collectedPhotos: [Data] = []
    /// The microphone button is held down
    @Published private(set) var isHolding = false
    /// The connection dropped a moment ago – the app reconnects quietly and keeps listening
    @Published private(set) var isReconnecting = false
    /// The last connection drops with time and reason (Settings → Registro de cortes)
    @Published private(set) var dropLog: [String] = UserDefaults.standard.stringArray(forKey: SessionViewModel.dropLogKey) ?? []

    @Published var codeToast: DetectedCode?

    let modeManager = ModeManager()
    let bridge: ClaudeBridge
    let speechManager = SpeechManager()
    let cameraManager = CameraManager()
    let rayBanManager = RayBanManager()
    let phoneActions = PhoneActionHandler()
    let chess = ChessCoach()
    /// What Claude remembers about you – in demo mode only in memory
    let memory = MemoryStore(persistent: !DemoMode.isActive)

    private var cancellables = Set<AnyCancellable>()
    private var watchdog: Task<Void, Never>?
    private var watchTask: Task<Void, Never>?
    private var liveTask: Task<Void, Never>?
    private var offlineTask: Task<Void, Never>?
    private var droppedAt: Date?
    private var lastFailure = ""
    private var hasBeenConnected = false
    /// A drop shorter than this is not mentioned at all
    private static let offlineGrace: TimeInterval = 15
    private static let dropLogKey = "RayBanClaude_DropLog"
    private static let maxDropLog = 30
    /// Live mode switches itself off after this time (battery, heat)
    private static let liveLimit: TimeInterval = 600
    /// WhatsApp has the glasses: the app keeps its hands off microphone and camera until it is opened again
    private var isInVideoCall = false
    /// iOS may first ask "Open WhatsApp?" – the call only counts as over after the app was really left
    private var leftForVideoCall = false
    /// Listening to the button kept the camera from working in this game – then rather pictures than the button
    private var chessLeavesButtonAlone = false
    /// Claude's last answer, for "repetí"
    private var lastAnswer = ""
    /// After a voice sample or a notice the app does not listen for a follow-up
    private var skipsFollowUp = false
    private var thinkingTask: Task<Void, Never>?
    /// So long an answer may take before the soft tone starts, and so long until the next one
    private static let thinkingDelay: TimeInterval = 5
    private static let thinkingPause: TimeInterval = 6
    /// The battery of the glasses is mentioned once per level, and again only after charging
    private static let lowBatteryLevels = [12, 20]
    private static let chargedBattery = 30
    private var warnedBatteryLevel = Int.max
    /// How long a notice waits for a quiet moment
    private static let quietLimit: TimeInterval = 300
    static let maxPhotos = 3
    /// Photos taken in advance are forgotten after this time
    private static let collectedValidity: TimeInterval = 300
    private var collectedAt = Date.distantPast
    /// When Claude last got a photo with a question – "traducilo" right after that is about this photo
    private var askedWithPhotoAt = Date.distantPast
    private static let sameImageValidity: TimeInterval = 120
    /// Fingerprint of the watch frame sent last – frames that barely differ are skipped
    private var lastWatchSignature: [UInt8]?
    /// While watching through the glasses: time with the camera off between two photos, to listen and to speak
    private static let watchPause: TimeInterval = 4
    /// "PC unreachable" was already said for the current outage
    private var announcedUnreachable = false
    static let unreachableAnnouncement = "Perdí la conexión con la PC."
    /// The photo Claude received last (for "Take a photo" → save to the photo library)
    private var lastPhoto: (data: Data, date: Date)?
    /// For this long the last photo still counts as "the photo from just now"
    private let lastPhotoValidity: TimeInterval = 120
    /// Without a delivery confirmation, a message counts as lost after this time
    private let ackTimeout: UInt64 = 10_000_000_000
    /// Without a reply from Claude, "Thinking" ends after this time
    private let replyTimeout: UInt64 = 180_000_000_000
    /// After the double tap, wait this long for the question (as after "Hey Claude")
    private let gestureListenTimeout: TimeInterval = 7
    /// After a read-back, wait this long for "confirm"
    private let confirmListenTimeout: TimeInterval = 12
    /// Question for the capture button – `VisionIntent` recognizes from it that a photo is needed
    static let gesturePhotoQuestion = "¿Qué ves?"

    init(config: ClaudeConfig = ClaudeConfig.load()) {
        self.config = config
        self.bridge = ClaudeBridge(config: config)
        applyConfig()
        setupBindings()
        setupBridgeCallbacks()
        setupSpeechCallbacks()
        setupPhoneActions()
        setupChess()
        memory.onChange = { [weak self] in self?.syncMemory() }
        if DemoMode.isActive {
            loadDemo()
        } else {
            rayBanManager.startMonitoringRegistration()
            // The glasses take priority: if paired, they are the camera (iPhone only as a fallback)
            if rayBanManager.isRegistered { activeFrameSource = .rayBan }
        }
    }

    /// Sample conversation for screenshots (`-demo`): nothing is started or sent
    private func loadDemo() {
        activeFrameSource = .rayBan
        isConnected = true
        frameSourceStatus = .connected
        modeManager.setActiveMode(DemoMode.showSuggestions ? VisionMode.study : VisionMode.general)
        transcript = [
            TranscriptMessage(role: .user, text: "Poné un temporizador de diez minutos."),
            TranscriptMessage(role: .system, text: "📱 Temporizador de 10 min"),
            TranscriptMessage(role: .assistant, text: "Listo, te aviso en diez minutos."),
            TranscriptMessage(role: .user, text: "¿Qué dice el pizarrón?"),
            TranscriptMessage(role: .system, text: "📸 Foto enviada"),
            TranscriptMessage(role: .assistant, text: "La prueba de química es el viernes. Entra nomenclatura de hidrocarburos."),
        ]
        var confirmation: ActionConfirmation?
        if DemoMode.showConfirmation {
            transcript.append(TranscriptMessage(role: .user, text: "Llamá a mamá."))
            confirmation = ActionConfirmation(kind: .call, title: "¿Llamar a mamá?",
                                              options: [.init(label: "Mamá (celular)", value: "+5490000000000")])
        }
        if DemoMode.showConfirmation { phoneActions.showDemo(timerLabel: "Fideos", seconds: 9 * 60 + 41, confirmation: confirmation) }
        memory.loadDemo(["Toma mate amargo", "Está aprendiendo inglés"])
        state = .standby
        if DemoMode.showSuggestions { transcript = [] }
        if DemoMode.showListening {
            state = .listening
            currentTranscription = "¿Cómo se nombra este hidrocarburo"
        }
        if DemoMode.showChess {
            chess.showDemo()
            config.chessHints = DemoMode.showHints
            chess.hintsOnly = DemoMode.showHints
        }
        if DemoMode.showPhoto { rayBanManager.showDemoPhoto() }
    }

    // MARK: - Setup

    private func applyConfig() {
        bridge.updateConfig(config)
        speechManager.setLanguage(modeManager.activeMode.speechLanguage ?? config.speechLanguage)
        speechManager.voiceIdentifier = config.voiceIdentifier
        speechManager.voiceRate = Float(config.voiceRate)
        speechManager.setPauseThreshold(config.speechPauseThreshold)
        speechManager.wakeWordEnabled = config.wakeWordEnabled
        // Talking by button means: microphone only while the user speaks – so no listening for "stop" either
        speechManager.bargeInEnabled = config.wakeWordEnabled
        chess.hintsOnly = config.chessHints
        config.appearance.apply()
        phoneActions.memory = config.memoryEnabled ? memory : nil
        cameraManager.configure(frameInterval: config.videoFrameInterval, jpegQuality: config.videoJPEGQuality)
        rayBanManager.configure(frameInterval: config.videoFrameInterval, jpegQuality: config.videoJPEGQuality)
        rayBanManager.gesturesEnabled = config.glassesGestures || (chess.isRunning && !chessLeavesButtonAlone)
    }

    private func setupBindings() {
        // Pass mode and action changes on to the UI. The glasses are deliberately
        // NOT passed on – otherwise every video frame would recompute the whole UI.
        [modeManager.objectWillChange, phoneActions.objectWillChange, memory.objectWillChange, chess.objectWillChange].forEach { publisher in
            publisher.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        }

        // The English mode listens in English – switch the recognition together with the mode
        modeManager.$activeMode
            .dropFirst()
            .sink { [weak self] mode in
                guard let self else { return }
                self.speechManager.setLanguage(mode.speechLanguage ?? self.config.speechLanguage)
                if self.state == .standby { self.speechManager.enterStandby() }
            }
            .store(in: &cancellables)

        bridge.$state
            .sink { [weak self] state in self?.bridgeStateChanged(state) }
            .store(in: &cancellables)

        bridge.$isRemote
            .sink { [weak self] remote in self?.viaTailscale = remote }
            .store(in: &cancellables)

        // Glasses paired later → use the glasses from now on
        rayBanManager.$isRegistered
            .removeDuplicates()
            .dropFirst()
            .filter { $0 }
            .sink { [weak self] _ in self?.activeFrameSource = .rayBan }
            .store(in: &cancellables)

        rayBanManager.$connectionStatus
            .sink { [weak self] status in
                guard let self, self.activeFrameSource == .rayBan else { return }
                self.frameSourceStatus = status
            }
            .store(in: &cancellables)

        rayBanManager.$batteryLevel
            .compactMap { $0 }
            .removeDuplicates()
            .sink { [weak self] level in self?.batteryChanged(to: level) }
            .store(in: &cancellables)

        // Touchpad and capture button of the glasses (like Meta AI)
        rayBanManager.onGesture = { [weak self] gesture in self?.handleGlassesGesture(gesture) }

        cameraManager.$connectionStatus
            .sink { [weak self] status in
                guard let self, self.activeFrameSource == .iPhone else { return }
                self.frameSourceStatus = status
            }
            .store(in: &cancellables)

        speechManager.$transcribedText
            .sink { [weak self] text in
                guard let self else { return }
                self.currentTranscription = text
                // Wake the camera while the question is still being spoken ("What does it say on the …") – saves waiting time.
                // Only on the words themselves: in live mode the very first word would do it, and the stream takes
                // bandwidth from the microphone while the user is still talking.
                if self.speechManager.listenMode == .command, VisionIntent.needsImage(text) {
                    self.activeSource.prepareCapture()
                }
            }
            .store(in: &cancellables)

        cameraManager.$lastDetectedCode
            .compactMap { $0 }
            .sink { [weak self] code in self?.handleDetectedCode(code) }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .audioInterruptionBegan)
            .sink { [weak self] _ in
                self?.speechManager.stopListening()
                self?.speechManager.stopSpeaking()
                if self?.isConnected == true { self?.state = .idle }
            }
            .store(in: &cancellables)

        // "Hablar con Claude" from the Shortcuts app, the action button …
        NotificationCenter.default.publisher(for: TalkRequest.name)
            .sink { [weak self] _ in self?.listenNow() }
            .store(in: &cancellables)

        // After a call or similar, listen for the wake word again
        NotificationCenter.default.publisher(for: .audioInterruptionEnded)
            .sink { [weak self] _ in self?.goIdle() }
            .store(in: &cancellables)
    }

    private func bridgeStateChanged(_ bridgeState: ClaudeBridge.ConnectionState) {
        isConnected = bridgeState == .connected
        switch bridgeState {
        case .connected:
            hasBeenConnected = true
            endDrop()
            errorMessage = nil
            announcedUnreachable = false
        case .failed(let message):
            lastFailure = message
            // A wrong token does not heal by waiting
            if bridge.needsPairing {
                endDrop()
                showOffline()
            } else if hasBeenConnected, droppedAt == nil {
                beginDrop(reason: message)
            } else if !isReconnecting {
                showOffline()
            }
        case .connecting:
            if hasBeenConnected, droppedAt == nil {
                beginDrop(reason: "Cambio de red")
            } else if !isReconnecting {
                connectionDown()
            }
        case .disconnected:
            hasBeenConnected = false
            endDrop()
            connectionDown()
        }
    }

    /// The connection is gone. Most drops last a second or two (change of network, Tailscale), so the microphone
    /// stays on and nothing is said; only when it lasts longer does the app speak up.
    private func beginDrop(reason: String) {
        droppedAt = Date()
        isReconnecting = true
        appendToDropLog("\(Self.dropTime(Date())) · \(reason.split(separator: "\n").first.map(String.init) ?? reason)")
        offlineTask?.cancel()
        offlineTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.offlineGrace * 1_000_000_000))
            guard !Task.isCancelled, let self, !self.isConnected else { return }
            self.isReconnecting = false
            self.showOffline()
        }
    }

    private func endDrop() {
        offlineTask?.cancel()
        offlineTask = nil
        isReconnecting = false
        guard let since = droppedAt else { return }
        droppedAt = nil
        if isConnected { appendToDropLog("\(Self.dropTime(Date())) · Volvió en \(max(1, Int(Date().timeIntervalSince(since)))) s") }
    }

    private func showOffline() {
        errorMessage = lastFailure.isEmpty ? "Sin conexión con la PC" : lastFailure
        connectionDown()
        // Never fail silently: say it once per outage (the app keeps retrying on its own)
        guard !announcedUnreachable else { return }
        announcedUnreachable = true
        announce(Self.unreachableAnnouncement)
    }

    private func appendToDropLog(_ line: String) {
        dropLog = Array((dropLog + [line]).suffix(Self.maxDropLog))
        UserDefaults.standard.set(dropLog, forKey: Self.dropLogKey)
    }

    func clearDropLog() {
        dropLog = []
        UserDefaults.standard.removeObject(forKey: Self.dropLogKey)
    }

    private static func dropTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd/MM HH:mm:ss"
        return formatter.string(from: date)
    }

    private func connectionDown() {
        finishProcessing()
        pendingPermission = nil
        if isWatching { endWatching(reason: "sin conexión") }
        setLive(false)
        guard state != .disconnected else { return }
        speechManager.releaseMicrophone()
        state = .disconnected
    }

    private func setupBridgeCallbacks() {
        bridge.onConnected = { [weak self] in
            guard let self else { return }
            try? AudioSessionManager.shared.configureForVoiceChat()
            self.syncMemory() // Claude on the PC gets the memory list with the first message
            if !self.activeSource.isRunning { self.startActiveFrameSource() }
            // After a short drop the user may be in the middle of a sentence – don't cut it off
            if self.speechManager.listenMode == nil || self.state == .disconnected { self.goIdle() }
            if TalkRequest.isOpen { self.listenNow() }
        }
        bridge.onMemory = { [weak self] op, items in self?.applyMemoryFromPC(op: op, items: items) }
        bridge.onReply = { [weak self] reply in self?.handleReply(reply) }
        bridge.onEdit = { [weak self] id, text in
            guard let self, let index = self.transcript.firstIndex(where: { $0.id == id }) else { return }
            self.transcript[index].text = text
        }
        bridge.onAck = { [weak self] id in
            guard let self, let index = self.transcript.firstIndex(where: { $0.id == id }), !self.transcript[index].delivered else { return }
            self.transcript[index].delivered = true
            self.armWatchdog(replyTimeout: true)
        }
        bridge.onPhotoProgress = { [weak self] text in self?.photoNote("⚠️ \(text)") }
        bridge.onCaptureRequest = { [weak self] id, reason in
            Task { await self?.handleCaptureRequest(id: id, reason: reason) }
        }
        bridge.onPermissionRequest = { [weak self] request in self?.handlePermissionRequest(request) }
        bridge.onPermissionResolved = { [weak self] id in
            if self?.pendingPermission?.id == id { self?.pendingPermission = nil }
        }
        bridge.onPhoneAction = { [weak self] action in
            Task { await self?.handlePhoneAction(action) }
        }
        bridge.onServerError = { [weak self] message in
            self?.errorMessage = message
            self?.finishProcessing()
        }
        bridge.onWatch = { [weak self] update in self?.applyWatch(update) }
        bridge.onChess = { [weak self] event in self?.handleChess(event) }
    }

    private func setupSpeechCallbacks() {
        speechManager.onSpeechPause = { [weak self] text in
            Task { await self?.handleUserSpeech(text) }
        }
        // "Stop" while Claude was speaking: quiet at once – and an open read-back counts as answered with no
        speechManager.onBargeInStop = { [weak self] in
            guard let self else { return }
            let open = self.pendingPermission
            self.dismissOpenAction()
            self.state = self.restingState
            self.goIdle()
            if let open { Task { await self.answerPermission(open, allow: false) } }
        }
        speechManager.onWakeWord = { [weak self] in
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            self?.state = .listening
        }
        speechManager.onSpeechFinished = { [weak self] in
            guard let self, self.state == .speaking else { return }
            if self.skipsFollowUp {
                self.skipsFollowUp = false
                self.state = self.restingState
                self.goIdle()
                return
            }
            // A read-back is open: listen for "confirm", whatever the follow-up setting says
            if self.awaitsConfirmation {
                self.startListening(noSpeechTimeout: self.confirmListenTimeout)
            } else if self.config.autoListen && self.canTalk {
                // Wait briefly for a follow-up – with the wake word, return to standby afterwards
                self.startListening(noSpeechTimeout: self.config.followUpSeconds)
            } else {
                self.goIdle()
            }
        }
        // Listening ended without a command (silence, error) → back to standby
        speechManager.onListeningStopped = { [weak self] _ in
            guard let self, self.state == .listening else { return }
            self.goIdle()
        }
    }

    private func setupPhoneActions() {
        phoneActions.latestPhoto = { [weak self] in
            guard let self else { return nil }
            if let recent = self.lastPhoto, Date().timeIntervalSince(recent.date) < self.lastPhotoValidity {
                return recent.data
            }
            return await self.takePhoto()
        }
        phoneActions.onTimerFired = { [weak self] timer in
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            let text = timer.isAlarm ? "Alarma: \(timer.label)." : "Terminó el temporizador \(timer.label)."
            self?.transcript.append(TranscriptMessage(role: .system, text: "⏱ \(text)"))
            self?.speak(text)
        }
    }

    /// PC connected → PC; otherwise nothing (there is no route without your own PC)
    var route: Route { isConnected || isReconnecting ? .pc : .none }

    /// Can a question be asked right now?
    var canTalk: Bool { route != .none }

    /// Resting state without active recording: with wake word "Say Hey Claude", otherwise "Ready"
    private var restingState: SessionState {
        guard canTalk else { return .disconnected }
        return config.wakeWordEnabled && !chess.isRunning && !isInVideoCall ? .standby : .idle
    }

    /// Back to the resting state – with the wake word, the app listens for "Hey Claude" again.
    func goIdle() {
        guard !speechManager.isSpeaking, !DemoMode.isActive else { return }
        // While a chess game is followed or WhatsApp has the glasses, the microphone stays off
        if canTalk && config.wakeWordEnabled && !chess.isRunning && !isInVideoCall {
            speechManager.enterStandby()
        } else {
            speechManager.releaseMicrophone() // without the wake word nobody needs the microphone
        }
        state = isProcessing ? .thinking : restingState
    }

    // MARK: - Foreground / Background

    /// Locked or in your pocket: with pocket mode the app keeps listening through the glasses
    /// (background audio), otherwise it releases the microphone. Back in the foreground it resumes.
    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .background:
            leftForVideoCall = isInVideoCall
            // Without the wake word nothing keeps the app awake in the background, so the glasses are released cleanly
            if !config.listenWhenLocked || !config.wakeWordEnabled {
                setLive(false)
                speechManager.releaseMicrophone()
                // End the glasses session cleanly before the app is suspended – otherwise the glasses can get stuck
                rayBanManager.releaseCamera()
                if state == .standby || state == .listening { state = .idle }
            }
        case .active:
            if leftForVideoCall {
                leftForVideoCall = false
                isInVideoCall = false
            }
            guard !isInVideoCall else { return }
            Task { await phoneActions.refreshTimers() }
            // If the glasses were released before suspending, the gestures come back now
            if activeFrameSource == .rayBan, canTalk { rayBanManager.restoreGestureSession() }
            if !speechManager.isSpeaking, !speechManager.isListening, state != .disconnected { goIdle() }
        default:
            break
        }
    }

    // MARK: - Connection

    func connect() async {
        errorMessage = nil
        guard config.isConfigured else {
            errorMessage = "Todavía no está vinculada. Escaneá el código QR del panel de la PC"
            return
        }
        await bridge.connect()
    }

    func disconnect() {
        if isWatching { endWatching(reason: "sin conexión") }
        setLive(false)
        stopChess(withReview: false)
        speechManager.releaseMicrophone()
        speechManager.stopSpeaking()
        cameraManager.stop()
        rayBanManager.stop()
        bridge.disconnect()
        frameSourceStatus = .disconnected
        state = .disconnected
    }

    /// Links into the app: pairing (`raybanclaude://pair?…`) or callback from the Meta AI app.
    func handleIncomingURL(_ url: URL) {
        if let pairing = PairingRequest(url: url) {
            pendingPairing = pairing
            return
        }
        if url.host == Self.talkURLHost {
            TalkRequest.make()
            return
        }
        guard URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .contains(where: { $0.name == "metaWearablesAction" }) == true else {
            if url.host == PairingRequest.urlHost {
                errorMessage = "El código QR no sirve. Generá uno nuevo en el panel de la PC"
            }
            return
        }
        Task {
            do {
                _ = try await Wearables.shared.handleUrl(url)
            } catch {
                errorMessage = "Falló la vuelta desde Meta AI: \(error.localizedDescription)"
            }
        }
    }

    func confirmPairing() {
        guard let pairing = pendingPairing else { return }
        pendingPairing = nil
        var updated = config
        updated.gatewayHost = pairing.host
        updated.remoteHost = pairing.remote ?? ""
        updated.gatewayPort = pairing.port
        updated.channelToken = pairing.token
        config = updated
        notice = "Vinculada con \(pairing.host)"
        Task { await connect() }
    }

    func connectGlasses() async {
        await rayBanManager.register()
    }

    // MARK: - Frame source

    private func switchFrameSource() {
        cameraManager.stop()
        rayBanManager.stop()
        frameSourceStatus = .disconnected
        if canTalk { startActiveFrameSource() }
    }

    private func startActiveFrameSource() {
        do {
            switch activeFrameSource {
            case .iPhone: try cameraManager.start()
            case .rayBan: try rayBanManager.start()
            }
        } catch {
            frameSourceStatus = .error(error.localizedDescription)
            errorMessage = error.localizedDescription
        }
    }

    private var activeSource: any FrameSource {
        switch activeFrameSource {
        case .iPhone: return cameraManager
        case .rayBan: return rayBanManager
        }
    }

    // MARK: - QR codes / barcodes

    private func handleDetectedCode(_ code: DetectedCode) {
        if modeManager.activeMode.id == VisionMode.qrScanner.id {
            Task { await sendText("Escaneé un código \(code.typeLabel): \(code.value). ¿Qué es?") }
            return
        }
        codeToast = code
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if self?.codeToast?.timestamp == code.timestamp { self?.codeToast = nil }
        }
    }

    func sendCodeToChat(_ code: DetectedCode) {
        codeToast = nil
        Task { await sendText("Escaneé un código \(code.typeLabel): \(code.value). ¿Qué es?") }
    }

    func copyCodeToClipboard(_ code: DetectedCode) {
        UIPasteboard.general.string = code.value
        codeToast = nil
        notice = "Copiado"
    }

    // MARK: - Speech

    /// Microphone button: listen immediately in standby or idle, cancel while listening
    func toggleListening() {
        if speechManager.listenMode == .command {
            speechManager.stopListening()
            goIdle()
        } else if !refusesNewQuestion() {
            startListening()
        }
    }

    /// While Claude works on an answer a new question would be lost – but a "confirmo" must always get through
    private func refusesNewQuestion() -> Bool {
        guard isProcessing, !awaitsConfirmation else { return false }
        notice = "Claude todavía está respondiendo"
        return true
    }

    /// Push-to-talk: listens as long as the button is held, whatever pauses the user makes
    func beginHold() {
        guard canTalk, !DemoMode.isActive, !refusesNewQuestion() else { return }
        speechManager.stopSpeaking()
        do {
            try speechManager.startHeldListening()
            // Only now is the microphone really open: the sound says "talk" without looking at the screen
            if !config.isSilent { Chime.shared.play() }
            isHolding = true
            state = .listening
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            goIdle()
        }
    }

    func endHold() {
        guard isHolding else { return }
        isHolding = false
        speechManager.endHeldListening()
    }

    func startListening(noSpeechTimeout: TimeInterval? = nil) {
        do {
            try speechManager.startListening(mode: .command, noSpeechTimeout: noSpeechTimeout)
            state = .listening
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            goIdle()
        }
    }

    /// raybanclaude://talk does the same as the shortcut
    private static let talkURLHost = "talk"

    /// The shortcut opened the app to talk: listen right away, or as soon as the PC is connected
    private func listenNow() {
        guard canTalk, !DemoMode.isActive else { return }
        TalkRequest.done()
        isInVideoCall = false
        speechManager.stopSpeaking()
        Chime.shared.play()
        startListening(noSpeechTimeout: gestureListenTimeout)
    }

    func interruptSpeaking() {
        speechManager.stopSpeaking()
        state = restingState
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.startListening()
        }
    }

    // MARK: - Glasses gestures

    /// Like Meta AI: double tap → listen immediately (no wake word, even in the middle of an answer),
    /// capture button → photo and "What do you see?", back → cancel.
    private func handleGlassesGesture(_ gesture: GlassesGesture) {
        guard activeFrameSource == .rayBan else { return }
        guard canTalk else {
            notice = "Sin conexión con la PC"
            return
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        switch gesture {
        case .listen:
            speechManager.stopSpeaking()
            Chime.shared.play()
            startListening(noSpeechTimeout: gestureListenTimeout)
        case .photo where chess.isRunning:
            chess.press()
        case .photo:
            speechManager.stopSpeaking()
            rayBanManager.prepareCapture() // Wake the camera before the question goes out
            Task { await sendText(Self.gesturePhotoQuestion) }
        case .cancel:
            speechManager.stopSpeaking()
            speechManager.stopListening()
            goIdle()
        }
    }

    // MARK: - Sending

    func sendText(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        await handleUserSpeech(trimmed)
    }

    private func handleUserSpeech(_ text: String) async {
        // Open read-back? Then only the word "confirm" on its own lets it through – anything else is a no.
        if let request = pendingPermission {
            await answerPermission(request, allow: ConfirmWord.matches(text, word: bridge.confirmWord))
            goIdle()
            return
        }
        if let confirmation = phoneActions.confirmation {
            if confirmation.options.count == 1, ConfirmWord.matches(text, word: bridge.confirmWord) {
                confirmAction(confirmation.options[0])
            } else {
                dismissAction()
            }
            goIdle()
            return
        }
        // Commands the app handles itself: "stop", "start watching …", "stop watching"
        if let command = VoiceCommand.parse(text), isKnown(command) {
            currentTranscription = ""
            await run(command)
            return
        }
        guard !isProcessing else {
            notice = "Claude todavía está respondiendo"
            goIdle()
            return
        }
        // During a short drop the question is kept and sent when the connection is back
        guard canTalk else {
            errorMessage = "Sin conexión con la PC"
            announce(Self.unreachableAnnouncement)
            return
        }

        let id = "ios-\(UUID().uuidString.prefix(8))"
        transcript.append(TranscriptMessage(id: id, role: .user, text: text, delivered: false))
        currentTranscription = ""
        isProcessing = true
        errorMessage = nil
        goIdle() // while Claude is thinking, the app keeps responding to "Hey Claude"
        // Like Meta AI: photo only if the question needs one – otherwise the camera stays off
        let collected = takeCollectedPhotos()
        let photos = collected.isEmpty ? await newPhoto(for: text) : collected
        do {
            let message = ClaudeBridge.Outgoing(id: id, text: text, source: activeFrameSource, mode: modeManager.activeMode,
                                                image: photos.first, moreImages: Array(photos.dropFirst()))
            if !photos.isEmpty {
                try await deliverPhoto(message)
                askedWithPhotoAt = Date()
            } else {
                try await bridge.sendQuestion(message)
            }
        } catch {
            // Photos collected on purpose are not lost with the question; ones taken since then count more
            if collectedPhotos.isEmpty, !collected.isEmpty {
                collectedPhotos = collected
                collectedAt = Date()
            }
            errorMessage = error.localizedDescription
            finishProcessing()
        }
    }

    private func run(_ command: VoiceCommand) async {
        switch command {
        case .stop:
            speechManager.stopSpeaking()
            goIdle()
        case .startWatching(let goal):
            await requestWatching(goal: goal)
            goIdle()
        case .stopWatching:
            await requestWatchingStop()
            goIdle()
        case .startLive:
            setLive(true)
            goIdle()
        case .stopLive:
            setLive(false)
            goIdle()
        case .repeatAnswer:
            repeatAnswer()
        case .slower:
            changeVoiceRate(by: -Self.voiceRateStep)
        case .faster:
            changeVoiceRate(by: Self.voiceRateStep)
        case .mode(let name):
            guard let mode = mode(named: name) else { return }
            modeManager.setActiveMode(mode)
            speak("Modo \(mode.name.lowercased()).")
        case .silent(let on):
            setSilent(on)
        case .addPhoto:
            await collectPhoto()
        case .dropPhotos:
            dropPhotos()
            goIdle()
        }
    }

    /// "Modo de uso …" is a question, not a command: only names of existing modes count
    private func isKnown(_ command: VoiceCommand) -> Bool {
        guard case .mode(let name) = command else { return true }
        return mode(named: name) != nil
    }

    /// Other names of the built-in modes, above all for the way back out of the English one
    private static let modeAliases: [String: [String]] = [
        VisionMode.general.id: ["normal", "spanish", "espanol"],
        VisionMode.study.id: ["study", "estudiar"],
        VisionMode.english.id: ["english"],
        VisionMode.chess.id: ["chess"],
        VisionMode.translator.id: ["translator", "translate", "traduccion"],
    ]

    private func mode(named name: String) -> VisionMode? {
        let wanted = VoiceCommand.plain(name)
        return modeManager.allModes.first { mode in
            let names = [VoiceCommand.plain(mode.name.lowercased())] + (Self.modeAliases[mode.id] ?? [])
            return names.contains { wanted == $0 || wanted.hasPrefix("\($0) ") }
        }
    }

    // MARK: - Silence and sounds

    /// Silent: answers only on the screen, e.g. in class or on the bus
    func setSilent(_ on: Bool) {
        config.isSilent = on
        if on {
            speechManager.stopSpeaking()
            Chime.shared.play(.watchOff)
            notice = "En silencio: contesto solo en la pantalla"
            goIdle()
        } else {
            speak("Listo, te hablo de nuevo.", followUp: false)
        }
    }

    /// A soft tone now and then while Claude is working, so silence in the ear does not feel like a lost connection
    private func setThinkingSound(_ on: Bool) {
        thinkingTask?.cancel()
        thinkingTask = nil
        guard on, config.thinkingSound, !DemoMode.isActive else { return }
        thinkingTask = Task { [weak self] in
            var pause = Self.thinkingDelay
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
                guard !Task.isCancelled, let self, self.isProcessing else { return }
                pause = Self.thinkingPause
                if !self.config.isSilent, !self.speechManager.isSpeaking, self.speechManager.listenMode != .command { Chime.shared.play(.thinking) }
            }
        }
    }

    private func batteryChanged(to level: Int) {
        if level >= Self.chargedBattery { warnedBatteryLevel = .max }
        // The lowest level reached counts, so a sudden drop gives one notice and not two
        guard level > 0, !DemoMode.isActive,
              let reached = Self.lowBatteryLevels.first(where: { level <= $0 }), reached < warnedBatteryLevel else { return }
        warnedBatteryLevel = reached
        let text = reached == Self.lowBatteryLevels.first
            ? "Batería de los lentes al \(level) por ciento. Cargalos."
            : "A los lentes les queda \(level) por ciento de batería."
        transcript.append(TranscriptMessage(role: .system, text: "🔋 \(text)"))
        notice = text
        Task { [weak self] in await self?.sayWhenQuiet(text) }
    }

    /// Waits until nobody is talking and no answer is on its way
    private func sayWhenQuiet(_ text: String) async {
        let deadline = Date().addingTimeInterval(Self.quietLimit)
        while Date() < deadline {
            let isBusy = speechManager.isSpeaking || speechManager.listenMode == .command || isProcessing || awaitsConfirmation || isInVideoCall
            if !isBusy {
                if chess.isRunning {
                    sayChess(text)
                } else {
                    speak(text, followUp: false)
                }
                return
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    // MARK: - Several photos for one question

    /// "Sumá una foto": takes it now, the next question goes out with all of them
    func collectPhoto() async {
        guard canTalk else {
            notice = "Sin conexión con la PC"
            return
        }
        if Date().timeIntervalSince(collectedAt) > Self.collectedValidity { collectedPhotos = [] }
        guard collectedPhotos.count < Self.maxPhotos else {
            notice = "Ya hay \(Self.maxPhotos) fotos listas"
            speak("Ya tengo \(Self.maxPhotos) fotos. Preguntame.")
            return
        }
        goIdle()
        notice = "Sacando la foto…"
        guard let photo = await takePhoto() else {
            notice = "No pude sacar la foto"
            speak("No pude sacar la foto.")
            return
        }
        collectedPhotos.append(photo)
        collectedAt = Date()
        notice = collectedPhotos.count == 1 ? "1 foto lista" : "\(collectedPhotos.count) fotos listas"
        speak(collectedPhotos.count == 1 ? "Una foto. Sumá otra o preguntame." : "\(collectedPhotos.count) fotos. Preguntame.")
    }

    func dropPhotos() {
        collectedPhotos = []
        notice = "Fotos descartadas"
    }

    /// The photos taken in advance go out with the next question
    private func takeCollectedPhotos() -> [Data] {
        defer { collectedPhotos = [] }
        return Date().timeIntervalSince(collectedAt) < Self.collectedValidity ? collectedPhotos : []
    }

    /// None if the question is about the photo from just now, otherwise a fresh one if needed
    private func newPhoto(for text: String) async -> [Data] {
        let hasJustAsked = Date().timeIntervalSince(askedWithPhotoAt) < Self.sameImageValidity
        guard wantsImage(text), !(hasJustAsked && VisionIntent.isAboutLastImage(text)) else { return [] }
        return await photoForQuestion().map { [$0] } ?? []
    }

    // MARK: - Voice

    private static let voiceRateStep = 0.05

    func repeatAnswer() {
        speak(lastAnswer.isEmpty ? "Todavía no te dije nada." : lastAnswer)
    }

    private func changeVoiceRate(by step: Double) {
        let range = ClaudeConfig.voiceRates
        config.voiceRate = min(max(config.voiceRate + step, range.lowerBound), range.upperBound)
        repeatAnswer()
    }

    /// Say a sample with the chosen voice (Settings)
    func previewVoice() {
        guard speechManager.listenMode != .command, state != .thinking else { return }
        speak("Hola, soy Claude. Así te voy a hablar por los lentes.", followUp: false, evenIfSilent: true)
    }

    // MARK: - Camera: live mode and warm-up

    /// Does this question go out with an image?
    private func wantsImage(_ text: String) -> Bool {
        isLive || modeManager.activeMode.alwaysTakesPhoto || VisionIntent.needsImage(text)
    }

    func toggleLive() { setLive(!isLive) }

    /// Live mode: every question goes out with a fresh photo, whatever the words. The camera is not left running –
    /// the glasses can either stream or talk, not both.
    private func setLive(_ on: Bool) {
        guard on != isLive else { return }
        liveTask?.cancel()
        liveTask = nil
        guard on else {
            isLive = false
            Chime.shared.play(.watchOff)
            transcript.append(TranscriptMessage(role: .system, text: "🎥 Modo en vivo apagado"))
            return
        }
        guard canTalk else {
            notice = "Sin conexión con la PC"
            return
        }
        isLive = true
        Chime.shared.play(.watchOn)
        transcript.append(TranscriptMessage(role: .system, text: "🎥 Modo en vivo: miro lo que tenés delante con cada pregunta"))
        let deadline = Date().addingTimeInterval(Self.liveLimit)
        liveTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.isLive else { return }
                guard Date() < deadline else {
                    self.notice = "El modo en vivo se apagó solo"
                    self.setLive(false)
                    return
                }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    // MARK: - Automatic chess

    private func setupChess() {
        // Only the glasses: a picture from the iPhone in a pocket or on the table would not show the board.
        // No shutter sound either – it would come before every move.
        chess.takePicture = { [weak self] in
            guard let photo = await self?.captureWithLimit() else { return nil }
            return await Self.shrunk(photo)
        }
        chess.sendPicture = { [weak self] id, picture, isPressed in
            guard let self else { return }
            try await self.bridge.sendPhoto(.init(id: id, text: "", source: self.activeFrameSource, mode: self.modeManager.activeMode,
                                                  image: picture, isChess: true, isPressed: isPressed))
        }
        chess.sendStart = { [weak self] side in try await self?.bridge.sendChessStart(side: side.rawValue) }
        chess.sendStop = { [weak self] review in try await self?.bridge.sendChessStop(review: review) }
        chess.say = { [weak self] text in self?.sayChess(text) }
        chess.sayMove = { [weak self] text in
            guard let self else { return }
            self.rayBanManager.finishCapture()
            guard !self.config.isSilent else { return }
            self.speechManager.speakMove(text)
        }
        chess.onTrouble = { [weak self] in
            guard let self, !self.chess.looksOnPress, !self.config.glassesGestures else { return }
            self.chessLeavesButtonAlone = true
            self.rayBanManager.gesturesEnabled = false
        }
        chess.isBusy = { [weak self] in
            guard let self else { return false }
            return self.speechManager.isSpeaking || self.speechManager.listenMode == .command || self.isProcessing || self.awaitsConfirmation
        }
    }

    func startChess(as side: ChessCoach.Side) {
        guard isConnected else {
            notice = "Sin conexión con la PC"
            return
        }
        if isWatching { Task { await requestWatchingStop() } }
        setLive(false)
        speechManager.stopSpeaking()
        chessLeavesButtonAlone = false
        chess.start(as: side, looksOnPress: config.chessOnPress)
        rayBanManager.gesturesEnabled = true // the button repeats the move or says that the opponent has moved
        AudioSessionManager.shared.setSpeaker(config.chessOnSpeaker)
        goIdle() // releases the microphone
    }

    func stopChess(withReview: Bool) {
        guard chess.isRunning else { return }
        chess.stop(withReview: withReview)
        endChess()
    }

    private func handleChess(_ event: ChessCoach.Event) {
        let wasRunning = chess.isRunning
        chess.handle(event)
        let shown = chess.hintsOnly ? event.hint ?? event.text : event.text
        if let text = shown ?? event.say, event.say != nil {
            transcript.append(TranscriptMessage(role: .system, text: "♟ \(text)"))
        }
        if wasRunning, !chess.isRunning { endChess() }
    }

    /// The last words may still be playing: microphone and speaker go back to normal after them
    private func endChess() {
        Task { [weak self] in
            while self?.speechManager.isSpeaking == true { try? await Task.sleep(nanoseconds: 300_000_000) }
            guard let self, !self.chess.isRunning else { return }
            AudioSessionManager.shared.setSpeaker(false)
            self.rayBanManager.gesturesEnabled = self.config.glassesGestures
            if self.state != .disconnected, self.speechManager.listenMode == nil { self.goIdle() }
        }
    }

    /// Only the move, nothing else – and the microphone stays off
    private func sayChess(_ text: String) {
        rayBanManager.finishCapture() // the glasses stay silent while their camera runs
        guard !config.isSilent else { return }
        speechManager.bargeInEnabled = false
        speechManager.speak(text, detectsLanguage: false)
        speechManager.bargeInEnabled = config.wakeWordEnabled
    }

    // MARK: - Video call

    /// Lets go of the glasses and opens the WhatsApp chat; the user starts the call there
    func openVideoCall() async {
        stopChess(withReview: false)
        setLive(false)
        speechManager.stopSpeaking()
        isInVideoCall = true
        speechManager.releaseMicrophone()
        if state != .disconnected { state = .idle }
        rayBanManager.releaseCamera()
        AudioSessionManager.shared.deactivate()
        guard await VideoCall.openChat(with: config.videoCallNumber) else {
            isInVideoCall = false
            notice = "No pude abrir WhatsApp. Revisá el número"
            goIdle()
            return
        }
    }

    // MARK: - Live watching

    /// "Start watching (for …)": the PC switches it on and confirms – only then do frames flow.
    func requestWatching(goal: String?) async {
        guard isConnected else {
            announce(Self.unreachableAnnouncement)
            return
        }
        do {
            try await bridge.sendWatchStart(goal: goal)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func requestWatchingStop() async {
        guard isWatching else {
            notice = "No estoy vigilando nada"
            return
        }
        endWatching(reason: "user")
        do {
            try await bridge.sendWatchStop()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// The PC reports watching on/off (asked for by voice, by Claude, or ended by the timeout there)
    private func applyWatch(_ update: ClaudeBridge.WatchUpdate) {
        watchSettings = watchSettings.merging(update.wire)
        if update.active {
            watchGoal = update.goal
            if !isWatching { beginWatching() }
        } else if isWatching {
            endWatching(reason: update.reason ?? "off")
        }
    }

    private func beginWatching() {
        isWatching = true
        lastWatchSignature = nil
        Chime.shared.play(.watchOn)
        transcript.append(TranscriptMessage(role: .system, text: "👁 Vigilando" + (watchGoal.map { ": \($0)" } ?? "")))
        let settings = watchSettings
        watchTask?.cancel()
        watchTask = Task { [weak self] in
            // Never left running: the phone ends it itself, even if the PC's timeout message gets lost
            let deadline = Date().addingTimeInterval(settings.timeoutMinutes * 60)
            while !Task.isCancelled {
                guard let self, self.isWatching else { return }
                if Date() >= deadline {
                    self.endWatching(reason: "timeout")
                    try? await self.bridge.sendWatchStop()
                    return
                }
                await self.sendWatchFrame()
                let pause = self.activeFrameSource == .rayBan ? max(self.watchSettings.intervalSeconds, Self.watchPause) : self.watchSettings.intervalSeconds
                try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
            }
        }
    }

    private static let watchEndReasons = ["user": "lo pediste", "claude": "lo pediste", "off": "apagado", "disconnected": "sin conexión"]

    private func endWatching(reason: String) {
        guard isWatching else { return }
        isWatching = false
        watchGoal = nil
        lastWatchSignature = nil
        watchTask?.cancel()
        watchTask = nil
        Chime.shared.play(.watchOff)
        let why = reason == "timeout" ? "pasaron \(Int(watchSettings.timeoutMinutes)) minutos" : (Self.watchEndReasons[reason] ?? reason)
        transcript.append(TranscriptMessage(role: .system, text: "👁 Dejé de vigilar (\(why))"))
        if reason == "timeout" { notice = "La vigilancia se apagó sola" }
    }

    /// One tick: fetch a frame, downscale it, and send it only if the picture changed noticeably.
    /// The frame is processed in memory and discarded – nothing is stored on the phone.
    private func sendWatchFrame() async {
        guard isConnected, !isProcessing, !speechManager.isSpeaking, speechManager.listenMode != .command else { return }
        let side = watchSettings.maxDimension
        // Scaling a picture takes long enough to be felt when done on the main thread
        guard let frame = await watchFrame(),
              let prepared = await Task.detached(priority: .utility, operation: { WatchFrame.prepare(frame, maxDimension: side) }).value else { return }
        if let last = lastWatchSignature,
           WatchFrame.changePercent(from: last, to: prepared.signature) < watchSettings.minChangePercent {
            return
        }
        guard isWatching, isConnected else { return }
        do {
            try await bridge.send(.init(id: "watch-\(UUID().uuidString.prefix(8))", text: "", source: activeFrameSource,
                                        mode: modeManager.activeMode, image: prepared.jpeg, isWatch: true))
            lastWatchSignature = prepared.signature
        } catch {
            print("[Watch] Frame not sent: \(error.localizedDescription)")
        }
    }

    /// Current picture for a watch tick: iPhone → running frame, glasses → a single photo
    private func watchFrame() async -> Data? {
        if activeFrameSource == .iPhone { return activeSource.consumeFrame() }
        // One photo at a time with the camera off in between, so the user can still talk to Claude
        return await activeSource.capturePhoto()
    }

    /// Photo for a question: iPhone viewfinder → current frame; glasses → briefly turn the camera on, take a photo, turn it off again
    private func photoForQuestion() async -> Data? {
        if activeFrameSource == .iPhone, let frame = activeSource.consumeFrame() {
            lastPhoto = (frame, Date())
            return frame
        }
        let photo = await takePhoto()
        if photo == nil {
            notice = activeFrameSource == .rayBan
                ? "Los lentes no pudieron sacar la foto. Pregunto sin imagen"
                : "No hay imagen de la cámara. Pregunto sin foto"
        }
        return photo
    }

    /// Take a fresh photo and remember it as "the photo from just now". Glasses first – if they can't right now,
    /// the iPhone camera steps in (if the app is open).
    private func takePhoto() async -> Data? {
        let fromGlasses = activeFrameSource == .rayBan
        var captured = await captureWithLimit()
        if captured == nil, fromGlasses {
            photoNote("⚠️ Los lentes no mandaron la foto (\(rayBanManager.connectionStatus.label))")
            if let fallback = await iPhoneFallbackPhoto() {
                photoNote("📷 Uso la cámara del iPhone")
                captured = fallback
            }
        }
        guard let original = captured else { return nil }
        let photo = await Self.shrunk(original)
        lastPhoto = (original, Date())
        Chime.shared.play(.photo)
        return photo
    }

    /// Away from the main thread, so the screen does not stutter
    private static func shrunk(_ photo: Data) async -> Data {
        await Task.detached(priority: .userInitiated) { PhotoScaler.shrink(photo) }.value
    }

    /// Longest time a photo may take before the app goes on without it
    private static let captureLimit: TimeInterval = 60

    @MainActor
    private final class CaptureResult {
        var photo: Data?
        var isDone = false
    }

    /// Takes the photo, but never waits forever: a request stuck in the glasses SDK used to leave Claude without an answer
    private func captureWithLimit() async -> Data? {
        let source = activeSource
        let result = CaptureResult()
        Task { @MainActor in
            result.photo = await source.capturePhoto()
            result.isDone = true
        }
        let deadline = Date().addingTimeInterval(Self.captureLimit)
        while !result.isDone, Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return result.photo
    }

    /// Send a message with a photo and say in the conversation how it went
    private func deliverPhoto(_ message: ClaudeBridge.Outgoing) async throws {
        do {
            try await bridge.sendPhoto(message)
            photoNote(message.moreImages.isEmpty ? "📸 Foto enviada" : "📸 \(message.moreImages.count + 1) fotos enviadas")
        } catch {
            photoNote("❌ No pude enviar la foto: \(error.localizedDescription)")
            throw error
        }
    }

    private func photoNote(_ text: String) {
        transcript.append(TranscriptMessage(role: .system, text: text))
    }

    /// Fallback photo with the iPhone camera (only when the app is in the foreground – otherwise iOS blocks the camera)
    private func iPhoneFallbackPhoto() async -> Data? {
        guard UIApplication.shared.applicationState == .active else { return nil }
        let wasRunning = cameraManager.isRunning
        if !wasRunning {
            guard (try? cameraManager.start()) != nil else { return nil }
            // Let the camera start up and expose briefly (max. 2 s)
            for _ in 0..<20 where !cameraManager.isRunning {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        let photo = await cameraManager.capturePhoto()
        if !wasRunning { cameraManager.stop() }
        return photo
    }

    private func handleReply(_ reply: ClaudeBridge.Reply) {
        transcript.append(TranscriptMessage(id: reply.id, role: .assistant, text: reply.text, attachments: reply.attachments))
        guard reply.isWatch else {
            finishProcessing()
            lastAnswer = reply.text
            speak(reply.text)
            return
        }
        // Something worth saying while watching – but never talk over the user or an open read-back
        if speechManager.listenMode != .command, !awaitsConfirmation, !speechManager.isSpeaking { speak(reply.text) }
    }

    private func speak(_ text: String, followUp: Bool = true, evenIfSilent: Bool = false) {
        skipsFollowUp = !followUp
        rayBanManager.finishCapture() // the glasses stay silent while their camera runs
        speechManager.stopListening()
        guard evenIfSilent || !config.isSilent else {
            finishSilently()
            return
        }
        state = .speaking
        speechManager.speak(text)
    }

    /// Instead of speaking: a tap in the hand – and a read-back still waits for the spoken confirmation
    private func finishSilently() {
        skipsFollowUp = false
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        state = restingState
        if awaitsConfirmation { startListening(noSpeechTimeout: confirmListenTimeout) } else { goIdle() }
    }

    /// A short spoken notice that expects no answer (e.g. "PC unreachable")
    private func announce(_ text: String) {
        guard !config.isSilent else { return }
        speechManager.stopListening()
        speechManager.bargeInEnabled = false
        speechManager.speak(text)
        speechManager.bargeInEnabled = config.wakeWordEnabled
    }

    private func finishProcessing() {
        watchdog?.cancel()
        watchdog = nil
        isProcessing = false
        if state == .thinking { state = restingState }
    }

    /// The app used to get stuck on "Thinking" forever without a reply.
    private func armWatchdog(replyTimeout: Bool) {
        watchdog?.cancel()
        guard isProcessing else { return }
        let delay = replyTimeout ? self.replyTimeout : ackTimeout
        watchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, let self, self.isProcessing else { return }
            self.errorMessage = replyTimeout
                ? "Claude no respondió. Fijate si la ventana de start-glasses está abierta o espera que aceptes algo."
                : "El mensaje no llegó. ¿Está abierta la ventana de start-glasses?"
            self.finishProcessing()
        }
    }

    // MARK: - Photo on request (tool request_photo)

    private func handleCaptureRequest(id: String, reason: String?) async {
        notice = "📸 Claude pidió una foto"
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        let photo = await takePhoto()
        if photo == nil { notice = "No pude sacar la foto. ¿Están listos los lentes?" }
        do {
            // Reply even without a photo – otherwise Claude waits in vain
            let message = ClaudeBridge.Outgoing(id: "photo-\(UUID().uuidString.prefix(8))",
                                                text: photo == nil ? "(Photo not possible – camera not ready)" : "",
                                                source: activeFrameSource, mode: modeManager.activeMode, image: photo, inReplyTo: id)
            if photo == nil {
                try await bridge.send(message)
            } else {
                try await deliverPhoto(message)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Phone actions (tool phone_action)

    private func handlePhoneAction(_ action: PhoneAction) async {
        phoneActions.enabledKinds = bridge.enabledPhoneActions
        let result = await phoneActions.handle(action)
        transcript.append(TranscriptMessage(role: .system, text: (result.ok ? "📱 " : "⚠️ ") + result.message))
        if phoneActions.confirmation != nil {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
        do {
            try await bridge.sendActionResult(id: action.id, result: result)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func confirmAction(_ option: ActionConfirmation.Option) {
        transcript.append(TranscriptMessage(role: .system, text: "✅ \(option.label)"))
        phoneActions.confirm(option)
    }

    func dismissAction() {
        phoneActions.dismissConfirmation()
        transcript.append(TranscriptMessage(role: .system, text: "⛔ Cancelado"))
    }

    // MARK: - Memory

    /// Send the memory list to Claude on the PC
    private func syncMemory() {
        Task {
            do {
                try await bridge.sendMemory(memory.texts, enabled: config.memoryEnabled)
            } catch {
                print("[Memory] Sync with the PC failed: \(error.localizedDescription)")
            }
        }
    }

    /// Claude on the PC remembered or forgot something
    private func applyMemoryFromPC(op: String, items: [String]) {
        guard config.memoryEnabled else { return }
        switch op {
        case "add":
            items.forEach { memory.add($0, notify: false) }
            transcript.append(TranscriptMessage(role: .system, text: "🧠 Anotado: \(items.joined(separator: ", "))"))
        case "remove":
            memory.remove(texts: items, notify: false)
            transcript.append(TranscriptMessage(role: .system, text: "🧠 Olvidado: \(items.joined(separator: ", "))"))
        default:
            break
        }
    }

    // MARK: - Read-back and "confirm" (permission relay)

    /// A read-back or a phone action is waiting for the spoken "confirm"
    private var awaitsConfirmation: Bool { pendingPermission != nil || phoneActions.confirmation != nil }

    private func handlePermissionRequest(_ request: PermissionRequest) {
        pendingPermission = request
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        // Hands-free: read the action back in one sentence, then wait for the confirmation word.
        // The word itself is not spoken here, so the microphone cannot pick it up from the speakers.
        let action = request.description.isEmpty ? "Claude quiere usar \(request.toolName)." : request.description
        speak("\(action) ¿Querés que siga? Decime la palabra de confirmación.")
    }

    func answerPermission(_ request: PermissionRequest, allow: Bool) async {
        guard pendingPermission?.id == request.id || pendingPermission == nil else { return }
        pendingPermission = nil
        do {
            try await bridge.sendPermission(requestId: request.id, allow: allow)
            transcript.append(TranscriptMessage(role: .system, text: allow ? "✅ Confirmado: \(request.toolName)" : "⛔ No confirmado: \(request.toolName)"))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// "Stop" also answers an open phone action with no
    private func dismissOpenAction() {
        if phoneActions.confirmation != nil { dismissAction() }
    }

    // MARK: - History

    /// Once per start, when the 7-day signature is about to run out
    func showExpiryWarning() {
        guard let warning = AppExpiry.warning else { return }
        transcript.append(TranscriptMessage(role: .system, text: warning))
    }

    func resetConversation() {
        transcript.removeAll()
        errorMessage = nil
    }
}
