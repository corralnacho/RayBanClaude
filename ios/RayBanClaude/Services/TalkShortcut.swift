import AppIntents
import Foundation

/// "Hablar con Claude" in the Shortcuts app: opens the app and starts listening. Can be put on the
/// action button, on a double tap on the back of the iPhone or on the Lock Screen.
struct TalkToClaudeIntent: AppIntent {
    static let title: LocalizedStringResource = "Hablar con Claude"
    static let description = IntentDescription("Abre RayBan Claude y empieza a escuchar.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        TalkRequest.make()
        return .result()
    }
}

struct RayBanClaudeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: TalkToClaudeIntent(), phrases: ["Hablar con \(.applicationName)", "Abrir \(.applicationName) y escuchar"],
                    shortTitle: "Hablar con Claude", systemImageName: "mic.fill")
    }
}

/// Carries the wish to talk from the shortcut into the app – also when the app is only just starting
@MainActor
enum TalkRequest {
    static let name = Notification.Name("RayBanClaudeTalkRequest")
    private static var madeAt: Date?
    /// Connecting to the PC may take a while; after this time the wish has expired
    private static let validity: TimeInterval = 25

    static func make() {
        madeAt = Date()
        NotificationCenter.default.post(name: name, object: nil)
    }

    static var isOpen: Bool { madeAt.map { Date().timeIntervalSince($0) < validity } ?? false }

    static func done() { madeAt = nil }
}
