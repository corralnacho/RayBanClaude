import SwiftUI

/// Main screen: one big button to talk, and the last answer in type large enough to read at a glance.
struct ContentView: View {
    @ObservedObject var viewModel: SessionViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSettings = false
    @State private var showHistory = false
    @State private var showChess = false
    @State private var asksForNumber = false
    @State private var showsKeyboard = false
    @State private var textInput = ""
    @State private var hasRequestedPermissions = false
    /// After a change of mode its suggestions are shown instead of the last answer, until something new is said
    @State private var suggestsSince: Int?
    @FocusState private var isTyping: Bool

    var body: some View {
        mainColumn
            .background(Color.hudBackground.ignoresSafeArea())
            .animation(.easeInOut(duration: 0.2), value: viewModel.state)
            .animation(.easeInOut(duration: 0.2), value: viewModel.errorMessage)
            .animation(.easeInOut(duration: 0.2), value: viewModel.pendingPermission)
            .animation(.easeInOut(duration: 0.2), value: showsKeyboard)
            .sheet(item: messageDraftBinding) { draft in
                MessageComposeView(draft: draft) { viewModel.phoneActions.messageDraft = nil }
                    .ignoresSafeArea()
            }
            .sheet(isPresented: $showSettings) {
                SettingsView(viewModel: viewModel, rayBanManager: viewModel.rayBanManager, modeManager: viewModel.modeManager)
            }
            .sheet(isPresented: $showHistory) { HistoryView(viewModel: viewModel) }
            .fullScreenCover(isPresented: $showChess, onDismiss: updateIdleTimer) {
                ChessView(viewModel: viewModel, chess: viewModel.chess)
            }
            .alert("¿A quién llamás?", isPresented: $asksForNumber) {
                TextField("Número con característica", text: $viewModel.config.videoCallNumber).keyboardType(.phonePad)
                Button("Abrir WhatsApp") { Task { await viewModel.openVideoCall() } }
                Button("Cancelar", role: .cancel) {}
            } message: {
                Text("Se abre el chat. Tocá la cámara para llamar y después apretá dos veces el botón de los lentes para mostrar lo que ves.")
            }
            .alert("¿Vincular con la PC?", isPresented: pairingBinding) {
                Button("Vincular") { viewModel.confirmPairing() }
                Button("Cancelar", role: .cancel) { viewModel.pendingPairing = nil }
            } message: {
                Text(pairingMessage)
            }
            .onChange(of: viewModel.modeManager.activeMode.id) { _, _ in suggestsSince = viewModel.transcript.count }
            .onChange(of: viewModel.notice) { _, notice in hideNoticeLater(notice) }
            .onChange(of: viewModel.config.keepScreenOn) { _, _ in updateIdleTimer() }
            .onChange(of: viewModel.config.wakeWordEnabled) { _, _ in updateIdleTimer() }
            .onChange(of: viewModel.chess.isRunning) { _, _ in updateIdleTimer() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { viewModel.config.appearance.apply() }
                viewModel.scenePhaseChanged(phase)
            }
            .onAppear {
                viewModel.config.appearance.apply()
                // Default: the iPhone may lock – the app keeps listening through the glasses (pocket mode)
                updateIdleTimer()
                if DemoMode.showSettings { showSettings = true }
                if DemoMode.showHistory { showHistory = true }
                if DemoMode.showChess || DemoMode.showChessSetup { showChess = true }
            }
            .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
            .task { await requestPermissionsAndConnect() }
    }

    // MARK: - Layout

