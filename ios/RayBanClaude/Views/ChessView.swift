import SwiftUI

/// Automatic chess: choose a colour, start, and from then on only listen.
struct ChessView: View {
    @ObservedObject var viewModel: SessionViewModel
    @ObservedObject var chess: ChessCoach
    @Environment(\.dismiss) private var dismiss
    @State private var side: ChessCoach.Side = .white
    @State private var asksToEnd = false

    var body: some View {
        VStack(spacing: 0) {
            header
            if chess.isRunning { game } else { setup }
        }
        .background(Color.hudBackground.ignoresSafeArea())
        // The app has to stay open to take pictures
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
    }

    private var header: some View {
        HStack {
            Button { dismiss() } label: {
                HStack(spacing: 7) {
                    Image(systemName: "chevron.left").font(.system(size: 16, weight: .bold)).foregroundStyle(Color.hudMuted)
                    Text("Ajedrez").font(.system(size: 22, weight: .semibold)).foregroundStyle(Color.hudInk)
                }
                .frame(minHeight: HUDMetrics.touch)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Cerrar ajedrez")
            Spacer()
            if chess.isRunning {
                Text(chess.side == .white ? "Jugás con blancas" : "Jugás con negras").font(.system(size: 17)).foregroundStyle(Color.hudMuted)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
    }

    // MARK: - Before the game

    private var setup: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    if chess.canReview, !chess.moveText.isEmpty {
                        Text(chess.moveText).font(.system(size: 31, weight: .semibold)).foregroundStyle(Color.hudInk)
                    }
                    if !chess.review.isEmpty { reviewCard }
                    choice("¿Con qué jugás?") {
                        HalfSwitch(selection: $side, first: (.white, "Blancas"), second: (.black, "Negras"))
                    }
                    choice("¿Qué te digo?") { hintSwitch }
                    choice("¿Por dónde lo escuchás?") {
                        HalfSwitch(selection: $viewModel.config.chessOnSpeaker, first: (false, "Lentes"), second: (true, "iPhone"))
                    }
                    choice("¿Cuándo miro el tablero?") {
                        HalfSwitch(selection: $viewModel.config.chessOnPress, first: (false, "Todo el tiempo"), second: (true, "Cuando aprieto"))
                    }
                    Text(viewModel.config.chessOnPress
                         ? "Apretá el botón de fotos de los lentes cuando el rival movió, como en un reloj de ajedrez. Si no cambió nada, te repite lo último."
                         : "Mira solo cada tanto. El botón de fotos de los lentes te repite lo último.")
                        .font(.system(size: 16)).foregroundStyle(Color.hudInk)
                    Text("Mirá el tablero entero, con buena luz, y dejá esta pantalla abierta. Los lentes prenden su luz con cada foto. Es para practicar, no para torneos ni partidas por puntos.")
                        .font(.system(size: 15)).foregroundStyle(Color.hudMuted)
                }
                .padding(24)
            }
            VStack(spacing: 10) {
                if !chess.status.isEmpty { Text(chess.status).font(.system(size: 16)).foregroundStyle(Color.hudMuted) }
                if chess.canReview {
                    Button { chess.requestReview() } label: { Text("Repasar la última partida").frame(maxWidth: .infinity) }
                        .buttonStyle(HUDButtonStyle(color: .hudInk))
                }
                Button { viewModel.startChess(as: side) } label: {
                    Text(viewModel.canTalk ? "Empezar" : "Sin conexión con la PC").frame(maxWidth: .infinity)
                }
                .buttonStyle(HUDButtonStyle(filled: true))
                .disabled(!viewModel.canTalk)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
        }
    }

