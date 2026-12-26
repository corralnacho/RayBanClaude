import Foundation
import UserNotifications

/// With a free Apple ID the signature of the app lasts 7 days. The date is in the provisioning profile
/// Sideloadly embeds, so the app can warn in time instead of simply not opening one day.
enum AppExpiry {
    private static let notificationID = "raybanclaude.expiry"
    /// Warn this long before the app stops opening
    private static let warningLead: TimeInterval = 24 * 3600

    static let date: Date? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: Data(data[start.lowerBound..<end.upperBound]), format: nil),
              let profile = plist as? [String: Any] else { return nil }
        return profile["ExpirationDate"] as? Date
    }()

    private static func format(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "es_AR")
        formatter.dateFormat = "EEEE d/M, HH:mm"
        return formatter.string(from: date)
    }

    static var label: String { date.map(format) ?? "Sin datos" }

    /// Text for the conversation when the last day has begun, otherwise nil
    static var warning: String? {
        guard let date, date.timeIntervalSinceNow < warningLead else { return nil }
        return "⏳ La app deja de abrir el \(format(date)). Conectá el iPhone a la PC y tocá Start en Sideloadly."
    }

    static func scheduleReminder() async {
        guard let date else { return }
        let lead = date.addingTimeInterval(-warningLead).timeIntervalSinceNow
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [notificationID])
        guard lead > 60, (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        let content = UNMutableNotificationContent()
        content.title = "RayBan Claude vence mañana"
        content.body = "Conectá el iPhone a la PC y tocá Start en Sideloadly para renovarla."
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: lead, repeats: false)
        try? await center.add(UNNotificationRequest(identifier: notificationID, content: content, trigger: trigger))
    }
}
