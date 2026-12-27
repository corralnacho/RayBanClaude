/** Cuts the 64 squares of a board out of a photo, straightened and all of the same size. */

import { CHANNELS } from './picture.ts'
import type { Picture } from './picture.ts'
import type { Board } from './board-finder.ts'

export const CROP_SIDE = 32
export const COLOURS = 3
export const CROP_VALUES = CROP_SIDE * CROP_SIDE * COLOURS
const BOARD_SIDE = 8
const SQUARES = BOARD_SIDE * BOARD_SIDE
/** A little of the neighbouring squares is in view, so nothing is cut off if the board is a pixel beside */
const CROP_SPAN = 1.12

/** Square by square (top left first), row by row, red green blue. */
export function cropSquares({ data, width, height }: Picture, board: Board): Uint8Array {
  const crops = new Uint8Array(SQUARES * CROP_VALUES)
  const pixels = CROP_SIDE * CROP_SIDE
  const offsets = Array.from({ length: CROP_SIDE }, (_, i) => 0.5 + ((i + 0.5) / CROP_SIDE - 0.5) * CROP_SPAN)
  new Uint8Array(SQUARES * pixels).forEach((_, i) => {
    const square = Math.floor(i / pixels)
    const pixel = i % pixels
    const place = board(square % BOARD_SIDE + (offsets[pixel % CROP_SIDE] ?? 0), Math.floor(square / BOARD_SIDE) + (offsets[Math.floor(pixel / CROP_SIDE)] ?? 0))
    const x = Math.max(0, Math.min(width - 2, place.x))
    const y = Math.max(0, Math.min(height - 2, place.y))
    const [column, row] = [Math.floor(x), Math.floor(y)]
    const [right, down] = [x - column, y - row]
    const at = (row * width + column) * CHANNELS
    const below = at + width * CHANNELS
    const mixed = (colour: number): number =>
      ((data[at + colour] ?? 0) * (1 - right) + (data[at + CHANNELS + colour] ?? 0) * right) * (1 - down)
      + ((data[below + colour] ?? 0) * (1 - right) + (data[below + CHANNELS + colour] ?? 0) * right) * down
    const to = i * COLOURS
    crops[to] = mixed(0)
    crops[to + 1] = mixed(1)
    crops[to + 2] = mixed(2)
  })
  return crops
}
