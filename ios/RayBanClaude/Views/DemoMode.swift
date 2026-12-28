import SwiftUI

/// Demo mode for screenshots (simulator without camera, PC and glasses).
/// Start with the arguments `-demo`, optionally `-demoConfirm`, `-demoSettings`, `-demoChess`, `-demoHints`,
/// `-demoPhoto`, `-demoSuggestions`, `-demoListening`, `-demoHistory` or `-demoChessSetup`.
enum DemoMode {
    private static let arguments = ProcessInfo.processInfo.arguments

    static var isActive: Bool { arguments.contains("-demo") }
    static var showSettings: Bool { isActive && arguments.contains("-demoSettings") }
    /// A photo as large as the glasses send it, behind the buttons
    static var showPhoto: Bool { isActive && arguments.contains("-demoPhoto") }
    static var showChess: Bool { isActive && arguments.contains("-demoChess") }
    static var showHints: Bool { isActive && arguments.contains("-demoHints") }
    static var showChessSetup: Bool { isActive && arguments.contains("-demoChessSetup") }
    static var showSuggestions: Bool { isActive && arguments.contains("-demoSuggestions") }
    static var showListening: Bool { isActive && arguments.contains("-demoListening") }
    static var showHistory: Bool { isActive && arguments.contains("-demoHistory") }
    static var showConfirmation: Bool { isActive && arguments.contains("-demoConfirm") }
}
