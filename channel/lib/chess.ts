/**
 * Chess for the glasses: turns what Claude reads from a photo into a position, follows the game
 * with the rules of chess and puts moves into Spanish words. The moves come from Stockfish (engine.ts).
 *
 * Claude only reports which piece stands where. Which move was played is worked out here, from the
 * legal moves – so a single misread square does not derail the game.
 */

import { Chess, DEFAULT_POSITION, validateFen } from 'chess.js'
import type { Move } from 'chess.js'
import { clearPlacement, combined, couldBe, doubtIn, isReachable, showsChanges, turned, turnFromMarks } from './board-guess.ts'
import type { Reading } from './board-reader.ts'
import {
  BOARD_SIDE, CHESS_BEYOND_DOUBT, CHESS_CLEAR_DOUBT, CHESS_LONG_LINE, CHESS_MARK_LOOKS, CHESS_MAX_DOUBT, CHESS_MIN_LEAD, CHESS_MAX_CHANGES, CHESS_MAX_MISREAD, CHESS_MAX_UNKNOWN, CHESS_MIN_LOSS, CHESS_PATIENCE, CHESS_SCORE_CAP, CHESS_SURE, CHESS_SURE_TWICE, CHESS_WITNESS_DOUBT, CHESS_WORST_MOVES,
} from './constants.ts'
import { BOARD_ROW, DOT_RUN, EMPTY_RUN } from './patterns.ts'

export type Side = 'w' | 'b'
/** 64 characters from a8 to h1: piece letters (white upper case), "." = empty, "?" = not readable */
export type Placement = string

const EMPTY = '.'
const UNKNOWN = '?'
const FILES = 'abcdefgh'
/** Castling right, home of the king, home of the rook, and the letters both have there */
const CASTLING = [
  { right: 'K', king: 'e1', rook: 'h1', letters: 'KR' }, { right: 'Q', king: 'e1', rook: 'a1', letters: 'KR' },
  { right: 'k', king: 'e8', rook: 'h8', letters: 'kr' }, { right: 'q', king: 'e8', rook: 'a8', letters: 'kr' },
] as const

export function other(side: Side): Side {
  return side === 'w' ? 'b' : 'w'
}

export function isSide(raw: unknown): raw is Side {
  return raw === 'w' || raw === 'b'
}

// ── Reading the board ────────────────────────────────────────────────────────

/** Eight rows as seen in the picture (top to bottom, left to right). undefined = not a board. */
export function parseRows(raw: unknown): Placement | undefined {
  if (!Array.isArray(raw) || raw.length !== BOARD_SIDE) return undefined
  if (!raw.every((row): row is string => typeof row === 'string' && BOARD_ROW.test(row))) return undefined
  return raw.join('')
}

function rotated(view: Placement): Placement {
  return [...view].reverse().join('')
}

/** White at the bottom: the picture reads like a diagram. Black at the bottom: turned by 180 degrees. */
export function fromView(view: Placement, bottom: Side): Placement {
  return bottom === 'w' ? view : rotated(view)
}

export function placementOf(fen: string): Placement {
  const [board = ''] = fen.split(' ')
  return board.replaceAll('/', '').replace(EMPTY_RUN, digits => EMPTY.repeat(Number(digits)))
}

/** The position as the user sees it, one row per line – sent along so Claude knows which pieces to expect. */
export function viewRows(fen: string, bottom: Side): string[] {
  const view = fromView(placementOf(fen), bottom)
  return Array.from({ length: BOARD_SIDE }, (_, row) => view.slice(row * BOARD_SIDE, (row + 1) * BOARD_SIDE))
}

function occupant(piece: string): string {
  if (piece === EMPTY || piece === UNKNOWN) return piece
  return piece === piece.toUpperCase() ? 'w' : 'b'
}

function countWhere(seen: Placement, differs: (piece: string, index: number) => boolean): number {
  return [...seen].filter((piece, index) => piece !== UNKNOWN && differs(piece, index)).length
}

/** Squares whose colour differs. Colours are read far more reliably than piece types. */
function colourDiff(seen: Placement, expected: Placement): number {
  return countWhere(seen, (piece, i) => occupant(piece) !== occupant(expected[i] ?? EMPTY))
}

function pieceDiff(seen: Placement, expected: Placement): number {
  return countWhere(seen, (piece, i) => piece !== (expected[i] ?? EMPTY))
}

