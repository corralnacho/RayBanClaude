/** Draws a "photo" of a chessboard on a screen: tilted, in perspective, on a dark background. */

import jpeg from 'jpeg-js'
import { viewRows } from '../lib/chess.ts'
import type { Side } from '../lib/chess.ts'

const WIDTH = 960
const HEIGHT = 1280
const SIDE = 8
const COLOURS = {
  room: [38, 33, 30], green: [105, 172, 118], light: [240, 242, 241], yellow: [245, 243, 170],
  black: [78, 76, 74], white: [251, 251, 251], outline: [208, 208, 208],
} as const
type Colour = readonly [number, number, number]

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
    const distance = Math.hypot(u - column - 0.5, v - row - 0.55)
    if (piece !== '.' && distance < 0.3) {
      if (piece === piece.toLowerCase()) return COLOURS.black
      return distance > 0.24 || Math.abs(distance - 0.12) < 0.02 ? COLOURS.outline : COLOURS.white
    }
    if (marked.includes(row * SIDE + column)) return COLOURS.yellow
    return (row + column) % 2 ? COLOURS.green : COLOURS.light
  }
  const data = Buffer.alloc(WIDTH * HEIGHT * 4, 255)
  Array.from({ length: WIDTH * HEIGHT }, (_, i) => data.set(colourOf(i % WIDTH, Math.floor(i / WIDTH)), i * 4))
  return jpeg.encode({ data, width: WIDTH, height: HEIGHT }, 70).data
}

/** What the reader should report: colours only */
export function colours(fen: string, bottom: Side): string {
  return viewRows(fen, bottom).join('').replace(/[KQRBNP]/g, 'w').replace(/[kqrbnp]/g, 'b')
}