    private var mainColumn: some View {
        VStack(spacing: 0) {
            topBar.padding(.horizontal, 24).padding(.top, 8)
            statusChips
            if !viewModel.phoneActions.timers.isEmpty {
                TimersBar(timers: viewModel.phoneActions.timers) { viewModel.phoneActions.cancel($0) }
                    .padding(.top, 8)
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            prompts.padding(.horizontal, 20)
            if showsKeyboard { textInputBar.padding(.horizontal, 20).padding(.top, 10) }
            if !isTyping { controls.padding(.horizontal, 24).padding(.top, 14).padding(.bottom, 10) }
        }
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 6) {
            Menu {
                Picker("Modo", selection: modeBinding) {
                    ForEach(viewModel.modeManager.visibleModes) { mode in
                        Label(mode.name, systemImage: mode.icon).tag(mode.id)
                    }
                }
            } label: {
                HStack(spacing: 7) {
                    Text(viewModel.modeManager.activeMode.name).font(.system(size: 22, weight: .semibold)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 13, weight: .bold)).foregroundStyle(Color.hudMuted)
                }
                .foregroundStyle(Color.hudInk)
                .frame(minHeight: HUDMetrics.touch)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Modo \(viewModel.modeManager.activeMode.name). Tocá para cambiarlo")
            Spacer(minLength: 8)
            GlassesBadge(rayBanManager: viewModel.rayBanManager, source: viewModel.activeFrameSource, status: viewModel.frameSourceStatus)
            Button {
                haptic(.light)
                showSettings = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Color.hudMuted)
                    .frame(width: HUDMetrics.touch, height: HUDMetrics.touch)
            }
            .padding(.trailing, -12)
            .accessibilityLabel("Ajustes")
        }
    }

    private var modeBinding: Binding<String> {
        Binding(
            get: { viewModel.modeManager.activeMode.id },
            set: { id in
                guard let mode = viewModel.modeManager.visibleModes.first(where: { $0.id == id }) else { return }
                haptic(.light)
                viewModel.modeManager.setActiveMode(mode)
            }
        )
    }

    /// Only what is out of the ordinary: each one can be ended with a tap
    @ViewBuilder
    private var statusChips: some View {
        let photos = viewModel.collectedPhotos.count
        if !viewModel.canTalk || viewModel.isReconnecting || viewModel.isLive || viewModel.isWatching || viewModel.config.isSilent || photos > 0 || viewModel.chess.isRunning {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if viewModel.isReconnecting {
                        chip("Reconectando…", icon: "arrow.triangle.2.circlepath", color: .hudWarn) {}
                    } else if !viewModel.canTalk {
                        chip("Sin conexión con la PC", icon: "wifi.slash", color: .hudBad) { Task { await viewModel.connect() } }
                    }
                    if viewModel.chess.isRunning { chip("Partida en curso", icon: "checkerboard.rectangle") { showChess = true } }
                    if viewModel.isLive { chip("En vivo", icon: "video.fill", ends: true) { viewModel.toggleLive() } }
                    if viewModel.isWatching { chip("Vigilando", icon: "eye.fill", ends: true) { Task { await viewModel.requestWatchingStop() } } }
                    if photos > 0 { chip(photos == 1 ? "1 foto lista" : "\(photos) fotos listas", icon: "photo.on.rectangle", ends: true) { viewModel.dropPhotos() } }
                    if viewModel.config.isSilent { chip("En silencio", icon: "speaker.slash.fill", ends: true) { viewModel.setSilent(false) } }
                }
                .padding(.horizontal, 24)
            }
            .padding(.top, 6)
        }
    }

    private func chip(_ text: String, icon: String, color: Color = .hudInk, ends: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            haptic(.light)
            action()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: icon).font(.system(size: 14, weight: .semibold))
                Text(text)
                if ends { Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Color.hudMuted) }
            }
        }
        .buttonStyle(ChipStyle(color: color))
        .accessibilityHint(ends ? "Tocá para terminar" : "")
    }

    // MARK: - What was said

    private var lastQuestion: TranscriptMessage? { viewModel.transcript.last { $0.role == .user } }
    private var lastAnswer: TranscriptMessage? {
        // An answer to an older question would be misleading under the new one
        guard let index = viewModel.transcript.lastIndex(where: { $0.role == .assistant }) else { return nil }
        let asked = viewModel.transcript.lastIndex { $0.role == .user } ?? -1
        return index > asked ? viewModel.transcript[index] : nil
    }

    private var showsSuggestions: Bool {
        lastQuestion == nil && lastAnswer == nil || suggestsSince.map { viewModel.transcript.count <= $0 } ?? false
    }

    private var content: some View {
        GeometryReader { space in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    if viewModel.activeFrameSource == .iPhone, !DemoMode.isActive {
                        CameraPreviewView(session: viewModel.cameraManager.captureSession)
                            .frame(height: 200)
                            .clipShape(RoundedRectangle(cornerRadius: HUDMetrics.radius, style: .continuous))
                    } else {
                        GlassesPhoto(rayBanManager: viewModel.rayBanManager)
                    }
                    if viewModel.state == .listening {
                        listeningText
                    } else if showsSuggestions {
                        welcome
                    } else {
                        conversation
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, minHeight: space.size.height, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var listeningText: some View {
        Text(viewModel.currentTranscription.isEmpty ? "Te escucho…" : viewModel.currentTranscription)
            .font(.system(size: 30, weight: .semibold))
            .foregroundStyle(viewModel.currentTranscription.isEmpty ? Color.hudMuted : Color.hudInk)
    }

    private var conversation: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let question = lastQuestion {
                Text(question.text).font(.system(size: 18)).foregroundStyle(Color.hudMuted).lineLimit(4)
            }
            if let answer = lastAnswer {
                Text(answer.text)
                    .font(.system(size: Self.answerSize(answer.text), weight: .semibold))
                    .foregroundStyle(Color.hudInk)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                ForEach(answer.attachments) { AttachmentView(attachment: $0, request: viewModel.bridge.fileRequest($0.path)) }
                answerActions.padding(.top, 6)
            } else if viewModel.isProcessing {
                Text("Pensando…").font(.system(size: 30, weight: .semibold)).foregroundStyle(Color.hudMuted)
            } else {
                Button("Historial") { showHistory = true }.buttonStyle(ChipStyle())
            }
        }
    }

    /// Short answers in large type, long ones so that they need less scrolling
    private static func answerSize(_ text: String) -> CGFloat {
        switch text.count {
        case ..<130: return 31
        case ..<280: return 25
        default: return 20
        }
    }

    private var answerActions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                if !viewModel.config.isSilent { Button("Repetir") { viewModel.repeatAnswer() }.buttonStyle(ChipStyle()) }
                Button("Guardar apunte") { Task { await viewModel.sendText("Guardá tu última respuesta como apunte.") } }.buttonStyle(ChipStyle())
                Button("Historial") { showHistory = true }.buttonStyle(ChipStyle())
            }
        }
        .scrollClipDisabled()
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 18) {
            if viewModel.config.isConfigured || DemoMode.isActive {
                Text(viewModel.modeManager.activeMode.id == VisionMode.general.id ? "¿Qué necesitás?" : "Modo \(viewModel.modeManager.activeMode.name)")
                    .font(.system(size: 31, weight: .semibold))
                    .foregroundStyle(Color.hudInk)
                if viewModel.modeManager.activeMode.id == VisionMode.chess.id {
                    Button { showChess = true } label: { Label("Ajedrez automático", systemImage: "checkerboard.rectangle").frame(maxWidth: .infinity) }
                        .buttonStyle(HUDButtonStyle(filled: true))
                }
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(viewModel.modeManager.activeMode.quickActions, id: \.self) { action in
                        Button(action) {
                            haptic(.light)
                            Task { await viewModel.sendText(action) }
                        }
                        .buttonStyle(ChipStyle())
                    }
                }
            } else {
                Text("Vinculá tu PC").font(.system(size: 31, weight: .semibold)).foregroundStyle(Color.hudInk)
                Text("Abrí start-glasses.cmd en la PC y escaneá el código QR con la cámara del iPhone.")
                    .font(.system(size: 19)).foregroundStyle(Color.hudMuted)
            }
        }
    }

    // MARK: - Questions and notices

    private var prompts: some View {
        VStack(spacing: 8) {
            if let confirmation = viewModel.phoneActions.confirmation {
                ActionConfirmationCard(confirmation: confirmation,
                                       onSelect: { viewModel.confirmAction($0) },
                                       onCancel: { viewModel.dismissAction() })
            }
            if let request = viewModel.pendingPermission {
                PermissionCard(request: request) { allow in Task { await viewModel.answerPermission(request, allow: allow) } }
            }
            if let code = viewModel.codeToast { codeBanner(code) }
            if let notice = viewModel.notice {
                Text(notice)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.hudInk)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .background(Color.hudSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
            if let error = viewModel.errorMessage { errorBanner(error) }
        }
        .padding(.top, 8)
    }

    private func codeBanner(_ code: DetectedCode) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(code.typeLabel).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.hudMuted)
                Text(code.value).font(.system(size: 16, weight: .medium)).foregroundStyle(Color.hudInk).lineLimit(2)
            }
            Spacer()
            roundButton("doc.on.doc", label: "Copiar código") { viewModel.copyCodeToClipboard(code) }
            roundButton("arrow.up", label: "Mandarle el código a Claude") { viewModel.sendCodeToChat(code) }
        }
        .padding(14)
        .hudPanel()
    }

    private func errorBanner(_ error: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.hudBad)
            Text(error).font(.system(size: 15)).foregroundStyle(Color.hudInk).lineLimit(4)
            Spacer(minLength: 4)
            roundButton("xmark", label: "Cerrar mensaje") { viewModel.errorMessage = nil }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .hudPanel(tint: .hudBad)
    }

    private func roundButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.hudInk)
                .frame(width: HUDMetrics.touch, height: HUDMetrics.touch)
                .background(Color.hudSurface, in: Circle())
        }
        .accessibilityLabel(label)
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 12) {
            HStack {
                moreMenu
                Spacer()
                TalkButton(viewModel: viewModel)
                Spacer()
                sideButton(showsKeyboard ? "keyboard.chevron.compact.down" : "keyboard", label: "Escribir") {
                    showsKeyboard.toggle()
                    isTyping = showsKeyboard
                }
            }
            Text(stateLabel)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Color.hudInk)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    private var stateLabel: String {
        switch viewModel.state {
        case .disconnected: return "Tocá para conectar"
        case .idle: return "Tocá o mantené para hablar"
        case .standby: return "Decí “Hey Claude” o mantené apretado"
        case .listening: return viewModel.isHolding ? "Soltá para mandar" : "Escuchando"
        case .thinking: return "Pensando"
        case .speaking: return "Hablando. Tocá para frenar"
        }
    }

    private var moreMenu: some View {
        Menu {
            Section {
                Button { Task { await viewModel.collectPhoto() } } label: { Label("Sumar una foto", systemImage: "camera") }
                    .disabled(viewModel.collectedPhotos.count >= SessionViewModel.maxPhotos)
                Button { viewModel.toggleLive() } label: { Label(viewModel.isLive ? "Apagar modo en vivo" : "Modo en vivo", systemImage: "video") }
                Button { asksForNumber = true } label: { Label("Videollamada", systemImage: "phone") }
                Button { showChess = true } label: { Label("Ajedrez automático", systemImage: "checkerboard.rectangle") }
            }
            Section {
                Button { viewModel.setSilent(!viewModel.config.isSilent) } label: {
                    Label(viewModel.config.isSilent ? "Volver a hablar" : "Contestar en silencio", systemImage: viewModel.config.isSilent ? "speaker.wave.2" : "speaker.slash")
                }
                Picker("Cámara", selection: $viewModel.activeFrameSource) {
                    ForEach(FrameSourceType.allCases) { Label($0.rawValue, systemImage: $0.icon).tag($0) }
                }
                .pickerStyle(.menu)
            }
            Section {
                Button { showHistory = true } label: { Label("Historial", systemImage: "clock.arrow.circlepath") }
                Button { viewModel.resetConversation() } label: { Label("Empezar de nuevo", systemImage: "arrow.counterclockwise") }
            }
        } label: {
            sideIcon("plus")
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Más opciones")
    }

    private func sideButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button {
            haptic(.light)
            action()
        } label: { sideIcon(icon) }
        .accessibilityLabel(label)
    }

    private func sideIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 21, weight: .medium))
            .foregroundStyle(Color.hudInk)
            .frame(width: 58, height: 58)
            .background(Color.hudSurface, in: Circle())
    }

    private var textInputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Mensaje", text: $textInput, prompt: Text("Escribile a Claude").foregroundStyle(Color.hudMuted), axis: .vertical)
                .lineLimit(1...4)
                .font(.system(size: 18))
                .foregroundStyle(Color.hudInk)
                .tint(.hudAccent)
                .focused($isTyping)
                .padding(.leading, 18)
                .padding(.vertical, 12)
            Button {
                if textInput.isEmpty { closeKeyboard() } else { sendTextInput() }
            } label: {
                Image(systemName: textInput.isEmpty ? "xmark" : "arrow.up")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(textInput.isEmpty ? Color.hudMuted : Color.hudBackground)
                    .frame(width: 38, height: 38)
                    .background(textInput.isEmpty ? Color.clear : Color.hudAccent, in: Circle())
                    .padding(4)
            }
            .accessibilityLabel(textInput.isEmpty ? "Cerrar el teclado" : "Enviar")
        }
        .background(Color.hudSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(.bottom, isTyping ? 10 : 0)
    }

    private func closeKeyboard() {
        isTyping = false
        showsKeyboard = false
    }

    private func sendTextInput() {
        let text = textInput
        textInput = ""
        closeKeyboard()
        haptic(.light)
        Task { await viewModel.sendText(text) }
    }

    // MARK: - Bindings and flows

    /// Talking by button only works while the app is open – so the display stays on in that mode
    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = viewModel.config.keepScreenOn || !viewModel.config.wakeWordEnabled || viewModel.chess.isRunning
    }

    private var messageDraftBinding: Binding<MessageDraft?> {
        Binding(get: { viewModel.phoneActions.messageDraft }, set: { viewModel.phoneActions.messageDraft = $0 })
    }

    private var pairingBinding: Binding<Bool> {
        Binding(get: { viewModel.pendingPairing != nil }, set: { if !$0 { viewModel.pendingPairing = nil } })
    }

    private var pairingMessage: String {
        let host = viewModel.pendingPairing?.host ?? ""
        let port = viewModel.pendingPairing.map { String($0.port) } ?? ""
        return "RayBan Claude se va a conectar a \(host):\(port). Aceptá solo si acabás de escanear el QR de tu propia PC."
    }

    private func hideNoticeLater(_ notice: String?) {
        guard notice != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if viewModel.notice == notice { viewModel.notice = nil }
        }
    }

    private func requestPermissionsAndConnect() async {
        guard !hasRequestedPermissions, !DemoMode.isActive else { return }
        hasRequestedPermissions = true
        if await viewModel.speechManager.requestAuthorization() {
            viewModel.showExpiryWarning()
            await viewModel.connect()
            await AppExpiry.scheduleReminder()
        } else {
            viewModel.errorMessage = "Falta permitir el micrófono o el reconocimiento de voz en los Ajustes del iPhone"
        }
    }

    private func haptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }
}