export function isReadable(seen: Placement): boolean {
  return [...seen].filter(piece => piece === UNKNOWN).length <= CHESS_MAX_UNKNOWN
}

// ── From a reading to the moves that were played ─────────────────────────────

interface Candidate { readonly moves: readonly Move[]; readonly placement: Placement; readonly fen: string }

/** Same colours on all squares? */
function looksLike(a: Placement, b: Placement): boolean {
  return [...a].every((piece, i) => occupant(piece) === occupant(b[i] ?? EMPTY))
}

function step(from: Candidate): Candidate[] {
  return new Chess(from.fen).moves({ verbose: true })
    .map(move => ({ moves: [...from.moves, move], placement: placementOf(move.after), fen: move.after }))
}

export interface Match {
  readonly moves: readonly Move[]
  readonly misread: number
  /** Another line fits just as well (squares that could not be read) */
  readonly isAmbiguous: boolean
}

/** What was played since `fen` (nothing, one or two moves), or undefined if the reading fits no legal line. */
export function matchMoves(fen: string, seen: Placement, suggested = ''): Match | undefined {
  const now: Candidate = { moves: [], placement: placementOf(fen), fen }
  if (colourDiff(seen, now.placement) > CHESS_MAX_CHANGES) return undefined
  const one = step(now)
  const ranked = [now, ...one, ...one.flatMap(step)]
    .map(candidate => ({ candidate, misread: colourDiff(seen, candidate.placement) }))
    .filter(entry => entry.misread <= CHESS_MAX_MISREAD)
    .map(entry => ({
      ...entry,
      pieces: pieceDiff(seen, entry.candidate.placement),
      // Same picture either way: the shorter line first, then the one that starts with the suggested move
      surprise: entry.candidate.moves.length * 2 - (suggested && entry.candidate.moves[0]?.lan === suggested ? 1 : 0),
    }))
    .sort((a, b) => a.misread - b.misread || a.pieces - b.pieces || a.surprise - b.surprise)
  const [best, ...rest] = ranked
  if (!best) return undefined
  // With misread squares, another line may fit just as well – then this picture proves nothing
  const rival = rest.find(entry => entry.misread === best.misread && entry.candidate.placement !== best.candidate.placement)
  if (best.misread > 0 && rival) return undefined
  const isAmbiguous = rest.some(entry => entry.misread === best.misread && !looksLike(entry.candidate.placement, best.candidate.placement))
  return { moves: best.candidate.moves, misread: best.misread, isAmbiguous }
}

/** Moves that can explain the difference: from a square that changed, to one that changed or as a capture. */
function plausibleSteps(from: Candidate, seen: Placement): Candidate[] {
  const changed = (square: string): boolean => occupant(seen[squareIndex(square)] ?? EMPTY) !== occupant(from.placement[squareIndex(square)] ?? EMPTY)
  return new Chess(from.fen).moves({ verbose: true })
    .filter(move => changed(move.from) && (changed(move.to) || !!move.captured))
    .map(move => ({ moves: [...from.moves, move], placement: placementOf(move.after), fen: move.after }))
}

/** A few pictures were missed: looks up to four moves ahead, but accepts only a line that fits every square. */
export function matchLongLine(fen: string, seen: Placement): readonly Move[] | undefined {
  if (seen.includes(UNKNOWN) || colourDiff(seen, placementOf(fen)) > CHESS_MAX_CHANGES) return undefined
  const start: Candidate = { moves: [], placement: placementOf(fen), fen }
  const { found } = Array.from({ length: CHESS_LONG_LINE }).reduce<{ readonly open: Candidate[]; readonly found?: Candidate }>(state => {
    if (state.found) return state
    const open = state.open.flatMap(candidate => plausibleSteps(candidate, seen))
    const exact = open.filter(candidate => colourDiff(seen, candidate.placement) === 0)
      .sort((a, b) => pieceDiff(seen, a.placement) - pieceDiff(seen, b.placement))
    return { open, found: exact[0] }
  }, { open: [start] })
  return found?.moves
}

function squareIndex(square: string): number {
  return (BOARD_SIDE - Number(square[1])) * BOARD_SIDE + FILES.indexOf(square[0] ?? '')
}

function boardField(placement: Placement): string {
  return Array.from({ length: BOARD_SIDE }, (_, row) => placement.slice(row * BOARD_SIDE, (row + 1) * BOARD_SIDE)
    .replaceAll(UNKNOWN, EMPTY)
    .replace(DOT_RUN, run => String(run.length)))
    .join('/')
}

