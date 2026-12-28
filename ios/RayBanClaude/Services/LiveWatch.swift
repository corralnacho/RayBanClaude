import Foundation
import UIKit

// MARK: - Live watching settings (sent by the PC, see glasses.config.json there)

struct WatchSettings: Equatable {
    /// Sample one frame about this often
    var intervalSeconds: TimeInterval = 2
    /// Watching switches itself off after this time
    var timeoutMinutes: Double = 10
    /// Longest side of a frame sent to the PC, in pixels
    var maxDimension: Double = 768
    /// Frames that differ less than this from the last sent one are skipped
    var minChangePercent: Double = 4

    /// Takes over the values the PC sent; missing or nonsensical ones keep their current value.
    func merging(_ wire: [String: Any]) -> WatchSettings {
        var copy = self
        if let value = wire["interval_seconds"] as? Double, value >= 1 { copy.intervalSeconds = value }
        if let value = wire["timeout_minutes"] as? Double, value > 0 { copy.timeoutMinutes = value }
        if let value = wire["max_dimension"] as? Double, value >= 64 { copy.maxDimension = value }
        if let value = wire["min_change_percent"] as? Double, value >= 0 { copy.minChangePercent = value }
        return copy
    }

    var summary: String {
        "cada \(Int(intervalSeconds)) s · \(Int(maxDimension)) px · se apaga a los \(Int(timeoutMinutes)) min"
    }
}

// MARK: - Frame preparation (downscale, and a tiny fingerprint to skip unchanged frames)

enum WatchFrame {
    struct Prepared {
        let jpeg: Data
        let signature: [UInt8]
    }

    private static let signatureSide = 16
    private static let jpegQuality: CGFloat = 0.7

