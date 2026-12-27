import SwiftUI

/// Automatic chess: choose a colour, start, and from then on only listen.
struct ChessView: View {
    @ObservedObject var viewModel: SessionViewModel
    @ObservedObject var chess: ChessCoach
    @Environment(\.dismiss) private var dismiss
    @State private var side: ChessCoach.Side = .white

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    if chess.isRunning { game } else { setup }
                    if !chess.review.isEmpty { reviewCard }
                }
                .padding(16)
            }
            .background(Color.hudBackground.ignoresSafeArea())
            .navigationTitle("Ajedrez automático")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Cerrar") { dismiss() } }
            }
        }
        // The app has to stay open to take pictures
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
    }

    // MARK: - Before the game

    private var setup: some View {
        VStack(alignment: .leading, spacing: 16) {
            HUDLabel("¿Con qué jugás?")
            Picker("Color", selection: $side) {
                ForEach(ChessCoach.Side.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            HUDLabel("¿Por dónde lo escuchás?")
            Picker("Salida", selection: $viewModel.config.chessOnSpeaker) {
                Text("Lentes").tag(false)
                Text("Parlante del iPhone").tag(true)
            }
            .pickerStyle(.segmented)
            HUDLabel("¿Cuándo miro el tablero?")
            Picker("Cuándo", selection: $viewModel.config.chessOnPress) {
                Text("Todo el tiempo").tag(false)
                Text("Cuando aprieto").tag(true)
            }
            .pickerStyle(.segmented)
            Button { viewModel.startChess(as: side) } label: {
                Label("Empezar", systemImage: "play.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(HUDButtonStyle(color: .hudOK, filled: true))
            .disabled(!viewModel.canTalk)
            if chess.canReview {
                Button { chess.requestReview() } label: {
                    Label("Repasar la última partida", systemImage: "text.magnifyingglass").frame(maxWidth: .infinity)
                }
                .buttonStyle(HUDButtonStyle(color: .hudGold))
            }
            if !chess.status.isEmpty {
                Text(chess.status).font(.hudMono(12)).foregroundStyle(Color.hudWarn)
            }
            Text(viewModel.config.chessOnPress
                 ? "Apretá el botón de fotos de los lentes cuando el rival movió, como en un reloj de ajedrez. Si no cambió nada, te repite la jugada."
                 : "Mira solo cada tanto. El botón de fotos de los lentes te repite la jugada.")
                .font(.caption)
                .foregroundStyle(Color.hudInk)
            Text("Cuando te toca, escuchás solo la jugada, dos veces. Mirá el tablero entero, con buena luz, y dejá esta pantalla abierta. Los lentes prenden su luz con cada foto. Es para practicar, no para torneos ni partidas por puntos.")
                .font(.caption)
                .foregroundStyle(Color.hudMuted)
        }
        .padding(16)
        .hudPanel(border: .hudLineStrong, accent: .hudCyan)
    }

    // MARK: - During the game

    private var game: some View {
        VStack(spacing: 16) {
            Text(chess.moveText.isEmpty ? "Mirá el tablero" : chess.moveText)
                .font(.hudDisplay(24))
                .foregroundStyle(chess.isYourTurn ? Color.hudOK : Color.hudInk)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            Text(chess.status).font(.hudMono(12)).foregroundStyle(Color.hudMuted)
            if !chess.rows.isEmpty {
                ChessBoardView(rows: chess.rows)
                Text("Así entiendo el tablero. Si no coincide, mirá el tablero quieto unos segundos.")
                    .font(.caption)
                    .foregroundStyle(Color.hudMuted)
                    .multilineTextAlignment(.center)
            }
            if chess.looksOnPress {
                Button { chess.press() } label: {
                    Label("El rival movió", systemImage: "eye.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(HUDButtonStyle(color: .hudOK, filled: true))
            }
            Button { chess.repeatMove() } label: {
                Label("Repetir la jugada", systemImage: "speaker.wave.2.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(HUDButtonStyle(color: .hudCyan))
            HStack(spacing: 10) {
                Button { viewModel.stopChess(withReview: false) } label: { Text("Terminar").frame(maxWidth: .infinity) }
                    .buttonStyle(HUDButtonStyle(color: .hudBad))
                Button { viewModel.stopChess(withReview: true) } label: { Text("Terminar y repasar").frame(maxWidth: .infinity) }
                    .buttonStyle(HUDButtonStyle(color: .hudGold, filled: true))
            }
        }
    }

    private var reviewCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HUDLabel("Repaso")
            Text(chess.review).font(.subheadline).foregroundStyle(Color.hudInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .hudPanel(border: Color.hudGold.opacity(0.7), accent: .hudGold)
    }
}

/// The board as the PC understands it, drawn from the user's side
struct ChessBoardView: View {
    let rows: [String]

    /// Text variant of the symbols, so iOS does not draw the pawn as an emoji
    private static let symbols: [Character: String] = [
        "k": "\u{265A}", "q": "\u{265B}", "r": "\u{265C}", "b": "\u{265D}", "n": "\u{265E}", "p": "\u{265F}",
    ]
    private static let textStyle = "\u{FE0E}"
    private static let light = Color(rgb: 0x7FA3B5)
    private static let dark = Color(rgb: 0x2C5468)

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                HStack(spacing: 0) {
                    ForEach(Array(row.enumerated()), id: \.offset) { column, piece in
                        square(piece, isLight: (rowIndex + column).isMultiple(of: 2))
                    }
                }
            }
        }
        .overlay(Rectangle().strokeBorder(Color.hudLineStrong, lineWidth: HUDMetrics.hairline))
        .frame(maxWidth: 340)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tablero como lo ve Claude")
    }

    private func square(_ piece: Character, isLight: Bool) -> some View {
        Rectangle()
            .fill(isLight ? Self.light : Self.dark)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let symbol = Self.symbols[Character(piece.lowercased())] {
                    Text(symbol + Self.textStyle)
                        .font(.system(size: 30))
                        .minimumScaleFactor(0.5)
                        .foregroundStyle(piece.isUppercase ? Color.white : Color.black)
                        .shadow(color: piece.isUppercase ? .black.opacity(0.7) : .clear, radius: 1)
                }
            }
    }
}