function castlingField(placement: Placement): string {
  const at = (square: string): string => placement[squareIndex(square)] ?? EMPTY
  return CASTLING.filter(c => at(c.king) + at(c.rook) === c.letters).map(c => c.right).join('') || '-'
}

/** A complete position from a reading alone (puzzles, or when the thread of the game was lost). */
export function fenFromPlacement(placement: Placement, turn: Side): string | undefined {
  const build = (side: Side): string => `${boardField(placement)} ${side} ${castlingField(placement)} - 0 1`
  if (!validateFen(build(turn)).ok) return undefined
  const kingOf = (side: Side): string | undefined => new Chess(build(turn)).findPiece({ type: 'k', color: side })[0]
  const attacked = (side: Side): boolean => {
    const king = kingOf(side)
    return !!king && new Chess(build(turn)).isAttacked(king as Parameters<Chess['isAttacked']>[0], other(side))
  }
  // A king in check whose side is not to move cannot happen – then it is the other side's turn
  if (attacked(other(turn))) return attacked(turn) ? undefined : build(other(turn))
  return build(turn)
}

// ── A move in Spanish words ──────────────────────────────────────────────────

const PIECES: Readonly<Record<string, string>> = { p: 'Peón', n: 'Caballo', b: 'Alfil', r: 'Torre', q: 'Dama', k: 'Rey' }
const FILE_WORDS: Readonly<Record<string, string>> = { a: 'a', b: 'be', c: 'ce', d: 'de', e: 'e', f: 'efe', g: 'ge', h: 'hache' }
const RANK_WORDS: Readonly<Record<string, string>> = { 1: 'uno', 2: 'dos', 3: 'tres', 4: 'cuatro', 5: 'cinco', 6: 'seis', 7: 'siete', 8: 'ocho' }

function spokenSquare(square: string): string {
  return `${FILE_WORDS[square[0] ?? '']} ${RANK_WORDS[square[1] ?? '']}`
}

/** Said while playing, as short as possible: "Caballo, efe tres". The start square only if two such pieces can go there. */
export function spokenMove(move: Move): string {
  if (move.isKingsideCastle()) return 'Enroque corto'
  if (move.isQueensideCastle()) return 'Enroque largo'
  const hasTwin = new Chess(move.before).moves({ verbose: true })
    .some(twin => twin.piece === move.piece && twin.to === move.to && twin.from !== move.from)
  const to = move.to.startsWith('a') ? 'hasta' : 'a'
  const way = hasTwin ? `de ${spokenSquare(move.from)}, ${to} ${spokenSquare(move.to)}` : spokenSquare(move.to)
  const crowned = move.promotion ? `, pedís ${PIECES[move.promotion]?.toLowerCase()}` : ''
  return `${PIECES[move.piece]}, ${way}${crowned}`
}

/** For the review: "Caballo de ge uno a efe tres". Files a and d get another preposition, "a a cuatro" cannot be understood. */
export function fullMove(move: Move): string {
  if (move.isKingsideCastle()) return 'Enroque corto'
  if (move.isQueensideCastle()) return 'Enroque largo'
  const from = move.from.startsWith('d') ? 'desde' : 'de'
  const to = move.to.startsWith('a') ? 'hasta' : 'a'
  const crowned = move.promotion ? `, y pedís ${PIECES[move.promotion]?.toLowerCase()}` : ''
  return `${PIECES[move.piece]} ${from} ${spokenSquare(move.from)} ${to} ${spokenSquare(move.to)}${crowned}`
}

/** "Caballo g1 → f3" for the screen */
export function writtenMove(move: Move): string {
  if (move.isKingsideCastle()) return 'Enroque corto'
  if (move.isQueensideCastle()) return 'Enroque largo'
  return `${PIECES[move.piece]} ${move.from} → ${move.to}${move.promotion ? ` (${PIECES[move.promotion]?.toLowerCase()})` : ''}`
}

/** Rough worth of the pieces, for "this one is in danger" */
const WORTH: Readonly<Record<string, number>> = { p: 1, n: 3, b: 3, r: 5, q: 9 }
const YOUR_PIECES: Readonly<Record<string, string>> = { p: 'tu peón', n: 'tu caballo', b: 'tu alfil', r: 'tu torre', q: 'tu dama' }
/** A pawn in danger is not worth a warning */
const LEAST_WORTH = 3
const THE_PIECES: Readonly<Record<string, string>> = { p: 'los peones', n: 'el caballo', b: 'el alfil', r: 'la torre', q: 'la dama', k: 'el rey' }