    /// Downscales to `maxDimension` on the longest side. Nothing is written to disk.
    static func prepare(_ data: Data, maxDimension: Double) -> Prepared? {
        guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        let longest = max(image.size.width, image.size.height)
        let scale = min(1.0, CGFloat(maxDimension) / longest)
        let target = CGSize(width: max(1, (image.size.width * scale).rounded()),
                            height: max(1, (image.size.height * scale).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        guard let jpeg = resized.jpegData(compressionQuality: jpegQuality),
              let fingerprint = fingerprint(of: resized) else { return nil }
        return Prepared(jpeg: jpeg, signature: fingerprint)
    }

    /// 16×16 grayscale fingerprint of the frame
    private static func fingerprint(of image: UIImage) -> [UInt8]? {
        guard let cgImage = image.cgImage else { return nil }
        let side = signatureSide
        var pixels = [UInt8](repeating: 0, count: side * side)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .low
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return drawn ? pixels : nil
    }

    /// Mean brightness difference between two fingerprints, 0–100
    static func changePercent(from old: [UInt8], to new: [UInt8]) -> Double {
        guard old.count == new.count, !old.isEmpty else { return 100 }
        let total = zip(old, new).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
        return Double(total) / Double(old.count) / 255.0 * 100.0
    }
}

// MARK: - Spoken commands the app handles itself

enum VoiceCommand: Equatable {
    case startWatching(goal: String?)
    case stopWatching
    /// "Stop" on its own: stop talking
    case stop
    /// Live mode: the camera stays on and every question goes with the current image
    case startLive
    case stopLive
    /// Say the last answer again
    case repeatAnswer
    case slower
    case faster
    /// "Modo estudio" – which mode that is, the app has to find out
    case mode(String)
    /// Answers only on the screen, or aloud again
    case silent(Bool)
    /// Take one more photo for the next question, or forget the ones taken
    case addPhoto
    case dropPhotos

    /// Phrases without accents – `plain` removes them before comparing
    private static let exactPhrases: [(phrases: Set<String>, command: VoiceCommand)] = [
        (["stop", "stop stop", "stop it", "stop talking", "quiet", "be quiet", "cancel", "shut up", "stopp",
          "para", "para ya", "callate", "silencio", "basta", "cancela", "cancelar", "frena"], .stop),
        (["repeti", "repite", "repetilo", "repetime", "repetimelo", "repetir", "otra vez", "de nuevo", "que dijiste",
          "que", "como", "no te escuche", "repeat", "repeat that", "say that again"], .repeatAnswer),
        (["en silencio", "modo silencio", "modo silencioso", "sin voz", "solo texto", "modo texto", "no hables", "silent mode", "text only"], .silent(true)),
        (["con voz", "modo voz", "volve a hablar", "hablame de nuevo", "habla de nuevo", "activa la voz", "prende la voz", "sali del silencio",
          "apaga el modo silencio", "desactiva el modo silencio", "voice on", "speak again"], .silent(false)),
        (["suma una foto", "suma otra foto", "suma esta foto", "agrega una foto", "agrega otra foto", "agrega esta foto", "otra foto", "una foto mas",
          "add a photo", "add another photo", "another photo"], .addPhoto),
        (["borra las fotos", "borra la foto", "olvida las fotos", "descarta las fotos", "saca las fotos", "forget the photos", "delete the photos"], .dropPhotos),
        (["mas despacio", "mas lento", "habla mas despacio", "habla mas lento", "slower"], .slower),
        (["mas rapido", "habla mas rapido", "faster"], .faster),
        (["modo en vivo", "en vivo", "activa el modo en vivo", "activa en vivo", "empeza en vivo", "prende el modo en vivo",
          "pone el modo en vivo", "live mode"], .startLive),
        (["sali del modo en vivo", "sali de en vivo", "apaga el modo en vivo", "apaga en vivo", "termina el modo en vivo",
          "desactiva el modo en vivo", "corta el modo en vivo", "stop live mode"], .stopLive),
    ]
    private static let startPrefixes = [
        ["start", "watching"], ["begin", "watching"], ["start", "to", "watch"],
        ["vigila"], ["empeza", "a", "vigilar"], ["avisame", "cuando"], ["avisame", "si"],
    ]
    private static let stopPrefixes = [
        ["stop", "watching"], ["end", "watching"], ["quit", "watching"],
        ["deja", "de", "vigilar"], ["para", "de", "vigilar"], ["no", "vigiles"],
    ]
    /// Filler directly after "start watching" that is not part of what to watch for
    private static let goalFiller: Set<String> = ["for", "out", "and", "please", "y", "avisame", "por", "favor"]
    /// "stop watching" may be followed by this many more words ("now", "please")
    private static let stopTrailingWords = 2

    private static let modeLead: Set<String> = ["cambia", "cambiar", "cambiame", "pasa", "pasar", "pasame", "pone", "poneme", "activa", "activar", "usa",
                                                "anda", "volve", "prende", "entra", "a", "al", "el", "en", "switch", "change", "go", "back", "to", "the", "exit", "leave"]
    private static let maxModeWords = 3

    /// "modo estudio", "pasá al modo inglés", "study mode"; "exit English mode" goes back to the general one
    private static func modeName(in said: [String]) -> String? {
        let isEnglish = said.last == "mode"
        guard let marker = isEnglish ? said.indices.last : said.firstIndex(of: "modo") else { return nil }
        let lead = said[..<marker].prefix { modeLead.contains($0) }
        let name = isEnglish ? said[lead.endIndex..<marker] : said[(marker + 1)...]
        guard isEnglish || lead.endIndex == marker, !name.isEmpty, name.count <= maxModeWords else { return nil }
        return lead.contains("exit") || lead.contains("leave") ? "general" : name.joined(separator: " ")
    }

    static func words(in text: String) -> [String] {
        text.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
    }

    /// "repetí" and "repeti", "más" and "mas" count as the same word
    static func plain(_ word: String) -> String {
        word.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US"))
    }

    static func parse(_ text: String) -> VoiceCommand? {
        let original = Self.words(in: text)
        let said = original.map(plain)
        let sentence = said.joined(separator: " ")
        if let match = exactPhrases.first(where: { $0.phrases.contains(sentence) }) { return match.command }
        if let name = modeName(in: said) { return .mode(name) }
        if let prefix = stopPrefixes.first(where: { said.starts(with: $0) }),
           said.count <= prefix.count + stopTrailingWords {
            return .stopWatching
        }
        if let prefix = startPrefixes.first(where: { said.starts(with: $0) }) {
            let rest = Array(original.dropFirst(prefix.count))
            let goal = rest.drop(while: { goalFiller.contains(plain($0)) }).joined(separator: " ")
            return .startWatching(goal: goal.isEmpty ? nil : goal)
        }
        return nil
    }

    /// While Claude is speaking: did the user say "stop"? Words Claude itself just spoke are ignored,
    /// because the microphone may pick up the glasses' speakers.
    static func saysStop(_ heard: String, whileSpeaking spoken: Set<String>) -> Bool {
        guard let last = Self.words(in: heard).last else { return false }
        return bargeInWords.contains(last) && !spoken.contains(last)
    }

    /// "pará" only with its accent – "para" is far too common in a Spanish sentence
    private static let bargeInWords: Set<String> = ["stop", "stopp", "cancel", "quiet", "pará", "callate", "cállate", "basta", "silencio"]
}

// MARK: - The spoken confirmation word

/// Speech recognition mishears – so only the word "confirm" on its own (or its Spanish form) lets a risky
/// action through. The PC checks the phrase again; anything else is a no.
enum ConfirmWord {
    static let fallback = "confirm"
    private static let spanishForms: Set<String> = ["confirmo", "confirmá", "confirma", "confirmar", "confirmado"]

    static func matches(_ text: String, word: String) -> Bool {
        let said = text.lowercased().filter(\.isLetter)
        return said == word || (word == fallback && spanishForms.contains(said))
    }
}