// MARK: - The button to talk

/// A tap starts and ends listening (or stops Claude talking); held down it listens until it is let go.
struct TalkButton: View {
    @ObservedObject var viewModel: SessionViewModel
    @GestureState private var isPressed = false
    @State private var holdTask: Task<Void, Never>?
    @State private var isHolding = false

    private static let holdDelay: UInt64 = 300_000_000
    private static let size: CGFloat = 116

    var body: some View {
        ZStack {
            Circle().fill(isDimmed ? Color.hudSurface : Color.hudAccent)
            icon
        }
        .frame(width: Self.size, height: Self.size)
        .scaleEffect(isPressed ? 0.95 : 1)
        .animation(.easeOut(duration: 0.12), value: isPressed)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0).updating($isPressed) { _, pressed, _ in pressed = true })
        // Also comes when iOS cancels the touch – then nothing must be left listening
        .onChange(of: isPressed) { _, pressed in pressed ? began() : ended() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { tap() }
    }

    private var isDimmed: Bool { viewModel.state == .disconnected }

    @ViewBuilder
    private var icon: some View {
        switch viewModel.state {
        case .listening, .speaking: SoundBars(color: .hudBackground)
        case .thinking: ProgressView().controlSize(.large).tint(Color.hudBackground)
        case .disconnected: symbol("wifi.slash", color: .hudInk)
        case .idle, .standby: symbol("mic.fill", color: .hudBackground)
        }
    }

    private func symbol(_ name: String, color: Color) -> some View {
        Image(systemName: name).font(.system(size: 40, weight: .medium)).foregroundStyle(color)
    }

    private var accessibilityLabel: String {
        switch viewModel.state {
        case .listening: return "Dejar de escuchar"
        case .speaking: return "Frenar"
        case .disconnected: return "Conectar"
        default: return "Hablar"
        }
    }

    private func began() {
        holdTask?.cancel()
        holdTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.holdDelay)
            guard !Task.isCancelled, viewModel.canTalk else { return }
            isHolding = true
            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
            viewModel.beginHold()
        }
    }

    private func ended() {
        holdTask?.cancel()
        holdTask = nil
        if isHolding {
            isHolding = false
            viewModel.endHold()
        } else {
            tap()
        }
    }

    private func tap() {
        UIImpactFeedbackGenerator(style: viewModel.state == .speaking ? .rigid : .medium).impactOccurred()
        if viewModel.state == .speaking {
            viewModel.interruptSpeaking()
        } else if viewModel.canTalk {
            viewModel.toggleListening()
        } else {
            Task { await viewModel.connect() }
        }
    }
}

