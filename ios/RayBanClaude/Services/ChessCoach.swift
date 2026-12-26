import Combine
import Foundation

/// Follows a chess game hands-free: takes a picture, lets the PC read the board, waits for the answer, repeats.
/// The PC works out the moves with the rules and Stockfish and says only the next move.
@MainActor
final class ChessCoach: ObservableObject {
    enum Side: String, CaseIterable, Identifiable {
        case white = "w"
        case black = "b"
        var id: String { rawValue }
        var label: String { self == .white ? "Blancas" : "Negras" }
    }

    /// What the PC reports about the game (see `ChessWire` in channel/server.ts)
    struct Event {
        let name: String
        let frame: String?
        let say: String?
        let text: String?
        let rows: [String]?
        let isYourTurn: Bool?
    }

    @Published private(set) var isRunning = false
    @Published private(set) var side: Side = .white
    /// Board as the PC follows it, seen from the user's side – empty until the PC has answered
    @Published private(set) var rows: [String] = []
    @Published private(set) var isYourTurn = false
    /// Last suggested move, written ("Caballo g1 → f3")
    @Published private(set) var moveText = ""
    @Published private(set) var status = ""
    @Published private(set) var review = ""
    /// The game ended on the board and can still be reviewed
    @Published private(set) var canReview = false

    /// The glasses' camera, the way to the PC and the voice – set by the view model
    var takePicture: () async -> Data? = { nil }
    var sendPicture: (_ id: String, _ picture: Data) async throws -> Void = { _, _ in }
    var sendStart: (Side) async throws -> Void = { _ in }
    var sendStop: (_ review: Bool) async throws -> Void = { _ in }
    var say: (String) -> Void = { _ in }
    /// The user is talking or Claude is speaking: no picture right now
    var isBusy: () -> Bool = { false }

    private var loop: Task<Void, Never>?
    private var awaitedFrame: String?
    private var lastSaid = ""

    /// Without an answer from the PC, the next picture is taken after this time
    private static let answerLimit: TimeInterval = 45
    /// Pause between two pictures: after a suggestion the user needs a moment to make the move
    private static let pauseOnYourTurn: TimeInterval = 4
    private static let pauseOtherwise: TimeInterval = 2
    /// Forgotten games end by themselves (battery, Claude quota)
    private static let gameLimit: TimeInterval = 2 * 60 * 60
    private static let missesBeforeSpeaking = 3

    func start(as side: Side) {
        stopLoop()
        self.side = side
        isRunning = true
        rows = []
        moveText = ""
        review = ""
        canReview = false
        lastSaid = ""
        isYourTurn = side == .white
        status = "Empezando…"
        loop = Task { [weak self] in await self?.follow() }
    }

    func stop(withReview: Bool) {
        guard isRunning else { return }
        stopLoop()
        status = withReview ? "Repasando la partida…" : ""
        Task { try? await sendStop(withReview) }
    }

    /// After checkmate or a draw the pictures have stopped, but the PC still knows the game
    func requestReview() {
        guard canReview else { return }
        canReview = false
        status = "Repasando la partida…"
        Task { try? await sendStop(true) }
    }

    func repeatMove() {
        if !lastSaid.isEmpty { say(lastSaid) }
    }

    func handle(_ event: Event) {
        if event.name == "review" {
            review = event.say ?? ""
            status = ""
            say(review)
            return
        }
        guard isRunning else { return }
        if let rows = event.rows { self.rows = rows }
        if let isYourTurn = event.isYourTurn { self.isYourTurn = isYourTurn }
        switch event.name {
        case "move":
            moveText = event.text ?? event.say ?? ""
            status = "Te toca"
        case "over":
            moveText = event.say ?? ""
            stopLoop()
            canReview = true
            status = "Terminó la partida"
        case "stopped" where event.frame != nil:
            // The program on the PC was restarted and no longer knows the game
            stopLoop()
            status = "La PC se reinició. Tocá Empezar de nuevo"
        case "look":
            status = event.text ?? (isYourTurn ? "Te toca" : "Juega el rival")
        default:
            break
        }
        if let text = event.say {
            if event.name == "move" { lastSaid = text }
            say(text)
        }
        // Last, so the next picture is not taken before the move is being spoken
        if let frame = event.frame, frame == awaitedFrame { awaitedFrame = nil }
    }

    private func stopLoop() {
        isRunning = false
        loop?.cancel()
        loop = nil
        awaitedFrame = nil
    }

    private func follow() async {
        do {
            try await sendStart(side)
        } catch {
            stopLoop()
            status = "Sin conexión con la PC"
            return
        }
        let end = Date().addingTimeInterval(Self.gameLimit)
        var misses = 0
        while !Task.isCancelled, Date() < end {
            await wait(for: Self.gameLimit) { [weak self] in self?.isBusy() == false }
            guard !Task.isCancelled else { return }
            guard let picture = await takePicture() else {
                guard !Task.isCancelled else { return }
                misses += 1
                status = "Los lentes no mandaron la foto"
                if misses % Self.missesBeforeSpeaking == 0 { say("Los lentes no mandan la foto.") }
                await pause(Self.pauseOtherwise)
                continue
            }
            guard !Task.isCancelled else { return }
            misses = 0
            let id = "chess-\(UUID().uuidString.prefix(8))"
            awaitedFrame = id
            status = "Leyendo el tablero…"
            do {
                try await sendPicture(id, picture)
                await wait(for: Self.answerLimit) { [weak self] in self?.awaitedFrame != id }
            } catch {
                guard !Task.isCancelled else { return }
                status = "No pude mandar la foto. Pruebo de nuevo"
            }
            await pause(isYourTurn ? Self.pauseOnYourTurn : Self.pauseOtherwise)
        }
        if !Task.isCancelled { stop(withReview: false) }
    }

    private func pause(_ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private func wait(for seconds: TimeInterval, until isDone: () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !isDone(), !Task.isCancelled, Date() < deadline { await pause(0.2) }
    }

    /// Sample game for screenshots
    func showDemo() {
        rows = ["r.bqkbnr", "pppp.ppp", "..n.....", "....p...", "....P...", ".....N..", "PPPP.PPP", "RNBQKB.R"]
        isRunning = true
        isYourTurn = true
        moveText = "Alfil f1 → b5"
        status = "Te toca"
    }
}
