/** Chess: reading the board, following the game, words, engine and review. */

import { mkdtempSync, readdirSync, rmSync, writeFileSync } from 'fs'
import { tmpdir } from 'os'
import { join } from 'path'
import { createPhotosFolder, keepUnread } from '../lib/chess-photos.ts'
import { afterAll, describe, expect, test } from 'bun:test'
import { Chess, DEFAULT_POSITION } from 'chess.js'
import { CHESS_MOVE_TIME_MS, CHESS_PHOTOS_MAX } from '../lib/constants.ts'
import {
  fenFromPlacement, fullMove, Game, gameOverText, hintText, matchLongLine, matchMoves, moveFromUci, parseRows, placementOf, reviewText, spokenMove, viewRows, worstMoves,
} from '../lib/chess.ts'
import type { Side } from '../lib/chess.ts'
import { crashEngine, evaluate, stopEngine } from '../lib/engine.ts'
import { bestMove, ponder } from '../lib/ponder.ts'

afterAll(stopEngine)

const ENGINE_TEST_TIMEOUT_MS = 60_000

function after(...moves: string[]): string {
  const game = new Chess()
  moves.forEach(move => game.move(move))
  return game.fen()
}

/** What Claude would report for a position, seen from the user's side */
function view(fen: string, bottom: Side): string {
  return viewRows(fen, bottom).join('')
}

function smudge(placement: string, index: number, piece: string): string {
  return placement.slice(0, index) + piece + placement.slice(index + 1)
}

describe('reading the board', () => {
  test('accepts eight rows of eight squares and nothing else', () => {
    expect(parseRows(viewRows(DEFAULT_POSITION, 'w'))).toBe(placementOf(DEFAULT_POSITION))
    expect(parseRows(['rnbqkbnr'])).toBeUndefined()
    expect(parseRows(Array(8).fill('8'))).toBeUndefined()
    expect(parseRows('rnbqkbnr')).toBeUndefined()
  })

  test('black at the bottom sees the board turned', () => {
    expect(viewRows(DEFAULT_POSITION, 'b')[0]).toBe('RNBKQBNR')
    expect(viewRows(DEFAULT_POSITION, 'b')[7]).toBe('rnbkqbnr')
  })
})

describe('which moves were played', () => {
  test('none, one and two moves', () => {
    expect(matchMoves(DEFAULT_POSITION, placementOf(DEFAULT_POSITION))?.moves).toHaveLength(0)
    expect(matchMoves(DEFAULT_POSITION, placementOf(after('e4')))?.moves.map(m => m.san)).toEqual(['e4'])
    expect(matchMoves(DEFAULT_POSITION, placementOf(after('e4', 'c5')))?.moves.map(m => m.san)).toEqual(['e4', 'c5'])
  })

  test('capture and recapture, castling and promotion', () => {
    const before = after('e4', 'd5', 'exd5')
    expect(matchMoves(before, placementOf(after('e4', 'd5', 'exd5', 'Qxd5', 'Nc3')))?.moves.map(m => m.san)).toEqual(['Qxd5', 'Nc3'])
    const castle = after('e4', 'e5', 'Nf3', 'Nc6', 'Bc4', 'Bc5')
    expect(matchMoves(castle, placementOf(after('e4', 'e5', 'Nf3', 'Nc6', 'Bc4', 'Bc5', 'O-O')))?.moves.map(m => m.san)).toEqual(['O-O'])
    const pawn = '8/P6k/8/8/8/8/8/K7 w - - 0 1'
    expect(matchMoves(pawn, placementOf('Q7/7k/8/8/8/8/8/K7 b - - 0 1'))?.moves[0]?.lan).toBe('a7a8q')
    expect(matchMoves(pawn, placementOf('N7/7k/8/8/8/8/8/K7 b - - 0 1'))?.moves[0]?.lan).toBe('a7a8n')
  })

  test('pieces taken for another type do not matter, only their colour', () => {
    const seen = placementOf(after('Nf3')).replace('q', 'k').replace('B', 'P')
    expect(matchMoves(DEFAULT_POSITION, seen)?.moves.map(m => m.san)).toEqual(['Nf3'])
  })

  test('more than two moves need a line that fits every square', () => {
    const seen = placementOf(after('e4', 'e5', 'Nf3', 'Nc6'))
    expect(matchMoves(DEFAULT_POSITION, seen)).toBeUndefined()
    expect(matchLongLine(DEFAULT_POSITION, seen)).toHaveLength(4)
    expect(matchLongLine(DEFAULT_POSITION, smudge(seen, 40, 'n'))).toBeUndefined()
  })
})

