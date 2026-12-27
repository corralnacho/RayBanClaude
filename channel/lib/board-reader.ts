/**
 * Reads a chessboard on a screen (green and white squares, as on Chess.com) from a photo – on this PC, in a
 * fraction of a second and without Claude. The result is not one position but how likely every piece is on
 * every square: a blurred bishop that could be a pawn is settled later by the rules of the game (follow.ts).
 */

import { findBoard } from './board-finder.ts'
import { decode } from './picture.ts'
import { cropSquares } from './square-crops.ts'
import { judgeSquares } from './square-net.ts'
import type { SquareGuess } from './square-net.ts'

/** 64 squares as seen in the picture, top row first */
export type Reading = readonly SquareGuess[]

/** undefined = no such board in the photo (or a damaged one). */
export function readBoardPhoto(bytes: Uint8Array): Reading | undefined {
  const picture = decode(bytes)
  const board = picture && findBoard(picture)
  return picture && board && judgeSquares(cropSquares(picture, board))
}