/** The user's most valuable piece the opponent could win: attacked by something cheaper, or not protected at all */
function pieceInDanger(game: Chess): string | undefined {
  const user = game.turn()
  const rival = other(user)
  return game.board().flat()
    .filter(square => square !== null)
    .filter(({ color, type, square }) => {
      const worth = WORTH[type] ?? 0
      if (color !== user || worth < LEAST_WORTH) return false
      const attackers = game.attackers(square, rival).map(from => WORTH[game.get(from)?.type ?? ''] ?? Infinity)
      return attackers.length > 0 && (Math.min(...attackers) < worth || !game.isAttacked(square, user))
    })
    .sort((a, b) => (WORTH[b.type] ?? 0) - (WORTH[a.type] ?? 0))[0]?.type
}

/** A nudge in the direction of the best move that leaves the finding to the user */
export function hintText(move: Move): string {
  const after = new Chess(move.after)
  if (after.isCheckmate()) return 'Hay mate en una.'
  if (move.isCapture()) return 'Hay una captura buena.'
  if (after.inCheck()) return 'Buscá un jaque.'
  const danger = pieceInDanger(new Chess(move.before))
  if (danger) return `Cuidado con ${YOUR_PIECES[danger]}.`
  if (move.isKingsideCastle() || move.isQueensideCastle()) return 'Poné a salvo al rey.'
  return `Pensá en ${THE_PIECES[move.piece]}.`
}

export function moveFromUci(fen: string, uci: string): Move | undefined {
  return new Chess(fen).moves({ verbose: true }).find(move => move.lan === uci)
}

/** How the game ended, from the user's point of view – empty while it goes on */
export function gameOverText(fen: string, user: Side): string {
  const game = new Chess(fen)
  if (game.isCheckmate()) return game.turn() === user ? 'Jaque mate. Perdiste.' : 'Jaque mate. Ganaste.'
  return game.isStalemate() || game.isInsufficientMaterial() ? 'Tablas.' : ''
}

// ── From likelihoods to the moves that were played ───────────────────────────

/** Moves that explain a reading, from which position, and seen from which side */
interface Line {
  readonly start: string
  readonly moves: readonly Move[]
  readonly view: Reading
  /** Only one side can have begun */
  readonly isTurnClear: boolean
}

/** The line that explains the photo – if it does so well, and clearly better than every other position. */
function likeliestLine(starts: readonly string[], views: readonly Reading[], suggested: string): Line | undefined {
  const judged = views.map(view => ({ view, doubt: doubtIn(view) }))
  const rate = (start: string, candidates: readonly Candidate[]) => candidates.flatMap(({ moves, placement }) =>
    judged.map(({ view, doubt }) => ({ start, moves, placement, view, doubt: doubt(placement) })))
  const pick = (all: ReturnType<typeof rate>): Line | undefined => {
    const [best, ...rest] = [...all].sort((a, b) => a.doubt - b.doubt || a.moves.length - b.moves.length
      // Same picture either way: rather the line that starts with the suggested move
      || Number(b.moves[0]?.lan === suggested) - Number(a.moves[0]?.lan === suggested))
    if (!best || best.doubt > CHESS_MAX_DOUBT || !showsChanges(best.view, placementOf(best.start), best.placement)) return undefined
    const rival = rest.find(entry => entry.placement !== best.placement)
    if (rival && rival.doubt - best.doubt < CHESS_MIN_LEAD) return undefined
    const isTurnClear = !rest.some(entry => entry.placement === best.placement && entry.start !== best.start && entry.moves.length === best.moves.length)
    return { start: best.start, moves: best.moves, view: best.view, isTurnClear }
  }
  const near = starts.map(fen => ({ fen, now: { moves: [], placement: placementOf(fen), fen } satisfies Candidate }))
    .map(({ fen, now }) => ({ fen, now, one: step(now) }))
  const close = near.flatMap(({ fen, now, one }) => rate(fen, [now, ...one]))
  // Two moves are looked at only if none or one does not explain everything: that takes longer
  if (close.some(entry => entry.doubt < CHESS_CLEAR_DOUBT)) return pick(close)
  return pick([...close, ...near.flatMap(({ fen, one }) => rate(fen, one.flatMap(step)))])
}