/// Moving bars while somebody talks; they stand still with "Reduce Motion"
struct SoundBars: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let heights: [CGFloat] = [22, 40, 54, 34, 46]
    private static let framesPerSecond = 15.0

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / Self.framesPerSecond, paused: reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 7) {
                ForEach(Self.heights.indices, id: \.self) { index in
                    let wave = reduceMotion ? 1 : 0.65 + 0.35 * sin(time * 6 + Double(index) * 1.3)
                    Capsule().fill(color).frame(width: 7, height: Self.heights[index] * wave)
                }
            }
        }
        .frame(height: 54)
        .accessibilityHidden(true)
    }
}

// MARK: - Glasses

/// Glasses (or iPhone camera) with battery. A view of its own, so a new video frame does not redraw the whole screen.
struct GlassesBadge: View {
    @ObservedObject var rayBanManager: RayBanManager
    let source: FrameSourceType
    let status: FrameSourceStatus

    private static let lowBattery = 20
    /// Shown in demo mode, where there are no glasses
    private static let demoBattery = 78

    private var battery: Int? {
        guard source == .rayBan else { return nil }
        return rayBanManager.batteryLevel ?? (DemoMode.isActive ? Self.demoBattery : nil)
    }

    private var color: Color {
        if case .error = status { return .hudBad }
        return (battery ?? 100) <= Self.lowBattery ? .hudBad : .hudMuted
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: source.icon).font(.system(size: 17, weight: .medium))
            if let battery { Text("\(battery) %").font(.system(size: 17)).monospacedDigit() }
        }
        .foregroundStyle(color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(battery.map { "Lentes, batería \($0) por ciento" } ?? source.rawValue)
    }
}

/// The picture Claude got last, small, with a cross to remove it
struct GlassesPhoto: View {
    @ObservedObject var rayBanManager: RayBanManager

    var body: some View {
        if rayBanManager.latestImage != nil || rayBanManager.lastPhotoImage != nil {
            RayBanVideoView(rayBanManager: rayBanManager)
                .frame(height: 170)
                .clipShape(RoundedRectangle(cornerRadius: HUDMetrics.radius, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if rayBanManager.lastPhotoImage != nil {
                        Button { rayBanManager.clearLastPhoto() } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(Color.hudInk)
                                .frame(width: 34, height: 34)
                                .background(Color.hudBackground, in: Circle())
                                .padding(8)
                        }
                        .accessibilityLabel("Quitar foto")
                    }
                }
        }
    }
}
