/** What a reading of a board says about whole positions: how well one fits, which one it shows, whose turn it is. */

import { BOARD_SIDE, CHESS_LEAST_LIKELY, CHESS_MARKED, CHESS_MAX_MOVE_DOUBT, CHESS_SURE } from './constants.ts'
import { KINDS } from './square-net.ts'
import type { SquareGuess } from './square-net.ts'
import type { Reading } from './board-reader.ts'
import type { Placement, Side } from './chess.ts'

const EMPTY = '.'

/** Seen from the other side of the board */
export function turned(reading: Reading): Reading {
  return [...reading].reverse()
}

function likelihood(kinds: readonly number[], piece: string): number {
  return Math.max(kinds[KINDS.indexOf(piece)] ?? CHESS_LEAST_LIKELY, CHESS_LEAST_LIKELY)
}

/**
 * How much has to be explained away if the board really stood like this: 0 = every square shows just that.
 * Built once per reading, because hundreds of positions are compared with it.
 */
export function doubtIn(reading: Reading): (placement: Placement) => number {
  const costs = reading.map(({ kinds }) => {
    const best = Math.max(...kinds)
    return new Map([...KINDS].map(piece => [piece, best - likelihood(kinds, piece)]))
  })
  return placement => costs.reduce((sum, cost, i) => sum + (cost.get(placement[i] ?? EMPTY) ?? 0), 0)
}

/** A move has to be seen where it happened: every square it changed must look changed, whatever the rest of the board says. */
export function showsChanges(reading: Reading, before: Placement, after: Placement): boolean {
  return reading.every((square, i) => before[i] === after[i] || couldShow(square, after[i] ?? EMPTY))
}

/** No single square speaks clearly against this position */
export function couldBe(reading: Reading, placement: Placement): boolean {
  return reading.every((square, i) => couldShow(square, placement[i] ?? EMPTY))
}

function couldShow({ kinds }: SquareGuess, piece: string): boolean {
  return Math.max(...kinds) - likelihood(kinds, piece) <= CHESS_MAX_MOVE_DOUBT
}

/** Two photos of the same position know more than one: what was blurred in the first may be clear in the second. */
export function combined(a: Reading, b: Reading): Reading {
  return a.map((square, i) => {
    const sums = [...KINDS].map(piece => likelihood(square.kinds, piece) + likelihood(b[i]?.kinds ?? [], piece))
    const best = Math.max(...sums)
    const total = best + Math.log(sums.reduce((sum, value) => sum + Math.exp(value - best), 0))
    return { kinds: sums.map(value => value - total), marked: (square.marked + (b[i]?.marked ?? square.marked)) / 2 }
  })
}

/** Can the game have got from one position to the other? Pieces only disappear, and new ones come from pawns. */
export function isReachable(from: Placement, to: Placement): boolean {
  const count = (placement: Placement, piece: string): number => placement.split(piece).length - 1
  return ['PNBRQ', 'pnbrq'].every(([pawn = '', ...others]) => {
    const pawnsGone = count(from, pawn) - count(to, pawn)
    const promoted = others.reduce((sum, piece) => sum + Math.max(0, count(to, piece) - count(from, piece)), 0)
    return pawnsGone >= promoted
  })
}

/** The position the photo shows by itself, without knowing the game. undefined if one square is not clear. */
export function clearPlacement(reading: Reading, sure = CHESS_SURE): Placement | undefined {
  const pieces = reading.map(({ kinds }) => {
    const best = Math.max(...kinds)
    return Math.exp(best) >= sure ? KINDS[kinds.indexOf(best)] : undefined
  })
  return pieces.every(piece => piece !== undefined) ? pieces.join('') : undefined
}

export function unclearSquares(reading: Reading): number {
  return reading.filter(({ kinds }) => Math.exp(Math.max(...kinds)) < CHESS_SURE).length
}

/** Could this piece have come from there? Only the way it moves counts, not what stands between. */
function couldMove(piece: string, from: number, to: number): boolean {
  const across = Math.abs(from % BOARD_SIDE - to % BOARD_SIDE)
  const down = Math.floor(to / BOARD_SIDE) - Math.floor(from / BOARD_SIDE)
  const steps = Math.abs(down)
  const straight = across === 0 || steps === 0
  const slanted = across === steps
  const ways: Readonly<Record<string, boolean>> = {
    p: (piece === 'P' ? down < 0 : down > 0) && ((steps === 1 && across <= 1) || (steps === 2 && across === 0)),
    n: (across === 1 && steps === 2) || (across === 2 && steps === 1),
    b: slanted, r: straight, q: straight || slanted,
    k: Math.max(across, steps) === 1 || (across === 2 && steps === 0), // castling
  }
  return ways[piece.toLowerCase()] ?? false
}

/**
 * The yellow squares show the last move: one is empty, on the other stands the piece that moved – so it is the other side's turn.
 * A piece the user has just clicked is yellow as well. undefined if that leaves both sides possible, or nothing is marked.
 */
export function turnFromMarks(reading: Reading, placement: Placement): Side | undefined {
  const marked = reading.flatMap(({ marked: chance }, i) => chance >= CHESS_MARKED ? [i] : [])
  const from = marked.filter(i => placement[i] === EMPTY)
  const movers = marked
    .map(i => ({ i, piece: placement[i] ?? EMPTY }))
    .filter(({ i, piece }) => piece !== EMPTY && from.some(start => couldMove(piece, start, i)))
    .map(({ piece }) => piece === piece.toUpperCase() ? 'w' : 'b')
  const sides = new Set(movers)
  if (sides.size !== 1) return undefined
  return sides.has('w') ? 'b' : 'w'
}
