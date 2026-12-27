/**
 * Thinks while the opponent thinks: works out the user's answer to every possible reply in advance,
 * so nothing has to be calculated once the opponent has moved.
 */

import { Chess } from 'chess.js'
import { CHESS_MOVE_TIME_MS, CHESS_PONDER_TIME_MS } from './constants.ts'
import { evaluate } from './engine.ts'

const state = { fen: '', run: 0, answers: new Map<string, string>() }

export function stopPondering(): void {
  state.run++
  state.fen = ''
}

/** Prepares answers to all replies in `fen` (the opponent moves), the most likely reply first. */
export async function ponder(fen: string): Promise<void> {
  if (state.fen === fen) return
  stopPondering()
  state.fen = fen
  state.answers.clear()
  const { run } = state
  const replies = new Chess(fen).moves({ verbose: true })
  try {
    const likely = (await evaluate(fen, CHESS_PONDER_TIME_MS)).best
    const ordered = [...replies].sort((a, b) => Number(b.lan === likely) - Number(a.lan === likely))
    await ordered.reduce(async (previous, reply) => {
      await previous
      if (state.run !== run) return
      const { best } = await evaluate(reply.after, CHESS_PONDER_TIME_MS)
      if (state.run === run && best) state.answers.set(reply.after, best)
    }, Promise.resolve())
  } catch {
    // The engine was stopped (end of the game) – the next question starts it again
  }
}

/** Best move for the user: prepared if possible, otherwise calculated now. */
export async function bestMove(fen: string): Promise<string> {
  const prepared = state.answers.get(fen)
  stopPondering()
  return prepared ?? (await evaluate(fen, CHESS_MOVE_TIME_MS)).best
}
