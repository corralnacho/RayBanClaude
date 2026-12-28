import SwiftUI
import AVFoundation

struct SettingsView: View {
    @ObservedObject var viewModel: SessionViewModel
    @ObservedObject var rayBanManager: RayBanManager
    @ObservedObject var modeManager: ModeManager
    @Environment(\.dismiss) private var dismiss

    @State private var portText = ""
    @State private var testResult: (ok: Bool, text: String)?
    @State private var isTesting = false
    @State private var showRayBanInstructions = false
    @State private var showAddCustomMode = false

    private let accent = Color.hudAccent

    var body: some View {
        NavigationStack {
            List {
                Group {
                    appearanceSection
                    talkSection
                    voiceSection
                    listeningSection
                    modesSection
                    cameraSection
                    rayBanSection
                    memorySection
                    connectionSection
                    aboutSection
                }
                .hudSection()
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Ajustes")
            .hudList()
            .sheet(isPresented: $showRayBanInstructions) { RayBanInstructionsView() }
            .sheet(isPresented: $showAddCustomMode) { AddCustomModeView(modeManager: modeManager) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Listo") { dismiss() }.fontWeight(.semibold)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(viewModel.isConnected ? "Reconectar" : "Conectar") {
                        Task { await viewModel.connect() }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onAppear { portText = String(viewModel.config.gatewayPort) }
        }
    }

    // MARK: - Connection

    private var connectionSection: some View {
        Section {
            HStack(spacing: 14) {
                let statusColor = viewModel.isConnected ? Color.hudOK : Color.hudBad
                Image(systemName: viewModel.isConnected ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(statusColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(viewModel.isConnected ? "Conectada" : "Sin conexión")
                        .font(.hudDisplay(15))
                        .foregroundStyle(Color.hudInk)
                    Text(connectionDetail)
                        .font(.caption).foregroundStyle(Color.hudMuted)
                }
            }
            .padding(.vertical, 4)

            Group {
                LabeledContent("Dirección de la PC") {
                    TextField("my-pc.tailnet.ts.net", text: $viewModel.config.gatewayHost)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                }
                LabeledContent("Segunda dirección") {
                    TextField("opcional", text: $viewModel.config.remoteHost)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                }
                LabeledContent("Puerto") {
                    // Separate text state: the field used to jump straight back to 18790 when deleting
                    TextField("18790", text: $portText)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.numberPad)
                        .onChange(of: portText) { _, text in
                            if let port = Int(text), (1024...65535).contains(port) { viewModel.config.gatewayPort = port }
                        }
                }
                LabeledContent("Clave") {
                    SecureField("del panel de la PC", text: $viewModel.config.channelToken)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Button {
                    testConnection()
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label("Probar conexión", systemImage: "bolt.horizontal.circle")
                            Spacer()
                            if isTesting { ProgressView() }
                        }
                        // Below the label and unlimited in height: one line per address with its reason
                        if !isTesting, let testResult {
                            Text(testResult.text)
                                .font(.caption)
                                .foregroundStyle(testResult.ok ? Color.hudOK : Color.hudBad)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            NavigationLink { DropLogView(viewModel: viewModel) } label: {
                Label("Registro de cortes", systemImage: "waveform.path.ecg")
            }
        } header: {
            HUDLabel("Conexión")
        } footer: {
            Text(connectionFooter)
        }
    }

    private var connectionDetail: String {
        guard viewModel.isConnected else { return "Escaneá el código QR del panel de la PC" }
        return viewModel.isWatching ? "Vigilando: \(viewModel.watchSettings.summary)" : "La PC responde y la clave es válida"
    }

    private var connectionFooter: String {
        "Abrí start-glasses.cmd en la PC y escaneá el código QR con la cámara del iPhone. La app habla solo con Claude Code en tu PC, a través de Tailscale, así que funciona en casa y afuera."
    }

    // MARK: - Memory

    private var memorySection: some View {
        Section {
            NavigationLink {
                MemoryView(memory: viewModel.memory, enabled: $viewModel.config.memoryEnabled)
            } label: {
                LabeledContent {
                    Text(viewModel.config.memoryEnabled ? "\(viewModel.memory.items.count) datos" : "apagada")
                } label: {
                    Label("Lo que Claude sabe de vos", systemImage: "brain.head.profile")
                }
            }
        } header: {
            HUDLabel("Memoria")
        } footer: {
            Text("Decí “Hey Claude, recordá que…” y lo guarda.")
        }
    }

    // MARK: - Modes

    private var modesSection: some View {
        Section {
            ForEach(VisionMode.builtInModes) { mode in
                Toggle(isOn: Binding(
                    get: { modeManager.isBuiltInModeVisible(mode.id) },
                    set: { _ in modeManager.toggleBuiltInModeVisibility(id: mode.id) }
                )) {
                    Label { Text(mode.name) } icon: { Image(systemName: mode.icon).foregroundStyle(mode.swiftColor) }
                }
                .disabled(mode.id == VisionMode.general.id)
            }
            ForEach(modeManager.customModes) { mode in
                Label { Text(mode.name) } icon: { Image(systemName: mode.icon).foregroundStyle(mode.swiftColor) }
            }
            .onDelete { indexSet in
                let modes = modeManager.customModes
                indexSet.map { modes[$0].id }.forEach { modeManager.deleteCustomMode(id: $0) }
            }
            Button {
                showAddCustomMode = true
            } label: {
                Label("Crear un modo propio", systemImage: "plus.circle.fill")
            }
        } header: {
            HUDLabel("Modos")
        } footer: {
            Text("Cada modo le dice a Claude cómo ayudarte. Activo: \(modeManager.activeMode.name). También podés decir “modo estudio”. Deslizá a la izquierda para borrar los tuyos.")
        }
    }

    // MARK: - Camera

    private var cameraSection: some View {
        Section {
            Picker("Cámara", selection: $viewModel.activeFrameSource) {
                ForEach(FrameSourceType.allCases) { Label($0.rawValue, systemImage: $0.icon).tag($0) }
            }
            .pickerStyle(.segmented)

            LabeledContent("Estado", value: viewModel.frameSourceStatus.label)

            VStack(alignment: .leading) {
                LabeledContent("Calidad de imagen", value: "\(Int(viewModel.config.videoJPEGQuality * 100)) %")
                Slider(value: $viewModel.config.videoJPEGQuality, in: 0.3...1.0, step: 0.05)
            }
        } header: {
            HUDLabel("Cámara")
        } footer: {
            Text("La cámara de los lentes se prende solo para la foto y se apaga enseguida: mientras está prendida, los lentes silencian la voz de Claude.")
        }
    }

    // MARK: - Glasses

    private var rayBanSection: some View {
        Section {
            HStack(spacing: 14) {
                Image(systemName: "eyeglasses").font(.system(size: 22)).foregroundStyle(accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(rayBanManager.deviceModel ?? rayBanManager.glassesName).font(.body)
                    if rayBanManager.deviceModel != nil {
                        Text(rayBanManager.glassesName).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if let battery = rayBanManager.batteryLevel {
                    Label("\(battery) %", systemImage: batteryIcon(battery)).font(.caption)
                }
            }
            LabeledContent("Vinculación", value: rayBanManager.registrationLabel)
            LabeledContent("Micrófono y voz", value: AudioSessionManager.shared.currentRouteLabel)
            if let open = rayBanManager.hingesOpen {
                LabeledContent("Patillas", value: open ? "abiertas" : "cerradas")
            }
            if let hint = rayBanManager.updateHint {
                Label(hint, systemImage: "arrow.down.circle").font(.caption).foregroundStyle(Color.hudWarn)
            }
            if viewModel.config.glassesGestures, rayBanManager.isRegistered {
                LabeledContent("Botón para hablar", value: rayBanManager.gesturesActive ? "activo" : "sin respuesta")
                if let hint = rayBanManager.gestureHint {
                    Label(hint, systemImage: "hand.tap").font(.caption).foregroundStyle(Color.hudWarn)
                }
            }
            if rayBanManager.isRegistered {
                Button("Desvincular lentes", role: .destructive) {
                    Task { await rayBanManager.unregister() }
                }
            } else {
                Button {
                    Task { await viewModel.connectGlasses() }
                } label: {
                    Label("Vincular lentes con Meta AI", systemImage: "link.circle.fill")
                }
            }
            Button {
                showRayBanInstructions = true
            } label: {
                Label("Guía de los lentes", systemImage: "book.closed.fill")
            }
        } header: {
            HUDLabel("Ray-Ban Meta")
        } footer: {
            Text("Se vinculan una sola vez, desde Meta AI. Después la app usa la cámara, el micrófono y los parlantes de los lentes, y el iPhone solo si los lentes no responden.")
        }
    }

    private func batteryIcon(_ level: Int) -> String {
        switch level {
        case ..<15: return "battery.0percent"
        case ..<40: return "battery.25percent"
        case ..<65: return "battery.50percent"
        case ..<90: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    // MARK: - How to talk to Claude

    private var appearanceSection: some View {
        Section {
            Picker("Aspecto", selection: $viewModel.config.appearance) {
                ForEach(Appearance.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
        } header: {
            HUDLabel("Aspecto")
        } footer: {
            Text("Automático: claro u oscuro, como esté el iPhone.")
        }
    }

    private var talksByButton: Binding<Bool> {
        Binding(
            get: { !viewModel.config.wakeWordEnabled },
            set: { byButton in
                var updated = viewModel.config
                updated.wakeWordEnabled = !byButton
                updated.glassesGestures = byButton
                viewModel.config = updated
            }
        )
    }

    private var talkSection: some View {
        Section {
            Picker("Cómo hablarle", selection: talksByButton) {
                Text("Hey Claude").tag(false)
                Text("Botón").tag(true)
            }
            .pickerStyle(.segmented)
        } header: {
            HUDLabel("Cómo hablarle")
        } footer: {
            Text(viewModel.config.wakeWordEnabled
                 ? "Decí “Hey Claude”, “Oye Claude” o “Claudi”, también con el iPhone bloqueado. Para oírte, el micrófono queda prendido y iOS muestra el ícono naranja."
                 : "Mantené apretado el botón de fotos de los lentes y hablá. Un toque corto: Claude te dice qué ves. El micrófono se prende solo en ese momento. Dejá la app abierta en pantalla: con el iPhone bloqueado no funciona.")
            + Text("\n\nAtajo: en la app Atajos está “Hablar con Claude”. Ponelo en el botón de acción o en Accesibilidad → Tocar → Tocar atrás, y se abre ya escuchando.")
        }
    }

    // MARK: - Voice

    private var voiceSection: some View {
        Section {
            NavigationLink { VoicePickerView(viewModel: viewModel) } label: {
                LabeledContent("Voz", value: chosenVoiceName)
            }
            VStack(alignment: .leading) {
                LabeledContent("Velocidad", value: "\(Int((viewModel.config.voiceRate / ClaudeConfig.normalVoiceRate * 100).rounded())) %")
                Slider(value: $viewModel.config.voiceRate, in: ClaudeConfig.voiceRates, step: 0.02)
            }
            Toggle("Contestar en silencio", isOn: $viewModel.config.isSilent)
            Toggle("Tono suave mientras piensa", isOn: $viewModel.config.thinkingSound)
            Button { viewModel.previewVoice() } label: { Label("Escuchar cómo suena", systemImage: "play.circle") }
        } header: {
            HUDLabel("Voz de los lentes")
        } footer: {
            Text("También podés decir “más despacio”, “más rápido” o “repetí”. Con “en silencio” contesta solo en la pantalla, y con “con voz” vuelve a hablar.")
        }
    }

    private var chosenVoiceName: String {
        let identifier = viewModel.config.voiceIdentifier
        // Looking up voices can take a moment – don't do it while the screen opens unless one was chosen
        guard !identifier.isEmpty else { return "Automática" }
        return AVSpeechSynthesisVoice(identifier: identifier)?.name ?? "Automática"
    }

    // MARK: - Listening

    private var listeningSection: some View {
        Section {
            Picker("Idioma", selection: $viewModel.config.speechLanguage) {
                ForEach(ClaudeConfig.supportedLanguages, id: \.code) { Text($0.name).tag($0.code) }
            }
            VStack(alignment: .leading) {
                LabeledContent("Enviar después de una pausa de", value: String(format: "%.1f s", viewModel.config.speechPauseThreshold))
                Slider(value: $viewModel.config.speechPauseThreshold, in: 0.5...3.0, step: 0.1)
            }
            Toggle("Seguir escuchando después de responder", isOn: $viewModel.config.autoListen)
            if viewModel.config.autoListen {
                VStack(alignment: .leading) {
                    LabeledContent("Durante", value: String(format: "%.0f s", viewModel.config.followUpSeconds))
                    Slider(value: $viewModel.config.followUpSeconds, in: 1...10, step: 1)
                }
            }
            if viewModel.config.wakeWordEnabled {
                Toggle("Escuchar con el iPhone bloqueado", isOn: $viewModel.config.listenWhenLocked)
                Toggle("Mantener la pantalla prendida", isOn: $viewModel.config.keepScreenOn)
            }
        } header: {
            HUDLabel("Cómo te escucha")
        } footer: {
            Text("Si te corta antes de terminar, subí la pausa. Decí “basta” para interrumpirlo, “vigilá…” o “avisame cuando…” para que mire por vos, y “dejá de vigilar” para cortar. “Guardá esto” pasa el pizarrón a un apunte en tu PC. “Sumá otra foto” junta hasta tres para una pregunta.")
        }
    }

    // MARK: - About

    private var aboutSection: some View {
        Section {
            LabeledContent("Versión", value: "\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–") (build \(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "–"))")
            LabeledContent("Renovar antes del", value: AppExpiry.label)
            if let url = URL(string: "https://github.com/asphxyx/RayBanClaude") {
                Link(destination: url) { Label("Proyecto original en GitHub", systemImage: "chevron.left.forwardslash.chevron.right") }
            }
        } header: {
            HUDLabel("Acerca de")
        } footer: {
            Text("Código abierto (MIT), basado en visionclaude y RayBanClaude. Proyecto no oficial, sin relación con Meta, Ray-Ban/EssilorLuxottica ni Anthropic.")
        }
    }

    private func testConnection() {
        isTesting = true
        testResult = nil
        Task {
            do {
                let check = try await viewModel.bridge.checkAuthorized()
                // A first address that failed is still worth knowing about, even though the second one works
                let skipped = check.failures.map { "No respondió: \($0.summary)" }
                testResult = (true, (["OK: \(check.host) respondió y la clave es válida"] + skipped).joined(separator: "\n"))
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                testResult = (false, error.localizedDescription)
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
            isTesting = false
        }
    }
}

// MARK: - Voice picker

struct VoicePickerView: View {
    @ObservedObject var viewModel: SessionViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var voices: [AVSpeechSynthesisVoice] = []

    var body: some View {
        List {
            Group {
                Section {
                    row(title: "Automática", detail: "La mejor que haya para tu idioma", identifier: "")
                    ForEach(voices, id: \.identifier) { voice in
                        row(title: voice.name, detail: detail(of: voice), identifier: voice.identifier)
                    }
                } footer: {
                    Text("Tocá una voz para elegirla y escucharla. Para tener más, bajalas en Ajustes del iPhone → Accesibilidad → Lectura y voz → Voces → Español, y volvé acá. Las voces de Siri no están disponibles para otras apps.")
                }
            }
            .hudSection()
        }
        .hudList()
        .navigationTitle("Voz")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: reload)
        .onChange(of: scenePhase) { _, phase in if phase == .active { reload() } }
    }

    private func reload() {
        voices = SpeechManager.installedVoices(for: viewModel.config.speechLanguage)
    }

    private func row(title: String, detail: String, identifier: String) -> some View {
        Button {
            viewModel.config.voiceIdentifier = identifier
            viewModel.previewVoice()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Color.hudInk)
                    Text(detail).font(.caption).foregroundStyle(Color.hudMuted)
                }
                Spacer()
                if viewModel.config.voiceIdentifier == identifier {
                    Image(systemName: "checkmark").foregroundStyle(Color.hudAccent)
                }
            }
        }
    }

    private func detail(of voice: AVSpeechSynthesisVoice) -> String {
        let region = Locale(identifier: voice.language).region?.identifier ?? ""
        let country = Locale(identifier: "es").localizedString(forRegionCode: region) ?? voice.language
        let quality: String
        switch voice.quality {
        case .premium: quality = "Premium"
        case .enhanced: quality = "Mejorada"
        default: quality = "Básica"
        }
        return "\(country) · \(quality)"
    }
}

// MARK: - Connection drops

struct DropLogView: View {
    @ObservedObject var viewModel: SessionViewModel

    var body: some View {
        List {
            Group {
                Section {
                    if viewModel.dropLog.isEmpty {
                        Text("Sin cortes registrados").foregroundStyle(Color.hudMuted)
                    }
                    ForEach(Array(viewModel.dropLog.enumerated().reversed()), id: \.offset) { _, line in
                        Text(line).font(.caption)
                    }
                } footer: {
                    Text("Los cortes cortos se arreglan solos. Si hay muchos, mandale una captura a Claude.")
                }
                if !viewModel.dropLog.isEmpty {
                    Section { Button("Borrar registro", role: .destructive) { viewModel.clearDropLog() } }
                }
            }
            .hudSection()
        }
        .hudList()
        .navigationTitle("Registro de cortes")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Custom mode

struct AddCustomModeView: View {
    @ObservedObject var modeManager: ModeManager
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var selectedIcon = "star.fill"
    @State private var selectedColor = "#E87B35"
    @State private var systemPrompt = ""
    @State private var quickActionsText = ""

    private let iconOptions = [
        "star.fill", "heart.fill", "flame.fill", "leaf.fill", "hammer.fill", "paintbrush.fill", "wrench.fill", "scissors",
        "cart.fill", "bag.fill", "house.fill", "car.fill", "cross.case.fill", "stethoscope", "pill.fill", "book.fill",
        "graduationcap.fill", "music.note", "camera.fill", "fork.knife", "cup.and.saucer.fill", "pawprint.fill",
        "map.fill", "lightbulb.fill",
    ]
    private let colorOptions = [
        "#E87B35", "#EF4444", "#F59E0B", "#EAB308", "#22C55E", "#06B6D4",
        "#3B82F6", "#6366F1", "#A855F7", "#EC4899", "#F43F5E", "#84CC16",
    ]

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section(hud: "Nombre") {
                        TextField("Por ejemplo: Cocina, Jardín, Guitarra", text: $name)
                    }
                    Section(hud: "Ícono") {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 8), spacing: 8) {
                            ForEach(iconOptions, id: \.self) { icon in
                                let isSelected = selectedIcon == icon
                                Button { selectedIcon = icon } label: {
                                    Image(systemName: icon)
                                        .frame(width: 34, height: 34)
                                        .foregroundStyle(isSelected ? Color.hudBackground : Color.hudInk)
                                        .background(RoundedRectangle(cornerRadius: HUDMetrics.radius)
                                            .fill(isSelected ? (Color(hex: selectedColor) ?? .orange) : Color.hudSurface))
                                        .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radius)
                                            .strokeBorder(isSelected ? Color.clear : Color.hudLine, lineWidth: HUDMetrics.hairline))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    Section(hud: "Color") {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 6), spacing: 8) {
                            ForEach(colorOptions, id: \.self) { hex in
                                Button { selectedColor = hex } label: {
                                    Circle()
                                        .fill(Color(hex: hex) ?? .orange)
                                        .frame(width: 34, height: 34)
                                        .overlay(Circle().strokeBorder(Color.hudInk, lineWidth: selectedColor == hex ? 3 : 0))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    Section {
                        TextEditor(text: $systemPrompt)
                            .frame(minHeight: 110)
                            .scrollContentBackground(.hidden)
                    } header: {
                        HUDLabel("Instrucciones para Claude")
                    } footer: {
                        Text("Contale en qué te ayuda y cómo responder. Por ejemplo: “Sos cocinero. Reconocé los ingredientes y proponé platos rápidos.”")
                    }
                    Section {
                        TextField("¿Qué es esto?, ¿Cómo lo cocino?", text: $quickActionsText)
                    } header: {
                        HUDLabel("Preguntas rápidas, separadas por comas")
                    }
                }
                .hudSection()
            }
            .hudList()
            .navigationTitle("Modo nuevo")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Guardar") { save() }
                        .fontWeight(.semibold)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty
                                  || systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func save() {
        let actions = quickActionsText.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        modeManager.addCustomMode(
            name: name.trimmingCharacters(in: .whitespaces),
            icon: selectedIcon,
            color: selectedColor,
            prompt: systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines),
            quickActions: actions
        )
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        dismiss()
    }
}

// MARK: - Glasses guide

struct RayBanInstructionsView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Group {
                    Section(hud: "Qué necesitás") {
                        Text("Ray-Ban Meta (Gen 1 o Gen 2), Oakley Meta o Meta Ray-Ban Display")
                        Text("La app Meta AI actualizada, con los lentes conectados")
                        Text("Los lentes actualizados desde Meta AI")
                        linkRow("Descargar Meta AI", "https://apps.apple.com/app/meta-ai/id1662457680")
                    }
                    Section(hud: "1 · Prendé Developer Mode") {
                        step(1, "Meta AI → Settings → App Info → tocá 5 veces la versión → prendé Developer Mode")
                        step(2, "Apagá los lentes, esperá 5 segundos y prendelos")
                        Text("Puede apagarse solo después de una actualización de los lentes.")
                            .font(.caption).foregroundStyle(Color.hudMuted)
                    }
                    Section(hud: "2 · Vinculalos acá") {
                        step(3, "Ajustes → “Vincular lentes con Meta AI”")
                        step(4, "Aceptá en Meta AI y volvé a esta app")
                        step(5, "Abajo a la derecha elegí “Lentes” y aceptá el permiso de cámara")
                    }
                    Section(hud: "Consejos") {
                        Text("Dejá las patillas abiertas: si las cerrás, la cámara se corta.")
                        Text("Mientras la cámara está prendida, un toque en la patilla la pausa y otro la reanuda.")
                        Text("Con “Botón de los lentes”: mantené apretado el botón de fotos para hablar, o apretalo corto para que Claude te diga qué ves.")
                        Text("Mantener apretada la patilla corta la conexión con la app. Vuelve sola en unos segundos.")
                        Text("Para leer texto o un tablero, acercate y buscá buena luz.")
                        Text("Con menos de 10 % de batería, los lentes no prenden la cámara.")
                    }
                    Section(hud: "¿Problemas?") {
                        Text("No los encuentra: fijate que estén prendidos, abiertos y conectados en Meta AI.")
                        Text("“Device not available”: apagá y prendé los lentes, y volvé a conectarlos.")
                        linkRow("Documentación de Meta", "https://wearables.developer.meta.com/docs/develop/")
                    }
                }
                .hudSection()
            }
            .hudList()
            .navigationTitle("Guía de los lentes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Listo") { dismiss() }.fontWeight(.semibold) }
            }
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            HUDStepBadge(number: number)
            Text(text)
        }
    }

    @ViewBuilder
    private func linkRow(_ title: String, _ urlString: String) -> some View {
        if let url = URL(string: urlString) {
            Link(destination: url) { Label(title, systemImage: "arrow.up.right.square") }
        }
    }
}
