import Foundation
import Network

/// Connection to the PC: a WebSocket to the channel server of the Claude Code session there.
///
/// The PC is addressed by its Tailscale name, so the same address works at home and away. A second
/// address is optional; the app tries them in order and sticks with the one that responds.
/// A lost connection is retried forever (with a capped pause) until the user disconnects.
@MainActor
final class ClaudeBridge: NSObject, ObservableObject {
    enum ConnectionState: Equatable {
        case disconnected
        case connecting
        case connected
        case failed(String)
    }

    @Published private(set) var state: ConnectionState = .disconnected
    /// Connected via the on-the-go address (Tailscale) instead of the home Wi-Fi
    @Published private(set) var isRemote = false
    var isConnected: Bool { state == .connected }

    // MARK: Callbacks to the ViewModel

    struct Reply {
        let id: String
        let text: String
        let replyTo: String?
        let attachments: [Attachment]
        /// Reply to a live-watching frame
        let isWatch: Bool
    }

    /// Live watching as the PC reports it
    struct WatchUpdate {
        let active: Bool
        let goal: String?
        /// Why it is off: user, timeout, disconnected, claude, off
        let reason: String?
        /// Interval, timeout, resolution … (from glasses.config.json on the PC)
        let wire: [String: Any]
    }

    var onReply: ((Reply) -> Void)?
    var onEdit: ((_ id: String, _ text: String) -> Void)?
    var onAck: ((String) -> Void)?
    /// What happens to a photo on its way to the PC (shown in the conversation)
    var onPhotoProgress: ((String) -> Void)?
    /// Message ids whose delivery confirmation `sendPhoto` is waiting for / has received
    private var awaitedAcks: Set<String> = []
    private var receivedAcks: Set<String> = []
    var onCaptureRequest: ((_ id: String, _ reason: String?) -> Void)?
    var onPermissionRequest: ((PermissionRequest) -> Void)?
    var onPermissionResolved: ((String) -> Void)?
    var onPhoneAction: ((PhoneAction) -> Void)?
    /// Claude remembered or forgot something (on the PC): op = "add" | "remove"
    var onMemory: ((_ op: String, _ items: [String]) -> Void)?
    var onServerError: ((String) -> Void)?
    var onWatch: ((WatchUpdate) -> Void)?
    /// News about the chess game the PC is following
    var onChess: ((ChessCoach.Event) -> Void)?
    /// The word that lets a risky action through, as the PC expects it
    private(set) var confirmWord = ConfirmWord.fallback
    /// Phone actions the PC has switched on ("phoneActions" in glasses.config.json)
    private(set) var enabledPhoneActions = PhoneAction.Kind.defaultEnabled
    var onConnected: (() -> Void)?
    var onDisconnected: (() -> Void)?

    private var config: ClaudeConfig
    private var urlSession: URLSession?
    private var webSocket: URLSessionWebSocketTask?
    private var reconnectAttempts = 0
    private var reconnectWork: DispatchWorkItem?
    private var isManualDisconnect = false
    /// Set on 401/429 – then do not reconnect endlessly, leave the message in place
    private var authFailure: String?
    /// The PC refused the token: only scanning the QR code again helps, waiting does not
    var needsPairing: Bool { authFailure != nil }
    private var pingTimer: Timer?
    /// Longest pause between two reconnect attempts
    private let maxReconnectDelay: TimeInterval = 30
    /// WebSocket close code of the PC after the token was rotated
    private static let tokenRotatedCloseCode = 4001

    /// Address currently being connected to or connected with
    private var activeHost = ""
    /// Addresses of the current round not yet tried
    private var hostQueue: [String] = []
    /// Addresses of the current round that did not answer, with the reason – shown when the whole round failed
    private var attemptFailures: [AddressFailure] = []
    /// Does the iPhone currently have Wi-Fi (or a cable)?
    private var onLocalNetwork = true
    private var networkReachable = true
    private let pathMonitor = NWPathMonitor()

