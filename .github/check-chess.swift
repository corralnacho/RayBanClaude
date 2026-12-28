import Foundation

/// The app's chess loop against a pretend PC: pictures go out one at a time, only moves are said.
@main struct Check {
    @MainActor static func main() async {
        var log: [String] = [], failures = 0, inFlight = 0, shots = 0, speaking = false
        func expect(_ ok: Bool, _ what: String) { print(ok ? "ok   chess" : "FAIL chess", what); if !ok { failures += 1 } }
        typealias Answer = (ChessCoach, String, Int) -> Void
        func play(_ coach: ChessCoach, answer: @escaping Answer) {
            log = []; shots = 0; inFlight = 0; speaking = false
            coach.takePicture = { expect(!speaking, "no picture while speaking"); shots += 1; return Data([1]) }
            coach.sendStart = { log.append("start \($0.rawValue)") }
            coach.sendStop = { log.append("stop \($0)") }
            coach.isBusy = { speaking }
            let talk: (String) -> Void = { text in log.append(text); speaking = true
                Task { @MainActor in try? await Task.sleep(nanoseconds: 200_000_000); speaking = false } }
            coach.say = { talk("say \($0)") }
            coach.sayMove = { talk("move \($0)") }
            coach.sendPicture = { id, _, isPressed in
                inFlight += 1
                expect(inFlight == 1, "one picture at a time")
                if isPressed { log.append("pressed") }
                let shot = shots
                Task { @MainActor in try? await Task.sleep(nanoseconds: 100_000_000); inFlight -= 1; answer(coach, id, shot) }
            }
        }
        func rest(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
        func look(_ coach: ChessCoach, _ id: String, yours: Bool, again: Bool = false) {
            coach.handle(.init(name: "look", frame: id, say: nil, text: nil, rows: nil, isYourTurn: yours, needsAnother: again)) }
        func move(_ coach: ChessCoach, _ id: String, _ text: String) {
            coach.handle(.init(name: "move", frame: id, say: text, text: text, rows: nil, isYourTurn: true)) }

        // All the time: move, nothing new, reminder once, the opponent's turn, the end
        let auto = ChessCoach(pauseBetweenLooks: 1, pauseBeforeRetry: 0.2, repeatAfter: 2.5)
        play(auto) { coach, id, shot in
            switch shot {
            case 1: move(coach, id, "Peón, e cuatro")
            case 2...7: look(coach, id, yours: true)
            case 8: look(coach, id, yours: false)
            default: coach.handle(.init(name: "over", frame: id, say: "Jaque mate. Ganaste.", text: nil, rows: nil, isYourTurn: false))
            }
        }
        auto.start(as: .white)
        await rest(1.2); auto.press(); await rest(15)
        expect(log == ["start w", "move Peón, e cuatro", "move Peón, e cuatro", "move Peón, e cuatro", "say Jaque mate. Ganaste."], "button and reminder repeat once each: \(log)")
        expect(!auto.isRunning && auto.canReview, "stops at the end and offers a review")
        auto.requestReview(); await rest(0.2)
        expect(log.last == "stop true", "review")

        // On press: one look at the start, then silence until the button
        let press = ChessCoach(pauseBetweenLooks: 1, pauseBeforeRetry: 0.2, repeatAfter: 1)
        play(press) { coach, id, shot in
            switch shot {
            case 1: look(coach, id, yours: false)
            case 2: look(coach, id, yours: false, again: true)
            case 3: move(coach, id, "Caballo, efe seis")
            case 4: look(coach, id, yours: true)
            default: look(coach, id, yours: false)
            }
        }
        press.start(as: .black, looksOnPress: true)
        await rest(4); expect(shots == 1, "waits for the button: \(shots)")
        press.press(); await rest(3); expect(shots == 3, "looks again until the board was read: \(shots)")
        press.press(); await rest(2)
        press.press(); await rest(2)
        expect(shots == 5, "one picture per press: \(shots)")
        expect(log == ["start b", "pressed", "pressed", "move Caballo, efe seis", "pressed", "move Caballo, efe seis", "pressed", "say Todavía no movió."], "on press: \(log)")
        press.stop(withReview: false)
        press.press(); await rest(1); expect(shots == 5, "nothing after the end")
        // Hints: the nudge is said, the move only after asking for it; turning hints off shows the move again
        let hints = ChessCoach(pauseBetweenLooks: 30)
        play(hints) { coach, id, _ in
            coach.handle(.init(name: "move", frame: id, say: "Alfil, be cinco", text: "Alfil f1 → b5", rows: nil, isYourTurn: true, hint: "Pensá en el alfil.")) }
        hints.hintsOnly = true
        hints.start(as: .white)
        await rest(1)
        expect(log == ["start w", "say Pensá en el alfil."] && hints.headline == "Pensá en el alfil." && hints.markedSquares.isEmpty && hints.detail.isEmpty, "hint only: \(log)")
        hints.repeatMove(); expect(log.last == "say Pensá en el alfil." && log.count == 3, "hint repeated as a sentence: \(log)")
        hints.reveal()
        expect(log.last == "move Alfil, be cinco" && hints.headline == "Alfil b5" && hints.detail == "Desde f1" && hints.markedSquares == [25, 61], "revealed: \(hints.headline) \(hints.markedSquares)")
        hints.stop(withReview: false)
        let black = ChessCoach(pauseBetweenLooks: 30)
        play(black) { coach, id, _ in
            coach.handle(.init(name: "move", frame: id, say: "Alfil, be cinco", text: "Alfil f1 → b5", rows: nil, isYourTurn: true)) }
        black.start(as: .black); await rest(1)
        expect(black.markedSquares == [38, 2], "marks seen from black: \(black.markedSquares)")
        black.stop(withReview: false)

        // An answer that never comes: the next picture follows after the short limit, not after 45 s
        let lost = ChessCoach(pauseBetweenLooks: 0.3, pauseBeforeRetry: 0.2)
        play(lost) { coach, id, shot in if shot != 2 { look(coach, id, yours: false) } }
        lost.start(as: .white); await rest(10); let before = shots; await rest(6)
        expect(before == 2 && shots > 3, "goes on after a lost answer: \(before) \(shots)")
        lost.stop(withReview: false)
        for (raw, want) in [("11 5555-1234", "5491155551234"), ("+54 9 11 5555 1234", "5491155551234"), ("011 5555 1234", "5491155551234"), ("+34 600 123 456", "34600123456"), ("12", nil), ("011 15 5555-1234", "5491155551234"), ("11 15 5555 1234", "5491155551234"), ("15 5555-1234", "5491155551234"), ("0351 15 555 1234", "5493515551234"), ("02966 15 55 1234", "5492966551234"), ("+54 11 5555 1234", "5491155551234")] as [(String, String?)] {
            expect(VideoCall.normalized(raw) == want, "number \(raw) -> \(String(describing: VideoCall.normalized(raw)))")
        }
        if failures > 0 { exit(1) }
    }
}