describe('following a game', () => {
  test('a whole game with black, seen from the black side', () => {
    const game = new Game('b')
    const line = ['e4', 'e5', 'Nf3', 'Nc6', 'Bb5', 'a6', 'Bxc6', 'dxc6', 'O-O', 'f6', 'd4', 'exd4', 'Nxd4', 'c5']
    expect(game.see(view(DEFAULT_POSITION, 'b')).kind).toBe('moved')
    expect(game.isUsersTurn).toBe(false)
    line.forEach((_, i) => {
      expect(game.see(view(after(...line.slice(0, i + 1)), 'b')).kind).toBe('moved')
    })
    expect(game.fen).toBe(after(...line))
    expect(game.played.map(m => m.san)).toEqual(line)
    expect(game.see(view(game.fen, 'b')).kind).toBe('same')
  })

  test('a misread square needs a second look before it counts', () => {
    const game = new Game('w')
    game.see(view(DEFAULT_POSITION, 'w'))
    const seen = smudge(view(after('e4', 'e5'), 'w'), 40, 'n') // a knight where nothing stands
    expect(game.see(seen).kind).toBe('unsure')
    expect(game.fen).toBe(DEFAULT_POSITION)
    // The next picture has another flaw, but the same moves behind it
    expect(game.see(smudge(view(after('e4', 'e5'), 'w'), 17, 'b')).kind).toBe('moved')
    expect(game.fen).toBe(after('e4', 'e5'))
  })

  const LOST = ['e4', 'e5', 'Nf3', 'Nc6', 'Bb5', 'a6']
  function lostGame(line: string[]): Game {
    const game = new Game('w')
    game.see(view(DEFAULT_POSITION, 'w'))
    expect(game.see(view(after(...line), 'w')).kind).toBe('unsure')
    expect(game.see(view(after(...line), 'w')).kind).toBe('moved')
    expect(placementOf(game.fen)).toBe(placementOf(after(...line)))
    return game
  }

  test('after a lost thread it stays silent until the opponent has moved', () => {
    const line = [...LOST, 'Ba4'] // the opponent's turn
    const game = lostGame(line)
    expect(game.isUsersTurn).toBe(false)
    expect(game.see(view(after(...line), 'w')).kind).toBe('same')
    expect(game.isUsersTurn).toBe(false)
    expect(game.see(view(after(...line, 'Nf6'), 'w')).kind).toBe('moved')
    expect(game.isUsersTurn).toBe(true)
  })

  test('after a lost thread the own move leaves the turn with the opponent', () => {
    const game = lostGame(LOST)
    expect(game.see(view(after(...LOST, 'Ba4'), 'w')).kind).toBe('moved')
    expect(game.isUsersTurn).toBe(false)
    game.see(view(after(...LOST, 'Ba4', 'Nf6'), 'w'))
    expect(game.isUsersTurn).toBe(true)
  })

  test('after a lost thread it does not wait forever', () => {
    const game = lostGame(LOST)
    const looks = [1, 2, 3].map(() => game.see(view(after(...LOST), 'w')).kind)
    expect(looks).toEqual(['same', 'same', 'moved'])
    expect(game.isUsersTurn).toBe(true)
  })

  test('the button settles whose turn it is', () => {
    const game = new Game('w')
    game.see(view(DEFAULT_POSITION, 'w'))
    game.see(view(after(...LOST), 'w'), true)
    expect(game.see(view(after(...LOST), 'w'), true).kind).toBe('moved')
    expect(game.isUsersTurn).toBe(true)
  })

  test('starts from a puzzle at once', () => {
    const game = new Game('b')
    expect(game.see(view('5r1k/6pp/8/8/8/8/6PP/5R1K b - - 0 1', 'b')).kind).toBe('moved')
    expect(game.isUsersTurn).toBe(true)
  })

  test('refuses impossible positions', () => {
    expect(fenFromPlacement(placementOf('8/8/8/8/8/8/8/K7 w - - 0 1'), 'w')).toBeUndefined()
    expect(new Game('w').see('.'.repeat(64)).kind).toBe('unsure')
  })

  test('a king in check has to move, whoever was expected', () => {
    expect(fenFromPlacement(placementOf('7k/7R/8/8/8/8/8/K7 w - - 0 1'), 'w')).toContain(' b ')
  })
})