// ── The game ─────────────────────────────────────────────────────────────────

/** Why a photo that shows the board did not count: too poor, no possible position (a piece on its way), or a second one has to agree */
export type Doubt = 'blurred' | 'impossible' | 'second look'

export type Step =
  /** Nothing new on the board */
  | { readonly kind: 'same' }
  /** The board is there, but fits nothing yet – look again */
  | { readonly kind: 'unsure'; readonly why?: Doubt }
  /** One or two moves were played, or a new position was taken over */
  | { readonly kind: 'moved' }

export class Game {
  fen = DEFAULT_POSITION
  /** Moves of the user and the opponent, in order. After a lost thread the list simply goes on. */
  readonly played: Move[] = []
  /** Move suggested for the current position (UCI) */
  suggested = ''
  private confirmed = false
  /** What the last picture seemed to show when it did not fit exactly – it counts when the next one says the same */
  private pending: Placement | undefined
  /** The last photo, if nothing followed from it: together with the next one it may be enough */
  private unsolved: Reading | undefined
  /** The thread was lost and the board alone does not tell whose turn it is */
  isTurnOpen = false
  /** Pictures without any change since then */
  private stillLooks = 0

  constructor(readonly user: Side) {}

  /** false as well while it is not clear whose turn it is – better silent than a move too early */
  get isUsersTurn(): boolean {
    return !this.isTurnOpen && new Chess(this.fen).turn() === this.user
  }

  /**
   * Takes in what this PC read from a photo. Fitting moves count at once; if the thread is lost – however many moves
   * were missed – the board itself tells where the game stands: from one photo if every square is beyond doubt,
   * otherwise from two that agree.
   */
  look(reading: Reading, isAfterRival = false): Step {
    if (isAfterRival && this.isTurnOpen) this.openFor(this.user)
    const { unsolved } = this
    const both = unsolved && combined(unsolved, reading)
    // Two photos of different positions put together prove nothing: the newer one has to fit by itself as well
    const joint = both && this.lineIn(both, reading)
    const line = [this.lineIn(reading), joint].find(found => !!found && !this.isContradicted(found))
    const step = line ? this.follow(line) : this.relocate(reading, isAfterRival)
    this.unsolved = step.kind === 'unsure' ? reading : undefined
    return step
  }

  /** As seen with White at the bottom – from the user's side, and from the other one in case the board is turned */
  private viewsOf(reading: Reading): Reading[] {
    return [this.user, other(this.user)].map(bottom => bottom === 'w' ? reading : turned(reading))
  }

  /** The yellow squares show that the other side moved last: more was played than this line knows */
  private isContradicted({ start, moves, view }: Line): boolean {
    const last = moves.at(-1)
    const shown = last && !this.isTurnOpen ? turnFromMarks(view, placementOf(last.after)) : undefined
    return !!shown && shown !== new Chess(last?.after ?? start).turn()
  }

  private lineIn(reading: Reading, witness = reading): Line | undefined {
    const starts = this.isTurnOpen
      ? [this.user, other(this.user)].map(side => fenFromPlacement(placementOf(this.fen), side)).filter(fen => fen !== undefined)
      : [this.fen]
    const line = likeliestLine(starts, this.viewsOf(reading), this.suggested)
    if (!line || witness === reading) return line
    const [before, after] = [placementOf(line.start), placementOf(line.moves.at(-1)?.after ?? line.start)]
    const fits = this.viewsOf(witness).some(view => doubtIn(view)(after) <= CHESS_WITNESS_DOUBT && showsChanges(view, before, after))
    return fits ? line : undefined
  }

  private openFor(side: Side): void {
    this.fen = fenFromPlacement(placementOf(this.fen), side) ?? this.fen
    this.isTurnOpen = false
    this.stillLooks = 0
  }

  private follow({ start, moves, view, isTurnClear }: Line): Step {
    const wasOpen = this.isTurnOpen
    const shown = turnFromMarks(view, placementOf(moves.at(-1)?.after ?? start))
    if (!moves.length) {
      if (!wasOpen && (!shown || shown === new Chess(start).turn())) {
        this.stillLooks = 0
        return this.advance([], 0)
      }
      this.pending = undefined
      this.stillLooks++
      // The marks speak against the turn assumed so far: once is not enough for that.
      // Nothing moves for a while and nothing is marked: the user is waiting for a suggestion
      if (this.stillLooks < (wasOpen ? shown ? 1 : CHESS_PATIENCE : CHESS_MARK_LOOKS)) return { kind: 'same' }
      this.openFor(shown ?? this.user)
      return { kind: 'moved' }
    }
    this.fen = start
    this.stillLooks = 0
    this.isTurnOpen = false
    const step = this.advance(moves, 0)
    if (wasOpen && !isTurnClear) {
      if (shown) this.openFor(shown)
      else this.isTurnOpen = true
    }
    return step
  }