    init(config: ClaudeConfig) {
        self.config = config
        super.init()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let local = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
                || path.availableInterfaces.contains { $0.type == .wifi || $0.type == .wiredEthernet }
            let reachable = path.status == .satisfied
            Task { @MainActor [weak self] in self?.networkChanged(local: local, reachable: reachable) }
        }
        pathMonitor.start(queue: .main)
    }

    /// Settings with the address currently in use
    private var activeConfig: ClaudeConfig { config.using(host: activeHost) }

    /// Order of addresses: the PC address (Tailscale name) first, then the second address (Tailscale IP).
    /// Both go through Tailscale, so the order is the same on Wi-Fi and on mobile data.
    private var candidateHosts: [String] {
        let first = config.gatewayHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let second = config.remoteHost.trimmingCharacters(in: .whitespacesAndNewlines)
        return config.hasRemoteHost ? [first, second] : [first]
    }

    /// Network changed (Wi-Fi ↔ mobile data, Tailscale on): retry a connection that was given up.
    private func networkChanged(local: Bool, reachable: Bool) {
        let changed = local != onLocalNetwork || reachable != networkReachable
        onLocalNetwork = local
        networkReachable = reachable
        guard changed, reachable, !isManualDisconnect, authFailure == nil else { return }
        // A working connection is left alone: both addresses go through Tailscale, which survives the change by itself
        guard case .failed = state else { return }
        // Network is back or changed: don't wait for the next scheduled attempt
        reconnectAttempts = 0
        reconnectWork?.cancel()
        reconnectWork = nil
        hostQueue.removeAll()
        openWebSocket()
    }

    func updateConfig(_ config: ClaudeConfig) {
        let needsReconnect = config.gatewayHost != self.config.gatewayHost
            || config.remoteHost != self.config.remoteHost
            || config.gatewayPort != self.config.gatewayPort
            || config.channelToken != self.config.channelToken
        self.config = config
        if needsReconnect && state != .disconnected { disconnect() }
    }

    // MARK: - Connecting

    func connect() async {
        isManualDisconnect = false
        reconnectAttempts = 0
        hostQueue.removeAll()
        openWebSocket()
    }

    func disconnect() {
        isManualDisconnect = true
        reconnectWork?.cancel()
        reconnectWork = nil
        closeSocket()
        hostQueue.removeAll()
        isRemote = false
        state = .disconnected
        onDisconnected?()
    }

    private func openWebSocket() {
        // New round: all addresses in the current order
        if hostQueue.isEmpty {
            hostQueue = candidateHosts
            attemptFailures.removeAll()
        }
        activeHost = hostQueue.removeFirst()
        guard let wsURL = activeConfig.wsURL else {
            state = .failed("Falta la dirección de la PC. Escaneá el código QR del panel")
            return
        }
        guard !config.channelToken.isEmpty else {
            state = .failed("Falta la clave. Escaneá el código QR del panel")
            return
        }
        closeSocket()
        authFailure = nil
        state = .connecting
        // Release the old session – previously sessions with their delegate stuck around on every reconnect
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        urlSession = session
        var request = URLRequest(url: wsURL)
        request.setValue("Bearer \(config.channelToken)", forHTTPHeaderField: "Authorization")
        // Keep it short: if the PC is not at this address, the next one is tried right away
        request.timeoutInterval = 6
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = 16 * 1024 * 1024
        webSocket = task
        task.resume()
        receive(on: task)
    }

    private func closeSocket() {
        pingTimer?.invalidate()
        pingTimer = nil
        webSocket?.cancel(with: .goingAway, reason: nil)
        webSocket = nil
        urlSession?.invalidateAndCancel()
        urlSession = nil
    }

    // MARK: - Receiving

    private func receive(on task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self, task === self.webSocket else { return } // ignore stale connection
                switch result {
                case .success(.string(let text)):
                    self.handle(text)
                    self.receive(on: task)
                case .success(.data(let data)):
                    self.handle(String(decoding: data, as: UTF8.self))
                    self.receive(on: task)
                case .success:
                    self.receive(on: task)
                case .failure(let error):
                    print("[Connection] Receive ended: \(error.localizedDescription)")
                    self.connectionLost(reason: error.localizedDescription)
                }
            }
        }
    }

    private func handle(_ text: String) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else { return }

        switch type {
        case "status":
            if json["status"] as? String == "connected" {
                isRemote = activeHost != config.gatewayHost.trimmingCharacters(in: .whitespacesAndNewlines)
                hostQueue.removeAll()
                state = .connected
                reconnectAttempts = 0
                startPingTimer()
                if let word = json["confirm_word"] as? String, !word.isEmpty { confirmWord = word }
                if let names = json["phone_actions"] as? [String] {
                    enabledPhoneActions = Set(names.compactMap(PhoneAction.Kind.init(rawValue:)))
                }
                onConnected?()
                if let wire = json["watch"] as? [String: Any] { reportWatch(wire) }
            }
        case "watch":
            reportWatch(json)
        case "chess":
            guard let name = json["event"] as? String else { return }
            onChess?(ChessCoach.Event(
                name: name,
                frame: json["frame"] as? String,
                say: json["say"] as? String,
                text: json["text"] as? String,
                rows: json["rows"] as? [String],
                isYourTurn: json["your_turn"] as? Bool,
                needsAnother: json["again"] as? Bool ?? false,
                hint: json["hint"] as? String
            ))
        case "ack":
            if let id = json["id"] as? String {
                if awaitedAcks.contains(id) { receivedAcks.insert(id) }
                onAck?(id)
            }
        case "reply":
            let files = (json["files"] as? [[String: Any]] ?? []).compactMap { f -> Attachment? in
                guard let name = f["name"] as? String, let url = f["url"] as? String else { return nil }
                return Attachment(name: name, path: url)
            }
            onReply?(Reply(
                id: json["id"] as? String ?? UUID().uuidString,
                text: json["text"] as? String ?? "",
                replyTo: json["reply_to"] as? String,
                attachments: files,
                isWatch: json["watch"] as? Bool ?? false
            ))
        case "edit":
            if let id = json["id"] as? String, let newText = json["text"] as? String { onEdit?(id, newText) }
        case "capture_request":
            if let id = json["id"] as? String { onCaptureRequest?(id, json["reason"] as? String) }
        case "permission_request":
            if let id = json["request_id"] as? String {
                onPermissionRequest?(PermissionRequest(
                    id: id,
                    toolName: json["tool_name"] as? String ?? "Tool",
                    description: json["description"] as? String ?? "",
                    inputPreview: json["input_preview"] as? String ?? ""
                ))
            }
        case "permission_resolved":
            if let id = json["request_id"] as? String { onPermissionResolved?(id) }
        case "phone_action":
            guard let id = json["id"] as? String,
                  let kind = (json["action"] as? String).flatMap(PhoneAction.Kind.init(rawValue:)) else { return }
            onPhoneAction?(PhoneAction(
                id: id, kind: kind,
                durationSeconds: json["duration_seconds"] as? Int,
                time: json["time"] as? String,
                date: json["date"] as? String,
                label: json["label"] as? String,
                contact: json["contact"] as? String,
                number: json["number"] as? String,
                text: json["text"] as? String,
                destination: json["destination"] as? String
            ))
        case "memory":
            guard let op = json["op"] as? String, let items = json["items"] as? [String] else { return }
            onMemory?(op, items)
        case "error":
            onServerError?(json["message"] as? String ?? "Unknown server error")
        default:
            break
        }
    }

    private func reportWatch(_ wire: [String: Any]) {
        onWatch?(WatchUpdate(
            active: wire["active"] as? Bool ?? false,
            goal: wire["goal"] as? String,
            reason: wire["reason"] as? String,
            wire: wire
        ))
    }

    // MARK: - Reconnecting

    private func connectionLost(reason: String? = nil) {
        let wasConnecting = state == .connecting
        if wasConnecting {
            attemptFailures.append(AddressFailure(host: activeHost, reason: reason ?? "se cerró la conexión"))
        }
        closeSocket()
        if let authFailure {
            state = .failed(authFailure)
            return
        }
        guard state != .disconnected else { return }
        // PC not reachable at this address → immediately try the next one (the Tailscale IP)
        if wasConnecting, !hostQueue.isEmpty, !isManualDisconnect {
            openWebSocket()
            return
        }
        hostQueue.removeAll()
        isRemote = false
        // Say which address failed and why – "not reachable" alone hides causes like a blocked insecure connection
        state = .failed(wasConnecting ? ([unreachableMessage] + attemptFailures.map(\.summary)).joined(separator: "\n") : "Se cortó la conexión con la PC")
        onDisconnected?()
        scheduleReconnect()
    }

    private var unreachableMessage: String {
        if config.hasRemoteHost { return "No encuentro la PC. ¿Está prendida y con Tailscale activo en los dos?" }
        return onLocalNetwork
            ? "No encuentro la PC. ¿Está abierta la ventana de start-glasses?"
            : "Fuera de casa hace falta Tailscale para llegar a la PC"
    }

    /// Exponential backoff up to `maxReconnectDelay`, then it keeps trying at that pace –
    /// the PC may be asleep or the phone without network for a while.
    private func scheduleReconnect() {
        guard !isManualDisconnect, authFailure == nil, reconnectWork == nil else { return }
        reconnectAttempts += 1
        let delay = min(pow(2.0, Double(min(reconnectAttempts, 6) - 1)), maxReconnectDelay)
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.reconnectWork = nil
                guard !self.isManualDisconnect, self.authFailure == nil else { return }
                self.openWebSocket()
            }
        }
        reconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func startPingTimer() {
        pingTimer?.invalidate()
        pingTimer = Timer.scheduledTimer(withTimeInterval: 25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let socket = self?.webSocket else { return }
                socket.sendPing { error in
                    guard let error else { return }
                    print("[Connection] Ping failed: \(error.localizedDescription)")
                    // Don't leave a dead connection standing (e.g. tunnel gone)
                    Task { @MainActor [weak self] in
                        guard let self, socket === self.webSocket else { return }
                        self.connectionLost()
                    }
                }
            }
        }
    }

    // MARK: - Sending (channel)

    struct Outgoing {
        let id: String
        let text: String
        let source: FrameSourceType
        let mode: VisionMode
        var image: Data?
        /// Second and third photo of the same question
        var moreImages: [Data] = []
        var inReplyTo: String?
        /// A live-watching frame (no words from the user)
        var isWatch = false
        /// A picture for the chess game (no words from the user)
        var isChess = false
        /// The user pressed the button because the opponent has moved
        var isPressed = false

        /// "image2", "image3" – names the PC expects
        var numberedImages: [(key: String, image: Data)] {
            moreImages.enumerated().map { ("image\($0.offset + 2)", $0.element) }
        }
    }

    /// Sends over the WebSocket; large images via HTTP upload (avoids Base64 bloat).
    func send(_ message: Outgoing) async throws {
        guard state == .connected else { throw BridgeError.notConnected }
        if let image = message.image, image.count > 100_000, !message.isWatch {
            do {
                try await upload(message, image: image)
                return
            } catch let error as BridgeError where error.isRefusal {
                throw error
            } catch {
                print("[Connection] Upload failed, sending via WebSocket: \(error.localizedDescription)")
            }
        }
        try await sendJSON(webSocketPayload(for: message))
    }

    private func webSocketPayload(for message: Outgoing) -> [String: Any] {
        var payload: [String: Any] = [
            "type": "message",
            "id": message.id,
            "text": message.text,
            "source": message.source.wireName,
            "mode": message.mode.name,
            "mode_prompt": message.mode.systemPrompt,
        ]
        if let image = message.image { payload["image"] = image.base64EncodedString() }
        for (key, image) in message.numberedImages { payload[key] = image.base64EncodedString() }
        if let reply = message.inReplyTo { payload["in_reply_to"] = reply }
        if message.isWatch { payload["watch"] = true }
        if message.isChess { payload["chess"] = true }
        if message.isPressed { payload["pressed"] = true }
        return payload
    }

    /// Delivers a photo and does not give up at the first problem: while the glasses transfer it, the iPhone may
    /// change networks, so a single attempt can get lost. Upload to each address, then the WebSocket –
    /// it only counts once the PC has confirmed it.
    func sendPhoto(_ message: Outgoing) async throws {
        guard let image = message.image else {
            try await send(message)
            return
        }
        var lastError: Error = BridgeError.notConnected
        for host in candidateHosts where !host.isEmpty {
            guard await waitUntilConnected(seconds: photoReconnectWait) else { continue }
            do {
                try await upload(message, image: image, host: host)
                return
            } catch let error as BridgeError where error.isRefusal {
                // The PC did answer: wrong token or photo too large. Another way would end the same
                throw error
            } catch {
                lastError = error
                onPhotoProgress?("No pude subir la foto, pruebo de nuevo: \(error.localizedDescription)")
            }
        }
        guard await waitUntilConnected(seconds: photoReconnectWait) else { throw lastError }
        if await sendConfirmed(message) { return }
        // The socket looks open but nothing gets through – start over with a fresh one, once
        onPhotoProgress?("La PC no confirmó la foto. Me reconecto")
        connectionLost()
        guard await waitUntilConnected(seconds: photoReconnectWait) else { throw lastError }
        guard await sendConfirmed(message) else { throw lastError }
    }

    /// A question without a photo: waits for a dropped connection to come back and counts only once the PC
    /// has confirmed it. The PC recognizes a repeated id, so Claude never gets the question twice.
    func sendQuestion(_ message: Outgoing) async throws {
        guard await waitUntilConnected(seconds: photoReconnectWait) else { throw BridgeError.notConnected }
        if await sendConfirmed(message, wait: questionAckWait) { return }
        connectionLost()
        guard await waitUntilConnected(seconds: photoReconnectWait),
              await sendConfirmed(message, wait: photoAckWait) else { throw BridgeError.notConnected }
    }

    private var questionAckWait: TimeInterval { 5 }

    /// Longest wait for a lost connection to come back while a photo is waiting
    private var photoReconnectWait: TimeInterval { 25 }
    /// Longest wait for the PC to confirm a photo sent over the WebSocket
    private var photoAckWait: TimeInterval { 20 }

    private func waitUntilConnected(seconds: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while state != .connected, Date() < deadline {
            guard !isManualDisconnect, authFailure == nil else { return false }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return state == .connected
    }

    /// Sends over the WebSocket and waits for the delivery confirmation. Never hangs, even if the socket is dead.
    private func sendConfirmed(_ message: Outgoing, wait: TimeInterval? = nil) async -> Bool {
        awaitedAcks.insert(message.id)
        defer {
            awaitedAcks.remove(message.id)
            receivedAcks.remove(message.id)
        }
        let payload = webSocketPayload(for: message)
        Task { [weak self] in
            do {
                try await self?.sendJSON(payload)
            } catch {
                print("[Connection] Sending the photo failed: \(error.localizedDescription)")
            }
        }
        let deadline = Date().addingTimeInterval(wait ?? photoAckWait)
        while !receivedAcks.contains(message.id), Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return receivedAcks.contains(message.id)
    }

    /// Live watching on (with what to watch for) / off
    func sendWatchStart(goal: String?) async throws {
        var payload: [String: Any] = ["type": "watch_start"]
        if let goal { payload["goal"] = goal }
        try await sendJSON(payload)
    }

    func sendWatchStop() async throws {
        try await sendJSON(["type": "watch_stop"])
    }

    /// Follow a chess game: `side` is "w" or "b"
    func sendChessStart(side: String) async throws {
        try await sendJSON(["type": "chess_start", "color": side])
    }

    func sendChessStop(review: Bool) async throws {
        try await sendJSON(["type": "chess_stop", "review": review])
    }

    /// Report the result of a phone action back to Claude
    func sendActionResult(id: String, result: ActionResult) async throws {
        try await sendJSON(["type": "action_result", "id": id, "ok": result.ok, "message": result.message])
    }

    /// Answer to a read-back. The PC only accepts "allow" together with the confirmation word.
    func sendPermission(requestId: String, allow: Bool) async throws {
        try await sendJSON([
            "type": "permission", "request_id": requestId,
            "behavior": allow ? "allow" : "deny", "phrase": allow ? confirmWord : "no",
        ])
    }

    /// Memory list to the PC – Claude gets it with the next message (only in the PC's memory)
    func sendMemory(_ items: [String], enabled: Bool) async throws {
        guard state == .connected else { return }
        try await sendJSON(["type": "memory_sync", "items": enabled ? items : [], "enabled": enabled])
    }

    private func sendJSON(_ payload: [String: Any]) async throws {
        guard let socket = webSocket else { throw BridgeError.notConnected }
        let data = try JSONSerialization.data(withJSONObject: payload)
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
    }

    /// `host`: upload to this address of the PC instead of the one currently in use
    private func upload(_ message: Outgoing, image: Data, host: String? = nil) async throws {
        let target = host.map { config.using(host: $0) } ?? activeConfig
        guard let url = target.uploadURL else { throw BridgeError.notConfigured }
        var request = authorizedRequest(url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        let boundary = "RayBanClaude-\(UUID().uuidString)"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var fields: [(String, String)] = [
            ("id", message.id), ("text", message.text), ("source", message.source.wireName),
            ("mode", message.mode.name), ("mode_prompt", message.mode.systemPrompt),
        ]
        if let reply = message.inReplyTo { fields.append(("in_reply_to", reply)) }
        if message.isChess { fields.append(("chess", "1")) }
        if message.isPressed { fields.append(("pressed", "1")) }

        var body = Data()
        for (key, value) in fields {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n".utf8))
        }
        for (key, photo) in [("image", image)] + message.numberedImages {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"; filename=\"frame.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
            body.append(photo)
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        request.httpBody = body

        // A limit for the whole upload: the request timeout alone starts over with every byte that trickles through
        let limits = URLSessionConfiguration.ephemeral
        limits.timeoutIntervalForRequest = 15
        limits.timeoutIntervalForResource = 25
        let session = URLSession(configuration: limits)
        defer { session.finishTasksAndInvalidate() }
        let (_, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // The server responds with 202 (previously only 204 was accepted)
        guard (200...299).contains(status) else { throw BridgeError.http(status) }
    }

    // MARK: - Helpers

    /// Request with the token as Bearer header
    func authorizedRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(config.channelToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    func fileRequest(_ path: String) -> URLRequest? {
        activeConfig.fileURL(path).map(authorizedRequest)
    }

    /// Result of `checkAuthorized()`: the address that answered, and the ones tried before it that did not.
    struct CheckResult {
        let host: String
        let failures: [AddressFailure]
    }

    /// Checks reachability AND token (the public /health endpoint alone is not enough for that).
    /// Tries the PC address first and falls back to the second address, like the WebSocket does.
    /// Throws `BridgeError.addressesFailed` naming every address that failed and why.
    func checkAuthorized() async throws -> CheckResult {
        var failures: [AddressFailure] = []
        for host in candidateHosts {
            guard !host.isEmpty, let url = config.using(host: host).authCheckURL else { continue }
            var request = authorizedRequest(url)
            request.timeoutInterval = 8
            do {
                let (_, response) = try await URLSession.shared.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 200 { return CheckResult(host: host, failures: failures) }
                // The PC answered at this address but refused (token, lockout …) – another address would say the same
                failures.append(AddressFailure(host: host, reason: BridgeError.http(status).localizedDescription))
                throw BridgeError.addressesFailed(failures)
            } catch let error as BridgeError {
                throw error
            } catch {
                failures.append(AddressFailure(host: host, reason: error.localizedDescription))
            }
        }
        guard !failures.isEmpty else { throw BridgeError.notConfigured }
        throw BridgeError.addressesFailed(failures)
    }
}

// MARK: - WebSocket delegate

extension ClaudeBridge: URLSessionWebSocketDelegate {
    nonisolated func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                                didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        let code = closeCode.rawValue
        Task { @MainActor [weak self] in
            guard let self, webSocketTask === self.webSocket else { return }
            if code == Self.tokenRotatedCloseCode {
                self.authFailure = "La clave cambió en la PC. Escaneá de nuevo el código QR"
            }
            self.connectionLost()
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let response = task.response as? HTTPURLResponse, response.statusCode == 401 || response.statusCode == 429 else { return }
        let status = response.statusCode
        Task { @MainActor [weak self] in
            guard let self else { return }
            let message = BridgeError.http(status).localizedDescription
            self.authFailure = message // wrong token: don't retry endlessly
            self.reconnectWork?.cancel()
            self.reconnectWork = nil
            self.state = .failed(message)
        }
    }
}

/// One address of the PC that did not work, and why
struct AddressFailure: Equatable {
    let host: String
    let reason: String

    var summary: String { "\(host): \(reason)" }
}

enum BridgeError: LocalizedError {
    case notConnected
    case notConfigured
    case http(Int)
    /// Every address that was tried, each with its reason
    case addressesFailed([AddressFailure])

    /// The PC answered and said no (4xx) – trying the same again is pointless
    var isRefusal: Bool {
        if case .http(let code) = self { return (400..<500).contains(code) }
        return false
    }

    var errorDescription: String? {
        switch self {
        case .notConnected: return "Sin conexión con la PC"
        case .notConfigured: return "Falta la dirección de la PC. Escaneá el código QR del panel"
        case .http(401): return "Clave incorrecta. Escaneá de nuevo el código QR"
        case .http(413): return "La foto es demasiado grande"
        case .http(429): return "Demasiados intentos fallidos. Esperá 15 minutos"
        case .http(503): return "Claude está saturado. Probá en un momento"
        case .http(let code): return "La PC respondió con el error \(code)"
        case .addressesFailed(let failures): return failures.map(\.summary).joined(separator: "\n")
        }
    }
}