describe('words', () => {
  const said = (fen: string, uci: string): string => spokenMove(moveFromUci(fen, uci)!)

  test('says only what moves and where to', () => {
    expect(said(DEFAULT_POSITION, 'g1f3')).toBe('Caballo, efe tres')
    expect(said(DEFAULT_POSITION, 'd2d4')).toBe('Peón, de cuatro')
    // Two knights can go to d2, two rooks to a4
    expect(said('4k3/8/8/8/8/5N2/8/1N2K3 w - - 0 1', 'b1d2')).toBe('Caballo, de be uno, a de dos')
    expect(said('4k3/8/8/8/7R/8/8/R3K3 w - - 0 1', 'a1a4')).toBe('Torre, de a uno, hasta a cuatro')
    expect(said(after('e4', 'e5', 'Nf3', 'Nc6', 'Bc4', 'Bc5'), 'e1g1')).toBe('Enroque corto')
    expect(said('8/P6k/8/8/8/8/8/K7 w - - 0 1', 'a7a8q')).toBe('Peón, a ocho, pedís dama')
  })

  test('the review names both squares', () => {
    expect(fullMove(moveFromUci(DEFAULT_POSITION, 'g1f3')!)).toBe('Caballo de ge uno a efe tres')
    expect(fullMove(moveFromUci(DEFAULT_POSITION, 'd2d4')!)).toBe('Peón desde de dos a de cuatro')
  })

  test('knows how the game ended', () => {
    const mate = after('f3', 'e5', 'g4', 'Qh4#')
    expect(gameOverText(mate, 'b')).toBe('Jaque mate. Ganaste.')
    expect(gameOverText(mate, 'w')).toBe('Jaque mate. Perdiste.')
    expect(gameOverText(DEFAULT_POSITION, 'w')).toBe('')
  })
})

describe('Stockfish', () => {
  test('finds a mate in one', async () => {
    const result = await evaluate('5r1k/6pp/8/8/8/8/6PP/5R1K b - - 0 1', CHESS_MOVE_TIME_MS)
    expect(result.best).toBe('f8f1')
    expect(result.score).toBeGreaterThan(9000)
  }, ENGINE_TEST_TIMEOUT_MS)

  test('answers several questions in order and starts again after a stop', async () => {
    const both = await Promise.all([evaluate(DEFAULT_POSITION, 50), evaluate('7k/8/8/8/8/8/6q1/7K w - - 0 1', 50)])
    expect(both[0].best).toHaveLength(4)
    expect(both[1].best).toBe('h1g2')
    stopEngine()
    expect((await evaluate(DEFAULT_POSITION, 50)).best).toHaveLength(4)
  }, ENGINE_TEST_TIMEOUT_MS)

  test('has the answer ready when the opponent has moved', async () => {
    await ponder(after('e4'))
    const started = performance.now()
    const move = await bestMove(after('e4', 'e5'))
    expect(performance.now() - started).toBeLessThan(20)
    expect(move).toHaveLength(4)
  }, ENGINE_TEST_TIMEOUT_MS)

  test('stops thinking ahead at once when something else is asked', async () => {
    const ahead = ponder(after('d4'))
    const started = performance.now()
    expect(await bestMove('5r1k/6pp/8/8/8/8/6PP/5R1K b - - 0 1')).toBe('f8f1')
    expect(performance.now() - started).toBeLessThan(1500)
    await ahead
  }, ENGINE_TEST_TIMEOUT_MS)

  test('a stop in the middle does not block the next game', async () => {
    const ahead = ponder(after('c4'))
    await Bun.sleep(300)
    stopEngine()
    const started = performance.now()
    expect(await bestMove(after('e4', 'e5'))).toHaveLength(4)
    expect(performance.now() - started).toBeLessThan(3000)
    await ahead
  }, ENGINE_TEST_TIMEOUT_MS)

  test('the review names the blunder', async () => {
    const chess = new Chess()
    ;['e4', 'e5', 'Bc4', 'Nc6', 'Qh5', 'Nf6', 'Qxf7#'].forEach(move => chess.move(move))
    const mistakes = await worstMoves(chess.history({ verbose: true }), 'b', fen => evaluate(fen, 100))
    expect(mistakes[0]?.played.san).toBe('Nf6')
    expect(reviewText(mistakes, 3)).toContain('En tu jugada 3 moviste caballo de ge ocho a efe seis. Convenía')
    expect(reviewText([], 0)).toContain('No llegué a ver')
  }, ENGINE_TEST_TIMEOUT_MS)
})

