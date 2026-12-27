/**
 * Draws a "photo" of a chessboard on a screen: tilted, in perspective, on a dark background.
 * The pieces are Colin M. L. Burnett's (test/pieces.bin: grey and opacity, 48 × 48 each; GPLv3, as shipped with python-chess).
 */

import { readFileSync } from 'fs'
import { join } from 'path'
import jpeg from 'jpeg-js'
import { viewRows } from '../lib/chess.ts'
import type { Side } from '../lib/chess.ts'

const WIDTH = 960
const HEIGHT = 1280
const SIDE = 8
const COLOURS = {
  room: [38, 33, 30], green: [105, 172, 118], light: [240, 242, 241], yellow: [245, 243, 170],
} as const
type Colour = readonly [number, number, number]
const PIECES = readFileSync(join(import.meta.dir, 'pieces.bin'))
const PIECE_ORDER = 'PNBRQKpnbrqk'
const PIECE_SIDE = 48

export interface PhotoOptions {
  /** Squares in the picture (0 = top left) shown in yellow like the last move */
  readonly marked?: readonly number[]
  readonly tilt?: number
  readonly squareSize?: number
}

export function boardPhoto(fen: string, bottom: Side, { marked = [], tilt = 0.06, squareSize = 40 }: PhotoOptions = {}): Uint8Array {
  const rows = viewRows(fen, bottom)
  const colourOf = (x: number, y: number): Colour => {
    // Picture → board, with a little rotation and perspective
    const [dx, dy] = [x - WIDTH / 2, y - HEIGHT / 2]
    const depth = 1 + dy * 0.0003
    const u = (dx * Math.cos(tilt) + dy * Math.sin(tilt)) / depth / squareSize + SIDE / 2
    const v = (dy * Math.cos(tilt) - dx * Math.sin(tilt)) / depth / squareSize + SIDE / 2
    if (u < 0 || v < 0 || u >= SIDE || v >= SIDE) return COLOURS.room
    const [column, row] = [Math.floor(u), Math.floor(v)]
    const piece = rows[row]?.[column] ?? '.'
    const square: Colour = marked.includes(row * SIDE + column) ? COLOURS.yellow : (row + column) % 2 ? COLOURS.green : COLOURS.light
    if (piece === '.') return square
    const pixel = Math.floor((v - row) * PIECE_SIDE) * PIECE_SIDE + Math.floor((u - column) * PIECE_SIDE)
    const at = (PIECE_ORDER.indexOf(piece) * PIECE_SIDE * PIECE_SIDE + pixel) * 2
    const opacity = (PIECES[at + 1] ?? 0) / 255
    return square.map(value => value * (1 - opacity) + (PIECES[at] ?? 0) * opacity) as unknown as Colour
  }
  const data = Buffer.alloc(WIDTH * HEIGHT * 4, 255)
  Array.from({ length: WIDTH * HEIGHT }, (_, i) => data.set(colourOf(i % WIDTH, Math.floor(i / WIDTH)), i * 4))
  return jpeg.encode({ data, width: WIDTH, height: HEIGHT }, 70).data
}