    private func choice(_ title: String, @ViewBuilder control: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.hudInk)
            control()
        }
    }

    private var hintSwitch: some View {
        HalfSwitch(selection: $viewModel.config.chessHints, first: (false, "Jugada"), second: (true, "Solo pistas"))
    }

    // MARK: - During the game

    private var game: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 8)
            // Fixed height, so the board does not jump when the text changes
            VStack(alignment: .leading, spacing: 3) {
                Text(chess.status).font(.system(size: 18, weight: .semibold)).foregroundStyle(chess.isYourTurn ? Color.hudAccent : Color.hudMuted)
                Text(chess.headline)
                    .font(.system(size: chess.showsHint ? 34 : 50, weight: .bold))
                    .foregroundStyle(chess.isYourTurn ? Color.hudInk : Color.hudMuted)
                    .lineLimit(2)
                    .minimumScaleFactor(0.5)
                Text(chess.detail.isEmpty ? " " : chess.detail).font(.system(size: 17)).foregroundStyle(Color.hudMuted)
            }
            .frame(height: 118, alignment: .bottomLeading)
            Spacer(minLength: 12)
            ChessBoardView(rows: chess.rows, marked: chess.markedSquares)
                .frame(maxWidth: .infinity)
            Spacer(minLength: 14)
            VStack(spacing: 12) {
                hintSwitch
                if chess.looksOnPress {
                    Button { chess.press() } label: { Text("El rival movió").frame(maxWidth: .infinity) }
                        .buttonStyle(HUDButtonStyle(filled: true))
                }
                HStack(spacing: 12) {
                    Button { chess.showsHint ? chess.reveal() : chess.repeatMove() } label: {
                        Text(chess.showsHint ? "Ver la jugada" : "Repetir jugada").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(HUDButtonStyle(color: chess.looksOnPress ? .hudInk : .hudAccent, filled: !chess.looksOnPress))
                    .disabled(chess.moveText.isEmpty)
                    Button { asksToEnd = true } label: { Text("Terminar").padding(.horizontal, 6) }
                        .buttonStyle(HUDButtonStyle(color: .hudInk))
                }
            }
            .padding(.bottom, 12)
        }
        .padding(.horizontal, 24)
        .confirmationDialog("¿Terminar la partida?", isPresented: $asksToEnd) {
            Button("Terminar y repasar") { viewModel.stopChess(withReview: true) }
            Button("Terminar", role: .destructive) { viewModel.stopChess(withReview: false) }
            Button("Seguir jugando", role: .cancel) {}
        }
    }

    private var reviewCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Repaso").font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.hudInk)
            Text(chess.review).font(.system(size: 17)).foregroundStyle(Color.hudInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .hudPanel()
    }
}

/// Two choices side by side, large enough to hit without looking closely
struct HalfSwitch<Value: Hashable>: View {
    @Binding var selection: Value
    let first: (value: Value, label: String)
    let second: (value: Value, label: String)

    var body: some View {
        HStack(spacing: 4) {
            half(first)
            half(second)
        }
        .padding(4)
        .background(Color.hudSurface, in: RoundedRectangle(cornerRadius: HUDMetrics.radius, style: .continuous))
    }

    private func half(_ option: (value: Value, label: String)) -> some View {
        let isSelected = selection == option.value
        return Button {
            withAnimation(.easeOut(duration: 0.15)) { selection = option.value }
        } label: {
            Text(option.label)
                .font(.system(size: 16, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Color.hudInk : Color.hudMuted)
                .frame(maxWidth: .infinity, minHeight: HUDMetrics.touch)
                .background(isSelected ? Color.hudRaised : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The board as the PC understands it, drawn from the user's side
struct ChessBoardView: View {
    let rows: [String]
    var marked: Set<Int> = []

    private static let side = 8
    private static let emptyRow = String(repeating: ".", count: side)
    /// Text variant of the symbols, so iOS does not draw the pawn as an emoji
    private static let symbols: [Character: String] = [
        "k": "\u{265A}", "q": "\u{265B}", "r": "\u{265C}", "b": "\u{265D}", "n": "\u{265E}", "p": "\u{265F}",
    ]
    private static let textStyle = "\u{FE0E}"

    var body: some View {
        // Before the first picture the empty board already takes its place
        let shown = rows.count == Self.side ? rows : Array(repeating: Self.emptyRow, count: Self.side)
        GeometryReader { space in
            let square = space.size.width / CGFloat(Self.side)
            VStack(spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.offset) { rowIndex, row in
                    HStack(spacing: 0) {
                        ForEach(Array(row.enumerated()), id: \.offset) { column, piece in
                            self.square(piece, color: color(row: rowIndex, column: column), side: square)
                        }
                    }
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tablero como lo ve la PC")
    }

    private func color(row: Int, column: Int) -> Color {
        if marked.contains(row * Self.side + column) { return .boardMove }
        return (row + column).isMultiple(of: 2) ? .boardLight : .boardDark
    }

    private func square(_ piece: Character, color: Color, side: CGFloat) -> some View {
        color.frame(width: side, height: side).overlay {
            if let symbol = Self.symbols[Character(piece.lowercased())] {
                let isWhite = piece.isUppercase
                Text(symbol + Self.textStyle)
                    .font(.system(size: side * 0.78))
                    .foregroundStyle(isWhite ? Color(rgb: 0xFFFFFF) : Color(rgb: 0x14171C))
                    // Thin outline, so white pieces stand out on light squares
                    .shadow(color: isWhite ? Color(rgb: 0x14171C) : .clear, radius: 0.6)
                    .shadow(color: isWhite ? Color(rgb: 0x14171C) : .clear, radius: 0.6)
            }
        }
    }
}
