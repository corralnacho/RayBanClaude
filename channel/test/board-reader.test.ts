/** Reading a board from a photo on this PC, and what the game makes of it. */

import { describe, expect, test } from 'bun:test'
import { Chess, DEFAULT_POSITION } from 'chess.js'
import { readBoardPhoto } from '../lib/board-reader.ts'
import { Game, viewRows } from '../lib/chess.ts'
import { boardPhoto, colours } from './board-photo.ts'

const MIDDLE_GAME = 'r1b1kb1r/2p2ppp/1pn3q1/p2N4/3P3P/3B1N2/PPP2P2/R2Q1R1K w kq - 1 14'

function after(...moves: string[]): string {
  const game = new Chess()
  moves.forEach(move => game.move(move))
  return game.fen()
}

/** Right on every square, or marked as unsure on a few – but never wrong */
function expectReading(photo: Uint8Array, expected: string, maxUnsure = 0): void {
  const seen = readBoardPhoto(photo) ?? ''
  const unsure = [...seen].filter(c => c === '?').length
  expect([...seen].map((c, i) => c === '?' ? expected[i] : c).join('')).toBe(expected)
  expect(unsure).toBeLessThanOrEqual(maxUnsure)
}

describe('the photo', () => {
  test('is read from both sides, tilted and small', () => {
    expectReading(boardPhoto(DEFAULT_POSITION, 'w'), colours(DEFAULT_POSITION, 'w'))
    expectReading(boardPhoto(MIDDLE_GAME, 'b', { tilt: -0.12 }), colours(MIDDLE_GAME, 'b'), 3)
    expectReading(boardPhoto(MIDDLE_GAME, 'w', { squareSize: 26 }), colours(MIDDLE_GAME, 'w'), 3)
  })

  test('yellow squares of the last move do not matter, not even at the edge', () => {
    expectReading(boardPhoto(MIDDLE_GAME, 'w', { marked: [1, 22, 56, 63] }), colours(MIDDLE_GAME, 'w'), 3)
  })

  test('without a board or damaged gives nothing', () => {
    expect(readBoardPhoto(boardPhoto(DEFAULT_POSITION, 'w', { squareSize: 3 }))).toBeUndefined()
    expect(readBoardPhoto(new Uint8Array([0xff, 0xd8, 0xff, 1, 2, 3]))).toBeUndefined()
  })
})

describe('the game recognizes', () => {
  const line = ['e4', 'e5', 'Nf3', 'Nc6', 'Bb5', 'a6', 'Bxc6', 'dxc6', 'O-O']

  test('every move of a game from the colours alone', () => {
    const game = new Game('b')
    ;[[], ...line.map((_, i) => line.slice(0, i + 1))].forEach(moves => {
      const view = game.recognize(colours(after(...moves), 'b'))
      expect(view).toBeDefined()
      expect(game.see(view!).kind).toBe('moved')
    })
    expect(game.fen).toBe(after(...line))
  })

  test('quickly, also in the middle of a game and when nothing fits', () => {
    const game = new Game('w')
    game.see(viewRows(MIDDLE_GAME, 'w').join(''))
    const next = new Chess(MIDDLE_GAME)
    next.move('Nxb6')
    const started = performance.now()
    expect(game.recognize(colours(next.fen(), 'w'))).toBeDefined()
    expect(game.recognize(colours(DEFAULT_POSITION, 'w'))).toBeUndefined()
    expect(performance.now() - started).toBeLessThan(600)
  })

  test('nothing it cannot be sure of', () => {
    const game = new Game('w')
    // A puzzle: the colours do not tell which pieces these are
    expect(game.recognize(colours(MIDDLE_GAME, 'w'))).toBeUndefined()
    // A piece on its way: gone from its square, not yet on another
    expect(game.recognize(colours(DEFAULT_POSITION, 'w').replace('wwwwwwwwwwwwwwww', 'wwww.wwwwwwwwwww'))).toBeUndefined()
    // Pawn on e3 or e4? Both squares are unclear
    const seen = [...colours(after('e4'), 'w')].map((c, i) => i === 36 || i === 44 ? '?' : c).join('')
    expect(game.recognize(seen)).toBeUndefined()
  })

  test('a promotion only with the help of Claude', () => {
    const game = new Game('w')
    game.see(viewRows('8/P6k/8/8/8/8/8/K7 w - - 0 1', 'w').join(''))
    expect(game.recognize(colours('Q7/7k/8/8/8/8/8/K7 b - - 0 1', 'w'))).toBeUndefined()
  })

  test('after a lost thread it still waits until it is clear whose turn it is', () => {
    const game = new Game('w')
    game.see(viewRows(DEFAULT_POSITION, 'w').join(''))
    const lost = ['d4', 'd5', 'c4', 'e6', 'Nc3', 'Nf6', 'Bg5']
    game.see(viewRows(after(...lost), 'w').join(''))
    game.see(viewRows(after(...lost), 'w').join(''))
    expect(game.isUsersTurn).toBe(false)
    const view = game.recognize(colours(after(...lost, 'Be7'), 'w'))
    expect(view).toBeDefined()
    game.see(view!)
    expect(game.isUsersTurn).toBe(true)
  })
})