  /** The position in a reading, whatever came before. The user's side is at the bottom unless only the other way round is possible. */
  private positionIn(reading: Reading, sure: number): { readonly placement: Placement; readonly view: Reading } | undefined {
    return this.viewsOf(reading)
      .map(view => ({ view, placement: clearPlacement(view, sure) ?? '' }))
      .find(({ placement }) => !!placement && !!fenFromPlacement(placement, this.user))
  }

  /** What the last two photos show together – only if neither of them clearly shows something else anywhere */
  private agreedPosition(reading: Reading): ReturnType<Game['positionIn']> {
    const { unsolved } = this
    const found = unsolved && this.positionIn(combined(unsolved, reading), CHESS_SURE_TWICE)
    const fits = (photo: Reading): boolean => !!found && this.viewsOf(photo).some(view => couldBe(view, found.placement))
    return unsolved && fits(unsolved) && fits(reading) ? found : undefined
  }

  private relocate(reading: Reading, isAfterRival: boolean): Step {
    const single = this.confirmed ? this.positionIn(reading, CHESS_BEYOND_DOUBT) : undefined
    const isObvious = !!single && !!turnFromMarks(single.view, single.placement) && isReachable(placementOf(this.fen), single.placement)
    const found = isObvious ? single : this.agreedPosition(reading)
    if (!found) {
      if (!clearPlacement(reading)) return { kind: 'unsure', why: 'blurred' }
      return { kind: 'unsure', why: this.positionIn(reading, CHESS_SURE) ? 'second look' : 'impossible' }
    }
    const { placement, view } = found
    const isStart = placement === placementOf(DEFAULT_POSITION)
    const shown = isStart ? undefined : turnFromMarks(view, placement)
    const fen = isStart ? DEFAULT_POSITION : fenFromPlacement(placement, shown ?? this.user) ?? DEFAULT_POSITION
    this.isTurnOpen = !isStart && !shown && !isAfterRival && this.confirmed && !new Chess(fen).inCheck()
    this.stillLooks = 0
    this.confirmed = true
    this.fen = fen
    this.suggested = ''
    return { kind: 'moved' }
  }

  /**
   * Takes in what Claude read from the picture.
   * @param isAfterRival the user pressed the button because the opponent has moved
   */
  see(view: Placement, isAfterRival = false): Step {
    if (this.isTurnOpen && isAfterRival) this.isTurnOpen = false
    if (this.isTurnOpen) return this.findTurn(fromView(view, this.user))
    // The user's own side is at the bottom; the other way round counts only if it fits exactly
    const seen = fromView(view, this.user)
    const match = matchMoves(this.fen, seen, this.suggested)
    if (match) return this.advance(match.moves, match.misread)
    const longLine = matchLongLine(this.fen, seen)
    if (longLine) return this.advance(longLine, 0)
    const turned = matchMoves(this.fen, fromView(view, other(this.user)), this.suggested)
    if (turned?.misread === 0) return this.advance(turned.moves, 0)
    return this.adopt(seen, isAfterRival)
  }

  private isRepeated(placement: Placement): boolean {
    const repeated = !!this.pending && colourDiff(placement, this.pending) === 0
    this.pending = repeated ? undefined : placement
    return repeated
  }

  private advance(moves: readonly Move[], misread: number): Step {
    if (!moves.length) {
      this.pending = undefined
      const isFirstLook = !this.confirmed
      this.confirmed = true
      return isFirstLook ? { kind: 'moved' } : { kind: 'same' }
    }
    // Two pictures with different misread squares but the same move behind them: that is the move
    if (misread > 0 && !this.isRepeated(placementOf(moves.at(-1)?.after ?? this.fen))) return { kind: 'unsure' }
    this.pending = undefined
    this.confirmed = true
    this.played.push(...moves)
    this.fen = moves.at(-1)?.after ?? this.fen
    this.suggested = ''
    return { kind: 'moved' }
  }

