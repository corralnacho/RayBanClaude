/** Reading a board from a photo on this PC, and what the game makes of it. */

import { describe, expect, test } from 'bun:test'
import { Chess, DEFAULT_POSITION } from 'chess.js'
import { clearPlacement, turnFromMarks, turned } from '../lib/board-guess.ts'
import { readBoardPhoto } from '../lib/board-reader.ts'
import type { Reading } from '../lib/board-reader.ts'
import { Game, placementOf, viewRows } from '../lib/chess.ts'
import type { Side } from '../lib/chess.ts'
import { KINDS } from '../lib/square-net.ts'
import { boardPhoto } from './board-photo.ts'

const MIDDLE_GAME = 'r1b1kb1r/2p2ppp/1pn3q1/p2N4/3P3P/3B1N2/PPP2P2/R2Q1R1K w kq - 1 14'
const LINE = ['e4', 'e5', 'Nf3', 'Nc6', 'Bb5', 'a6', 'Bxc6', 'dxc6', 'O-O', 'Bg4', 'h3', 'Bxf3', 'Qxf3']

function after(...moves: string[]): Chess {
  const game = new Chess()
  moves.forEach(move => game.move(move))
  return game
}

function squareIndex(square: string): number {
  return (8 - Number(square[1])) * 8 + 'abcdefgh'.indexOf(square[0] ?? '')
}

/** A reading without a photo: sure of every square, except for those given as "this or that" */
function reading(fen: string, { bottom = 'w', marks = [], doubts = {} }: { bottom?: Side; marks?: readonly string[]; doubts?: Readonly<Record<string, string>> } = {}): Reading {
  const squares = [...placementOf(fen)].map((piece, i) => {
    const doubt = Object.entries(doubts).find(([square]) => squareIndex(square) === i)?.[1]
    const likely = doubt ?? piece
    return {
      kinds: [...KINDS].map(kind => likely.includes(kind) ? Math.log(0.98 / likely.length) : Math.log(0.0001)),
      marked: marks.some(square => squareIndex(square) === i) ? 0.95 : 0.02,
    }
  })
  return bottom === 'w' ? squares : turned(squares)
}

/** The position after these moves, with the last move in yellow */
function shown(moves: readonly string[], bottom: Side = 'w'): Reading {
  const game = after(...moves)
  const last = game.history({ verbose: true }).at(-1)
  return reading(game.fen(), { bottom, marks: last ? [last.from, last.to] : [] })
}

function expectReading(photo: Uint8Array, fen: string, bottom: Side): void {
  expect(clearPlacement(readBoardPhoto(photo) ?? [])).toBe(viewRows(fen, bottom).join(''))
}

describe('the photo', () => {
  test('is read piece by piece from both sides, tilted and small', () => {
    expectReading(boardPhoto(DEFAULT_POSITION, 'w'), DEFAULT_POSITION, 'w')
    expectReading(boardPhoto(MIDDLE_GAME, 'b', { tilt: -0.12 }), MIDDLE_GAME, 'b')
    expectReading(boardPhoto(MIDDLE_GAME, 'w', { squareSize: 28 }), MIDDLE_GAME, 'w')
  })

  test('shows the last move in yellow, also at the edge', () => {
    const seen = readBoardPhoto(boardPhoto(MIDDLE_GAME, 'w', { marked: [1, 22, 56, 63] })) ?? []
    expect(clearPlacement(seen)).toBe(placementOf(MIDDLE_GAME))
    expect(seen.flatMap(({ marked }, i) => marked > 0.5 ? [i] : [])).toEqual([1, 22, 56, 63])
  })

  test('without a board or damaged gives nothing', () => {
    expect(readBoardPhoto(boardPhoto(DEFAULT_POSITION, 'w', { squareSize: 3 }))).toBeUndefined()
    expect(readBoardPhoto(new Uint8Array([0xff, 0xd8, 0xff, 1, 2, 3]))).toBeUndefined()
  })
})

describe('the yellow squares', () => {
  test('tell whose turn it is', () => {
    const turnOf = (seen: Reading, fen: string): Side | undefined => turnFromMarks(seen, placementOf(fen))
    const fen = after('e4').fen()
    expect(turnOf(reading(fen, { marks: ['e2', 'e4'] }), fen)).toBe('b')
    // The user has clicked a knight as well: it cannot have come from e2
    expect(turnOf(reading(fen, { marks: ['e2', 'e4', 'b8'] }), fen)).toBe('b')
    expect(turnOf(reading(fen, { marks: [] }), fen)).toBeUndefined()
    expect(turnOf(reading(fen, { marks: ['e2'] }), fen)).toBeUndefined()
  })
})

