import Foundation

/// App settings. The app only ever talks to Claude Code on your own PC (channel server) –
/// there is no API key and no paid service in here.
struct ClaudeConfig: Codable, Equatable {
    /// PC address from the pairing QR code – the PC's Tailscale name, so it works at home and away
    var gatewayHost: String = ""
    /// Optional second address – the app tries it when the first one does not answer
    var remoteHost: String = ""
    var gatewayPort: Int = ClaudeConfig.defaultPort
    var videoFrameInterval: TimeInterval = 1.0
    var videoJPEGQuality: Double = 0.85
    var speechPauseThreshold: TimeInterval = 0.8
    /// Language for speech recognition and voice, e.g. "en-US"
    var speechLanguage: String = ClaudeConfig.defaultLanguage
    /// Automatically listen again after Claude's reply (hands-free with the glasses)
    var autoListen: Bool = true
    /// Wake word "Hey Claude" / "Claudi" – the app waits hands-free for you
    var wakeWordEnabled: Bool = true
    /// Memory: Claude remembers what you tell it about yourself (stored only on this iPhone)
    var memoryEnabled: Bool = true
    /// Pocket mode: listen for "Hey Claude" even when the iPhone is locked (like Meta AI)
    var listenWhenLocked: Bool = true
    /// Don't auto-lock the display while the app is open (uses more battery)
    var keepScreenOn: Bool = false
    /// Glasses gestures: double tap = listen, capture button = "What do you see?" (keeps the session open).
    /// Off by default – experimental until tested on real glasses.
    var glassesGestures: Bool = false
    /// After an answer, wait this long for a follow-up question
    var followUpSeconds: TimeInterval = 3
    /// Voice chosen by the user (identifier of an installed iPhone voice), empty = best one for the language
    var voiceIdentifier: String = ""
    /// Speaking rate as AVSpeechUtterance expects it (0.5 = normal)
    var voiceRate: Double = ClaudeConfig.normalVoiceRate

    /// WhatsApp number the video call button opens
    var videoCallNumber: String = ""
    /// Automatic chess: say the move through the iPhone speaker instead of the glasses
    var chessOnSpeaker: Bool = false
    /// Automatic chess: look at the board only when the user presses the button
    var chessOnPress: Bool = false

    /// Automatic chess: only a nudge instead of the move
    var chessHints: Bool = false
    /// Light, dark or like the iPhone
    var appearance: Appearance = .system
    /// Answers appear only on the screen, nothing is spoken
    var isSilent: Bool = false
    /// Soft tone while Claude takes longer to answer
    var thinkingSound: Bool = true

    static let normalVoiceRate = 0.5
    static let voiceRates = 0.36...0.62
    /// Settings saved before this version still carry the old, slower speech pause
    private static let currentVersion = 2
    private static let oldSpeechPause = 1.5

    // The token is stored in the Keychain, not in UserDefaults
    var channelToken: String = ""

    static let defaultPort = 18790
    static let supportedLanguages: [(code: String, name: String)] = [
        ("es-MX", "Español (México)"), ("es-US", "Español (EE. UU.)"), ("es-ES", "Español (España)"),
        ("en-US", "Inglés (EE. UU.)"), ("en-GB", "Inglés (Reino Unido)"),
        ("de-DE", "Alemán"), ("de-AT", "Alemán (Austria)"), ("de-CH", "Alemán (Suiza)"), ("fr-FR", "Francés"),
        ("it-IT", "Italiano"), ("tr-TR", "Turco"), ("pl-PL", "Polaco"),
    ]

    static var defaultLanguage: String {
        let preferred = Locale.preferredLanguages.first ?? "es-MX"
        return supportedLanguages.first { preferred.hasPrefix($0.code) }?.code
            ?? supportedLanguages.first { preferred.hasPrefix(String($0.code.prefix(2))) }?.code
            ?? "es-MX"
    }

    private enum CodingKeys: String, CodingKey {
        case gatewayHost, remoteHost, gatewayPort, videoFrameInterval, videoJPEGQuality
        case speechPauseThreshold, speechLanguage, autoListen, wakeWordEnabled
        case memoryEnabled, listenWhenLocked, keepScreenOn
        case glassesGestures
        case followUpSeconds, voiceIdentifier, voiceRate, settingsVersion, videoCallNumber, chessOnSpeaker, chessOnPress
        case chessHints, appearance, isSilent, thinkingSound
    }

    var isConfigured: Bool { baseURL != nil && !channelToken.isEmpty }

    // MARK: - URLs (never force-unwrapped – invalid input must not crash)

    private func url(scheme: String, path: String) -> URL? {
        let host = gatewayHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, (1...65535).contains(gatewayPort) else { return nil }
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = host
        comps.port = gatewayPort
        comps.path = path
        return comps.url
    }

    var baseURL: URL? { url(scheme: "http", path: "") }
    var wsURL: URL? { url(scheme: "ws", path: "/ws") }
    var uploadURL: URL? { url(scheme: "http", path: "/upload") }
    /// Endpoint that requires a valid token – used to test pairing
    var authCheckURL: URL? { url(scheme: "http", path: "/api/status") }

    func fileURL(_ path: String) -> URL? {
        guard path.hasPrefix("/files/") else { return nil }
        return url(scheme: "http", path: path)
    }

    /// The same settings, but with a different PC address
    func using(host: String) -> ClaudeConfig {
        guard !host.isEmpty else { return self }
        var copy = self
        copy.gatewayHost = host
        return copy
    }

