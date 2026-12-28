import UIKit

/// Opens a WhatsApp chat, from where the user starts the video call (no other app may start one).
enum VideoCall {
    /// Argentine mobile numbers without the country code: WhatsApp wants 54 9 in front
    private static let localNumberLength = 10
    private static let argentinaPrefix = "549"
    /// Old way to write a mobile number: "15" between the area code and the number
    private static let mobileMark = "15"
    /// Area codes have two (only 11), three or four digits
    private static let areaCodeLengths = [3, 4]
    private static let buenosAires = "11"
    private static let validLengths = 8...15

    /// Digits as WhatsApp expects them, nil if it cannot be a phone number
    static func normalized(_ raw: String) -> String? {
        var digits = raw.filter { $0.isASCII && $0.isNumber }
        if raw.trimmingCharacters(in: .whitespaces).hasPrefix("00") { digits.removeFirst(2) }
        if raw.contains("+") {
            // +54 11 … without the 9 that WhatsApp needs for mobile numbers
            if digits.hasPrefix("54"), !digits.hasPrefix(argentinaPrefix), digits.count == localNumberLength + 2 {
                digits = argentinaPrefix + digits.dropFirst(2)
            }
        } else {
            if digits.hasPrefix("0") { digits.removeFirst() }
            digits = withoutMobileMark(digits)
            if digits.count == localNumberLength { digits = argentinaPrefix + digits }
        }
        return validLengths.contains(digits.count) ? digits : nil
    }

    /// "11 15 1234-5678" → "11 1234-5678", and "15 1234-5678" without any area code belongs to Buenos Aires
    private static func withoutMobileMark(_ digits: String) -> String {
        if digits.count == localNumberLength, digits.hasPrefix(mobileMark) { return buenosAires + digits.dropFirst(mobileMark.count) }
        guard digits.count == localNumberLength + mobileMark.count else { return digits }
        let lengths = digits.hasPrefix(buenosAires) ? [buenosAires.count] : areaCodeLengths
        guard let length = lengths.first(where: { digits.dropFirst($0).hasPrefix(mobileMark) }) else { return digits }
        return String(digits.prefix(length) + digits.dropFirst(length + mobileMark.count))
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
