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
        /// The board could not be read: take another picture right away
        var needsAnother = false
        /// With a move: a nudge towards it, for players who want to find it themselves
        var hint: String?
    }

    @Published private(set) var isRunning = false
    @Published private(set) var side: Side = .white
    /// Looks only after a press of the button instead of all the time
    @Published private(set) var looksOnPress = false
    /// Board as the PC follows it, seen from the user's side – empty until the PC has answered
    @Published private(set) var rows: [String] = []
    @Published private(set) var isYourTurn = false
    /// Last suggested move, written ("Caballo g1 → f3")
    @Published private(set) var moveText = ""
    @Published private(set) var status = ""
    @Published private(set) var review = ""
    /// Only hints instead of moves – can change in the middle of a game
    @Published var hintsOnly = false { didSet { if hintsOnly != oldValue { isRevealed = false } } }
    /// Hint for the current move, empty if the PC does not send any
    @Published private(set) var hint = ""
    /// The user gave up on the hint and asked for the move
    @Published private(set) var isRevealed = false
    /// The game ended on the board and can still be reviewed
    @Published private(set) var canReview = false

    /// The glasses' camera, the way to the PC and the voice – set by the view model
    var takePicture: () async -> Data? = { nil }
    var sendPicture: (_ id: String, _ picture: Data, _ isPressed: Bool) async throws -> Void = { _, _, _ in }
    var sendStart: (Side) async throws -> Void = { _ in }
    var sendStop: (_ review: Bool) async throws -> Void = { _ in }
    var say: (String) -> Void = { _ in }
    /// Says a move: slowly and twice
    var sayMove: (String) -> Void = { _ in }
    /// Several pictures in a row failed
    var onTrouble: () -> Void = {}
    /// The user is talking or Claude is speaking: no picture right now
    var isBusy: () -> Bool = { false }

    private var loop: Task<Void, Never>?
    private var awaitedFrame: String?
    private var lastSaid = ""

    /// Without an answer from the PC, the next picture is taken after this time (Claude reads wooden boards, that takes longer)
    private static let answerLimit: TimeInterval = 45
    /// The PC reads this board by itself, in well under a second: then a missing answer is noticed much earlier
    private static let quickAnswerLimit: TimeInterval = 12
    private static let quickAnswer: TimeInterval = 5
    private var answersQuickly = false
    /// Pause between two pictures, so both players have time to move
    private let pauseBetweenLooks: TimeInterval
    /// Shorter after a picture that was no use
    private let pauseBeforeRetry: TimeInterval
    /// Still the user's turn after this time: say the move once more
    private let repeatAfter: TimeInterval
    /// Forgotten games end by themselves (battery, Claude quota)
    private static let gameLimit: TimeInterval = 2 * 60 * 60
    /// Talking never takes longer – a voice that got stuck must not stop the game
    private static let busyLimit: TimeInterval = 60
    private static let missesBeforeSpeaking = 3
    /// After a press: pictures until the board has been read, then the button is waited for again
    private static let picturesPerPress = 4

    private var isPressed = false
    private var needsAnother = false
    private var movedAt: Date?

    init(pauseBetweenLooks: TimeInterval = 8, pauseBeforeRetry: TimeInterval = 2, repeatAfter: TimeInterval = 30) {
        self.pauseBetweenLooks = pauseBetweenLooks
        self.pauseBeforeRetry = pauseBeforeRetry
        self.repeatAfter = repeatAfter
    }

    func start(as side: Side, looksOnPress: Bool = false) {
        stopLoop()
        self.side = side
        self.looksOnPress = looksOnPress
        isPressed = false
        needsAnother = false
        movedAt = nil
        answersQuickly = false
        isRunning = true
        rows = []
        moveText = ""
        hint = ""
        isRevealed = false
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
        // Only squares need to be said slowly and twice; a hint is an ordinary sentence
        if showsHint { say(hint) } else if !lastSaid.isEmpty { sayMove(lastSaid) }
    }

    /// "Ver la jugada" while only hints are given
    func reveal() {
        isRevealed = true
        repeatMove()
    }

    // MARK: What the screen shows

    var showsHint: Bool { hintsOnly && !isRevealed && !hint.isEmpty }

    /// "Alfil f1 → b5" → ("Alfil b5", "f1", "b5"); castling and results stay as they are
    private var moveParts: (short: String, from: String, to: String)? {
        let sides = moveText.components(separatedBy: " → ")
        let start = (sides.first ?? "").components(separatedBy: " ")
        guard sides.count == 2, start.count == 2 else { return nil }
        return ("\(start[0]) \(sides[1])", start[1], String(sides[1].prefix(2)))
    }

    var headline: String {
        if moveText.isEmpty { return isYourTurn || rows.isEmpty ? "Mirá el tablero" : "Juega el rival" }
        guard isYourTurn else { return "Juega el rival" }
        return showsHint ? hint : (moveParts?.short ?? moveText)
    }

    var detail: String {
        guard !moveText.isEmpty else { return "" }
        guard isYourTurn else { return hintsOnly ? "" : "Tu última: \(moveParts?.short ?? moveText)" }
        return showsHint ? "" : (moveParts.map { "Desde \($0.from)" } ?? "")
    }

    /// Start and end of the suggested move as places in `rows`, counted from the top left
    var markedSquares: Set<Int> {
        guard isYourTurn, !showsHint, let parts = moveParts else { return [] }
        return Set([parts.from, parts.to].compactMap(place))
    }

    private func place(of square: String) -> Int? {
        let characters = Array(square)
        guard characters.count == 2, let file = "abcdefgh".firstIndex(of: characters[0]), let rank = characters[1].wholeNumberValue else { return nil }
        let index = (8 - rank) * 8 + "abcdefgh".distance(from: "abcdefgh".startIndex, to: file)
        return side == .white ? index : 63 - index
    }

    /// The button of the glasses (or the one on the screen): the opponent has moved, or the user wants to hear it again
    func press() {
        guard isRunning else { return }
        guard looksOnPress else { return repeatMove() }
        isPressed = true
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
            hint = event.hint ?? ""
            isRevealed = false
            status = "Te toca"
            movedAt = Date()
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
            needsAnother = event.needsAnother
            if !event.needsAnother, event.say == nil { nothingNew() }
        default:
            break
        }
        if let text = event.say {
            if event.name == "move" {
                lastSaid = text
                repeatMove()
            } else {
                say(text)
            }
        }
        // Last, so the next picture is not taken before the move is being spoken
        if let frame = event.frame, frame == awaitedFrame { awaitedFrame = nil }
    }

    /// The board looks as before: after a press the user wants to hear something, otherwise a reminder after a while
    private func nothingNew() {
        if looksOnPress {
            guard isPressed else { return }
            if isYourTurn { repeatMove() } else { say("Todavía no movió.") }
        } else if isYourTurn, let since = movedAt, Date().timeIntervalSince(since) > repeatAfter {
            movedAt = nil
            repeatMove()
        }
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
        var picturesSincePress = 0
        while !Task.isCancelled, Date() < end {
            await wait(for: Self.busyLimit) { [weak self] in self?.isBusy() == false }
            guard !Task.isCancelled else { return }
            picturesSincePress += 1
            guard let picture = await takePicture() else {
                guard !Task.isCancelled else { return }
                misses += 1
                status = "Los lentes no mandaron la foto"
                onTrouble()
                if misses % Self.missesBeforeSpeaking == 0 { say("Los lentes no mandan la foto.") }
                await pause(pauseBeforeRetry)
                continue
            }
            guard !Task.isCancelled else { return }
            misses = 0
            let id = "chess-\(UUID().uuidString.prefix(8))"
            awaitedFrame = id
            needsAnother = false
            status = "Leyendo el tablero…"
            do {
                try await sendPicture(id, picture, isPressed)
                let sentAt = Date()
                await wait(for: answersQuickly ? Self.quickAnswerLimit : Self.answerLimit) { [weak self] in self?.awaitedFrame != id }
                guard !Task.isCancelled else { return }
                if awaitedFrame == id {
                    // The answer got lost: take the next picture right away instead of waiting for the usual pause
                    awaitedFrame = nil
                    answersQuickly = false
                    needsAnother = true
                    status = "La PC no respondió. Pruebo de nuevo"
                } else if !needsAnother, Date().timeIntervalSince(sentAt) < Self.quickAnswer {
                    answersQuickly = true
                }
            } catch {
                guard !Task.isCancelled else { return }
                needsAnother = true
                status = "No pude mandar la foto. Pruebo de nuevo"
            }
            if needsAnother, !looksOnPress || picturesSincePress < Self.picturesPerPress {
                await pause(pauseBeforeRetry)
            } else if looksOnPress {
                isPressed = false
                await wait(for: end.timeIntervalSinceNow) { [weak self] in self?.isPressed != false }
                picturesSincePress = 0
            } else {
                await pause(pauseBetweenLooks)
            }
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
        hint = "Pensá en el alfil."
        status = "Te toca"
    }
}
