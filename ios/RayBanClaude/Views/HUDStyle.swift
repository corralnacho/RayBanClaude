import SwiftUI
import UIKit

// Look of the app: plain surfaces, one accent color, large type – light and dark.
// All UI colors live here; mode colors stay in VisionMode.

extension Color {
    /// Color from a 24-bit value like 0x0B57D0
    init(rgb: UInt32) {
        self.init(uiColor: UIColor(rgb: rgb))
    }

    /// Follows the light or dark appearance by itself
    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(rgb: dark) : UIColor(rgb: light) })
    }

    /// Base of all screens – also the color of text and icons on a filled button
    static let hudBackground = Color(light: 0xFFFFFF, dark: 0x121417)
    /// Buttons and fields
    static let hudSurface = Color(light: 0xEEF1F5, dark: 0x24282F)
    /// Cards and list rows
    static let hudPanel = Color(light: 0xF4F6F9, dark: 0x1C2025)
    /// The selected half of a switch
    static let hudRaised = Color(light: 0xFFFFFF, dark: 0x3D444F)
    /// The one accent color
    static let hudAccent = Color(light: 0x0B57D0, dark: 0x8AB4FF)
    /// Secondary accent (follow-up questions, timers, review)
    static let hudGold = Color(light: 0x855600, dark: 0xFFC766)
    static let hudLine = Color(light: 0xD5DAE1, dark: 0x383E47)
    /// Text
    static let hudInk = Color(light: 0x14171C, dark: 0xF1F3F6)
    static let hudMuted = Color(light: 0x5B6472, dark: 0xA3ADBA)
    /// Status colors, dark enough for text on light surfaces and the other way round
    static let hudOK = Color(light: 0x0A7040, dark: 0x6FDD9F)
    static let hudWarn = Color(light: 0x855600, dark: 0xFFD166)
    static let hudBad = Color(light: 0xB3261E, dark: 0xFF8A80)
    /// Chess board
    static let boardLight = Color(light: 0xE6ECF3, dark: 0xA7B5C6)
    static let boardDark = Color(light: 0xA9BAD0, dark: 0x5F7288)
    static let boardMove = Color(light: 0xFFD23F, dark: 0xE3B21C)
}

extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}

extension Font {
    /// Small type for status lines, labels and numbers
    static func hudSmall(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        .system(size: size + 2, weight: weight)
    }

    /// Headlines
    static func hudDisplay(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size + 3, weight: weight)
    }
}

enum HUDMetrics {
    static let radius: CGFloat = 14
    static let hairline: CGFloat = 1
    /// Smallest comfortable touch target
    static let touch: CGFloat = 44
}

// MARK: - Appearance

/// Light, dark, or whatever the iPhone is set to
enum Appearance: String, CaseIterable, Identifiable, Codable {
    case system, light, dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "Automático"
        case .light: return "Claro"
        case .dark: return "Oscuro"
        }
    }

    private var style: UIUserInterfaceStyle {
        switch self {
        case .system: return .unspecified
        case .light: return .light
        case .dark: return .dark
        }
    }

    /// Set on the windows: `preferredColorScheme` does not find its way back to "automatic" while a sheet is open
    @MainActor
    func apply() {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .forEach { $0.overrideUserInterfaceStyle = style }
    }
}

// MARK: - Cards and lists

extension View {
    /// Card: plain surface, optionally with a touch of color and an outline
    func hudPanel(border: Color? = nil, tint: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: HUDMetrics.radius, style: .continuous)
        return background {
            ZStack {
                shape.fill(Color.hudPanel)
                if let tint { shape.fill(tint.opacity(0.1)) }
            }
        }
        .overlay(shape.strokeBorder(border ?? .clear, lineWidth: HUDMetrics.hairline))
    }

    /// Background and rows for lists in settings, memory and guides
    func hudList() -> some View {
        scrollContentBackground(.hidden)
            .background(Color.hudBackground.ignoresSafeArea())
            .tint(.hudAccent)
    }

    /// Row surface of a list section
    func hudSection() -> some View {
        listRowBackground(Color.hudPanel)
            .listRowSeparatorTint(.hudLine)
    }
}

/// Small heading, e.g. above a list section
struct HUDLabel: View {
    let text: String
    var color: Color = .hudMuted

    init(_ text: String, color: Color = .hudMuted) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text)
            .font(.system(size: 15, weight: .semibold))
            .textCase(nil)
            .foregroundStyle(color)
    }
}

extension Section where Parent == HUDLabel, Content: View, Footer == EmptyView {
    /// List section with a small heading
    init(hud title: String, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { HUDLabel(title) })
    }
}

/// Number of a guide step
struct HUDStepBadge: View {
    let number: Int

    var body: some View {
        Text("\(number)")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(Color.hudBackground)
            .frame(width: 26, height: 26)
            .background(Color.hudAccent, in: Circle())
    }
}

// MARK: - Buttons

/// Wide button: filled (primary action) or quiet
struct HUDButtonStyle: ButtonStyle {
    var color: Color = .hudAccent
    var filled = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(filled ? Color.hudBackground : color)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: 52)
            .background(filled ? color : Color.hudSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
    }
}

/// Small rounded button for things to do with an answer, suggestions and what is switched on
struct ChipStyle: ButtonStyle {
    var color: Color = .hudInk
    var filled = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(filled ? Color.hudBackground : color)
            .padding(.horizontal, 16)
            .frame(minHeight: HUDMetrics.touch)
            .background(filled ? color : Color.hudSurface, in: Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

// MARK: - Navigation bar

@MainActor
enum HUDAppearance {
    static func apply() {
        let bar = UINavigationBar.appearance()
        bar.largeTitleTextAttributes = [.foregroundColor: UIColor(Color.hudInk)]
        bar.titleTextAttributes = [.foregroundColor: UIColor(Color.hudInk)]
    }
}