describe('the game', () => {
  test('follows every move, seen from the black side', () => {
    const game = new Game('b')
    ;[[], ...LINE.map((_, i) => LINE.slice(0, i + 1))].forEach(moves => {
      expect(game.look(shown(moves, 'b')).kind).toBe('moved')
      expect(game.fen).toBe(after(...moves).fen())
    })
  })

  test('settles unclear squares with the rules', () => {
    const game = new Game('w')
    game.look(shown([]))
    // Knight, bishop or pawn on f3? Only the knight can get there while leaving g1
    expect(game.look(reading(after('Nf3').fen(), { doubts: { f3: 'NBP' } })).kind).toBe('moved')
    expect(game.played.at(-1)?.san).toBe('Nf3')
  })

  test('does not guess: pawn on e3 or e4?', () => {
    const game = new Game('w')
    game.look(shown([]))
    expect(game.look(reading(after('e4').fen(), { doubts: { e3: 'P.', e4: 'P.' } }))).toEqual({ kind: 'unsure', why: 'blurred' })
    expect(game.played).toHaveLength(0)
  })

  test('sees what a pawn turned into', () => {
    const game = new Game('w')
    game.look(reading('8/P6k/8/8/8/8/8/K7 w - - 0 1'))
    game.look(reading('8/P6k/8/8/8/8/8/K7 w - - 0 1'))
    expect(game.look(reading('N7/7k/8/8/8/8/8/K7 b - - 0 1')).kind).toBe('moved')
    expect(game.played.at(-1)?.promotion).toBe('n')
  })

  test('finds its place again however many moves were missed, and knows whose turn it is', () => {
    const game = new Game('b')
    game.look(shown([], 'b'))
    expect(game.look(shown(LINE, 'b')).kind).toBe('moved')
    expect(placementOf(game.fen)).toBe(placementOf(after(...LINE).fen()))
    expect(game.isUsersTurn).toBe(true)
  })

  test('puts two photos together when each has another blurred spot', () => {
    const game = new Game('w')
    game.look(shown([]))
    const fen = after(...LINE).fen()
    expect(game.look(reading(fen, { marks: ['d1', 'f3'], doubts: { a8: 'rn', e8: 'kq' } }))).toEqual({ kind: 'unsure', why: 'blurred' })
    expect(game.look(reading(fen, { marks: ['d1', 'f3'], doubts: { h8: 'r.' } })).kind).toBe('moved')
    expect(placementOf(game.fen)).toBe(placementOf(fen))
  })

  test('without yellow squares it stays silent until somebody has moved', () => {
    const game = new Game('w')
    const lost = ['d4', 'd5', 'c4', 'e6', 'Nc3', 'Nf6', 'Bg5']
    game.look(shown([]))
    game.look(reading(after(...lost).fen()))
    game.look(reading(after(...lost).fen()))
    expect(game.isUsersTurn).toBe(false)
    game.look(reading(after(...lost, 'Be7').fen()))
    expect(game.isUsersTurn).toBe(true)
  })

  test('a piece on its way or two different pictures change nothing', () => {
    const game = new Game('w')
    game.look(shown([]))
    const { fen } = game
    expect(game.look(reading(DEFAULT_POSITION.replace('RNBQKBNR', 'RNBQ1BNR')))).toEqual({ kind: 'unsure', why: 'impossible' })
    expect(game.look(reading(after(...LINE).fen()))).toEqual({ kind: 'unsure', why: 'second look' })
    expect(game.look(reading(after(...LINE.slice(0, 8)).fen())).kind).toBe('unsure')
    expect(game.fen).toBe(fen)
  })

  test('believes the yellow squares when more was played than it saw', () => {
    // Bishop to c4 and on to b5 looks like Bb5, Nf6 with White to move – but the last move was White's
    const game = new Game('w')
    game.look(shown(['e4']))
    game.look(shown(['e4', 'e5', 'Nf3', 'Nc6']))
    game.look(shown(['e4', 'e5', 'Nf3', 'Nc6', 'Bc4', 'Nf6', 'Bb5']))
    expect(game.isUsersTurn).toBe(false)
    expect(placementOf(game.fen)).toBe(placementOf(after('e4', 'e5', 'Nf3', 'Nc6', 'Bb5', 'Nf6').fen()))
  })

  test('a new game starts from the beginning, with White to move', () => {
    const game = new Game('b')
    game.look(shown([], 'b'))
    game.look(shown(LINE, 'b'))
    game.look(shown([], 'b'))
    game.look(shown([], 'b'))
    expect(game.fen).toBe(DEFAULT_POSITION)
    expect(game.isUsersTurn).toBe(false)
  })
})