  /** Whose piece moves next tells whose turn it was. If nothing moves for a while, the user is waiting for a suggestion. */
  private findTurn(seen: Placement): Step {
    const readings = [this.user, other(this.user)]
      .map(side => fenFromPlacement(placementOf(this.fen), side))
      .filter(fen => fen !== undefined)
      .map(fen => ({ fen, match: matchMoves(fen, seen) }))
      .filter(reading => !!reading.match)
      .sort((a, b) => (a.match?.misread ?? 0) - (b.match?.misread ?? 0) || (a.match?.moves.length ?? 0) - (b.match?.moves.length ?? 0))
    const [best, second] = readings
    if (!best?.match) return this.adopt(seen, false)
    const { moves, misread } = best.match
    if (!moves.length) {
      this.pending = undefined
      this.stillLooks++
      if (this.stillLooks < CHESS_PATIENCE) return { kind: 'same' }
      this.isTurnOpen = false
      return { kind: 'moved' }
    }
    this.stillLooks = 0
    // One move of each side: the order cannot be seen, so the question stays open
    const isOpen = second?.match?.misread === misread && second.match.moves.length === moves.length
    const step = this.advance(moves, misread)
    if (step.kind === 'moved') this.isTurnOpen = isOpen
    return step
  }

  /** No legal line leads here: take the position as it is – at once at the start (a puzzle), later after a second look. */
  private adopt(placement: Placement, isAfterRival: boolean): Step {
    const fen = fenFromPlacement(placement, this.user)
    if (!fen) return { kind: 'unsure' }
    if (this.confirmed && !this.isRepeated(placement)) return { kind: 'unsure' }
    // At the start and after the button it is the user's turn; a check tells it as well
    this.isTurnOpen = this.confirmed && !isAfterRival && !new Chess(fen).inCheck()
    this.stillLooks = 0
    this.pending = undefined
    this.confirmed = true
    this.fen = fen
    this.suggested = ''
    return { kind: 'moved' }
  }
}

// ── After the game ───────────────────────────────────────────────────────────

export interface Mistake { readonly number: number; readonly played: Move; readonly better: Move; readonly loss: number }

/** Won is won: beyond this a few points more or less say nothing about a mistake */
function capped(score: number): number {
  return Math.max(-CHESS_SCORE_CAP, Math.min(CHESS_SCORE_CAP, score))
}

/** The user's most expensive moves, worst first. `score` rates a position for the side to move. */
export async function worstMoves(
  played: readonly Move[],
  user: Side,
  evaluatePosition: (fen: string) => Promise<{ readonly best: string; readonly score: number }>,
): Promise<Mistake[]> {
  const own = played.filter(move => move.color === user)
  // One after the other: if `evaluatePosition` gives up, nothing is left waiting in front of a new game
  const rated = await own.reduce<Promise<readonly (Mistake | undefined)[]>>(async (previous, move, index) => [...await previous, await rate(move, index)], Promise.resolve([]))
  return rated
    .filter((entry): entry is Mistake => !!entry && entry.loss >= CHESS_MIN_LOSS)
    .sort((a, b) => b.loss - a.loss)
    .slice(0, CHESS_WORST_MOVES)

  async function rate(move: Move, index: number): Promise<Mistake | undefined> {
    const before = await evaluatePosition(move.before)
    const better = moveFromUci(move.before, before.best)
    if (!better || better.lan === move.lan) return undefined
    const after = new Chess(move.after)
    // After the user's move it is the opponent's turn, so a good score there is bad for the user
    const reached = after.isCheckmate() ? before.score : after.isGameOver() ? 0 : -(await evaluatePosition(move.after)).score
    return { number: index + 1, played: move, better, loss: capped(before.score) - capped(reached) }
  }
}

export function reviewText(mistakes: readonly Mistake[], ownMoves: number): string {
  if (!ownMoves) return 'No llegué a ver jugadas tuyas, así que no hay nada para repasar.'
  if (!mistakes.length) return `Repasé tus ${ownMoves} jugadas y no encontré errores importantes.`
  const lines = [...mistakes]
    .sort((a, b) => a.number - b.number)
    .map(m => `En tu jugada ${m.number} moviste ${fullMove(m.played).toLowerCase()}. Convenía ${fullMove(m.better).toLowerCase()}.`)
  return `${mistakes.length === 1 ? 'Tu peor error' : `Tus ${mistakes.length} peores errores`}. ${lines.join(' ')}`
}
