import UIKit

/// Opens a WhatsApp chat, from where the user starts the video call (no other app may start one).
enum VideoCall {
    /// Argentine mobile numbers without the country code: WhatsApp wants 54 9 in front
    private static let localNumberLength = 10
    private static let argentinaPrefix = "549"
    private static let validLengths = 8...15

    /// Digits as WhatsApp expects them, nil if it cannot be a phone number
    static func normalized(_ raw: String) -> String? {
        var digits = raw.filter { $0.isASCII && $0.isNumber }
        if raw.trimmingCharacters(in: .whitespaces).hasPrefix("00") { digits.removeFirst(2) }
        if !raw.contains("+"), digits.hasPrefix("0") { digits.removeFirst() }
        if !raw.contains("+"), digits.count == localNumberLength { digits = argentinaPrefix + digits }
        return validLengths.contains(digits.count) ? digits : nil
    }

    @MainActor
    static func openChat(with number: String) async -> Bool {
        guard let digits = normalized(number),
              let app = URL(string: "whatsapp://send?phone=\(digits)"),
              let web = URL(string: "https://wa.me/\(digits)") else { return false }
        if await UIApplication.shared.open(app) { return true }
        return await UIApplication.shared.open(web)
    }
}