describe('hints', () => {
  const hint = (fen: string, san: string): string => hintText(new Chess(fen).move(san))
  test('point the way without giving the move away', () => {
    expect(hint('6k1/5ppp/8/8/8/8/8/R5K1 w - - 0 1', 'Ra8#')).toBe('Hay mate en una.')
    expect(hint('rnbqkbnr/ppp1pppp/8/3p4/4P3/8/PPPP1PPP/RNBQKBNR w KQkq - 0 2', 'exd5')).toBe('Hay una captura buena.')
    expect(hint('4k3/8/8/8/8/8/8/R3K3 w - - 0 1', 'Ra8+')).toBe('Buscá un jaque.')
    // A pawn attacks the bishop
    expect(hint('rnbqkbnr/1ppp1ppp/p7/1B2p3/4P3/8/PPPP1PPP/RNBQK1NR w KQkq - 0 3', 'Ba4')).toBe('Cuidado con tu alfil.')
    expect(hint(DEFAULT_POSITION, 'Nf3')).toBe('Pensá en el caballo.')
  })
  test('never name a square', () => {
    const game = new Chess()
    game.moves({ verbose: true }).forEach(move => expect(hintText(move)).not.toMatch(/[a-h][1-8]/))
  })
})

describe('the engine under trouble', () => {
  test('a crash is noticed at once and a new engine answers', async () => {
    await evaluate(DEFAULT_POSITION, 50)
    const started = performance.now()
    const answer = evaluate(DEFAULT_POSITION, 1500)
    await Bun.sleep(200)
    crashEngine()
    expect((await answer).best).toMatch(/^[a-h][1-8][a-h][1-8]$/)
    // Before, only the time limit of 6.5 s ended this
    expect(performance.now() - started).toBeLessThan(5000)
  }, ENGINE_TEST_TIMEOUT_MS)

  test('a stopped engine stays stopped', async () => {
    const answer = evaluate(DEFAULT_POSITION, 1500)
    await Bun.sleep(300)
    stopEngine()
    await expect(answer).rejects.toThrow('was stopped')
  }, ENGINE_TEST_TIMEOUT_MS)

  test('a review can be given up after the current position', async () => {
    const chess = new Chess()
    ;['e4', 'e5', 'Nf3', 'Nc6', 'Bb5', 'a6'].forEach(move => chess.move(move))
    const asked: string[] = []
    const review = worstMoves(chess.history({ verbose: true }), 'w', async fen => {
      asked.push(fen)
      if (asked.length > 1) throw new Error('new game')
      return { best: 'e2e4', score: 0 }
    })
    await expect(review).rejects.toThrow('new game')
    expect(asked).toHaveLength(2)
  })
})

describe('photos that could not be read', () => {
  test('are kept only when switched on, at most fifty, and nothing else is touched', () => {
    const home = mkdtempSync(join(tmpdir(), 'chess-photos-'))
    const photo = join(home, 'photo.jpg')
    writeFileSync(photo, 'x')
    expect(keepUnread(home, photo, 'blurred')).toBe(false)
    const folder = createPhotosFolder(home)
    writeFileSync(join(folder, 'familia.jpg'), 'x')
    Array.from({ length: CHESS_PHOTOS_MAX + 3 }, (_, i) => keepUnread(home, photo, 'no board', new Date(Date.UTC(2026, 0, 1, 0, i))))
    const names = readdirSync(folder).sort()
    expect(names).toHaveLength(CHESS_PHOTOS_MAX + 1)
    expect(names).toContain('familia.jpg')
    expect(names[0]).toContain('00-03-00')
    rmSync(home, { recursive: true, force: true })
  })
})