    /// Is a second address stored?
    var hasRemoteHost: Bool {
        let remote = remoteHost.trimmingCharacters(in: .whitespacesAndNewlines)
        return !remote.isEmpty && remote != gatewayHost.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Saving / Loading

    private static let storageKey = "RayBanClaudeConfig"

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
        KeychainStore.set(channelToken, for: .channelToken)
    }

    static func load() -> ClaudeConfig {
        var config = UserDefaults.standard.data(forKey: storageKey)
            .flatMap { try? JSONDecoder().decode(ClaudeConfig.self, from: $0) } ?? ClaudeConfig()
        config.channelToken = KeychainStore.get(.channelToken)
        return config
    }
}

extension ClaudeConfig {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = ClaudeConfig()
        gatewayHost = try c.decodeIfPresent(String.self, forKey: .gatewayHost) ?? defaults.gatewayHost
        remoteHost = try c.decodeIfPresent(String.self, forKey: .remoteHost) ?? defaults.remoteHost
        gatewayPort = try c.decodeIfPresent(Int.self, forKey: .gatewayPort) ?? defaults.gatewayPort
        videoFrameInterval = try c.decodeIfPresent(TimeInterval.self, forKey: .videoFrameInterval) ?? defaults.videoFrameInterval
        videoJPEGQuality = try c.decodeIfPresent(Double.self, forKey: .videoJPEGQuality) ?? defaults.videoJPEGQuality
        speechPauseThreshold = try c.decodeIfPresent(TimeInterval.self, forKey: .speechPauseThreshold) ?? defaults.speechPauseThreshold
        speechLanguage = try c.decodeIfPresent(String.self, forKey: .speechLanguage) ?? defaults.speechLanguage
        autoListen = try c.decodeIfPresent(Bool.self, forKey: .autoListen) ?? defaults.autoListen
        wakeWordEnabled = try c.decodeIfPresent(Bool.self, forKey: .wakeWordEnabled) ?? defaults.wakeWordEnabled
        memoryEnabled = try c.decodeIfPresent(Bool.self, forKey: .memoryEnabled) ?? defaults.memoryEnabled
        listenWhenLocked = try c.decodeIfPresent(Bool.self, forKey: .listenWhenLocked) ?? defaults.listenWhenLocked
        keepScreenOn = try c.decodeIfPresent(Bool.self, forKey: .keepScreenOn) ?? defaults.keepScreenOn
        glassesGestures = try c.decodeIfPresent(Bool.self, forKey: .glassesGestures) ?? defaults.glassesGestures
        followUpSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .followUpSeconds) ?? defaults.followUpSeconds
        voiceIdentifier = try c.decodeIfPresent(String.self, forKey: .voiceIdentifier) ?? defaults.voiceIdentifier
        voiceRate = try c.decodeIfPresent(Double.self, forKey: .voiceRate) ?? defaults.voiceRate
        videoCallNumber = try c.decodeIfPresent(String.self, forKey: .videoCallNumber) ?? defaults.videoCallNumber
        chessOnSpeaker = try c.decodeIfPresent(Bool.self, forKey: .chessOnSpeaker) ?? defaults.chessOnSpeaker
        chessOnPress = try c.decodeIfPresent(Bool.self, forKey: .chessOnPress) ?? defaults.chessOnPress
        chessHints = try c.decodeIfPresent(Bool.self, forKey: .chessHints) ?? defaults.chessHints
        appearance = (try? c.decodeIfPresent(Appearance.self, forKey: .appearance)) ?? defaults.appearance
        isSilent = try c.decodeIfPresent(Bool.self, forKey: .isSilent) ?? defaults.isSilent
        thinkingSound = try c.decodeIfPresent(Bool.self, forKey: .thinkingSound) ?? defaults.thinkingSound
        let version = try c.decodeIfPresent(Int.self, forKey: .settingsVersion) ?? 1
        if version < Self.currentVersion, speechPauseThreshold == Self.oldSpeechPause {
            speechPauseThreshold = defaults.speechPauseThreshold
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.currentVersion, forKey: .settingsVersion)
        try c.encode(gatewayHost, forKey: .gatewayHost)
        try c.encode(remoteHost, forKey: .remoteHost)
        try c.encode(gatewayPort, forKey: .gatewayPort)
        try c.encode(videoFrameInterval, forKey: .videoFrameInterval)
        try c.encode(videoJPEGQuality, forKey: .videoJPEGQuality)
        try c.encode(speechPauseThreshold, forKey: .speechPauseThreshold)
        try c.encode(speechLanguage, forKey: .speechLanguage)
        try c.encode(autoListen, forKey: .autoListen)
        try c.encode(wakeWordEnabled, forKey: .wakeWordEnabled)
        try c.encode(memoryEnabled, forKey: .memoryEnabled)
        try c.encode(listenWhenLocked, forKey: .listenWhenLocked)
        try c.encode(keepScreenOn, forKey: .keepScreenOn)
        try c.encode(glassesGestures, forKey: .glassesGestures)
        try c.encode(followUpSeconds, forKey: .followUpSeconds)
        try c.encode(voiceIdentifier, forKey: .voiceIdentifier)
        try c.encode(voiceRate, forKey: .voiceRate)
        try c.encode(videoCallNumber, forKey: .videoCallNumber)
        try c.encode(chessOnSpeaker, forKey: .chessOnSpeaker)
        try c.encode(chessOnPress, forKey: .chessOnPress)
        try c.encode(chessHints, forKey: .chessHints)
        try c.encode(appearance, forKey: .appearance)
        try c.encode(isSilent, forKey: .isSilent)
        try c.encode(thinkingSound, forKey: .thinkingSound)
    }
}
