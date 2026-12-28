/**
 * Stockfish as a separate process (channel/engine), spoken to over UCI. Free and local:
 * no position ever leaves this PC. One search runs at a time, the others wait in line.
 */

import { join } from 'path'
import type { Subprocess } from 'bun'
import { ENGINE_START_TIMEOUT_MS, ENGINE_TIMEOUT_MARGIN_MS, MATE_CENTIPAWNS } from './constants.ts'
import { ENGINE_BEST_MOVE, ENGINE_SCORE } from './patterns.ts'

const ENGINE_FILE = join(import.meta.dir, '..', 'engine', 'stockfish-19-lite-single.js')

export interface Evaluation {
  /** Best move in UCI form ("g1f3"), empty if the game is over */
  readonly best: string
  /** Score in centipawns from the point of view of the side to move */
  readonly score: number
}

interface Engine {
  readonly proc: Subprocess<'pipe', 'pipe', 'ignore'>
  buffer: string
  onLine: (line: string) => void
  /** Ends the running search when the engine is stopped or gone */
  onStop: (reason: Error) => void
}

/** The engine ended or fell silent without being asked to – a new one can answer. */
class EngineLost extends Error {}

const shared = { engine: undefined as Engine | undefined, queue: Promise.resolve() as Promise<unknown> }

function say(engine: Engine, line: string): void {
  engine.proc.stdin.write(`${line}\n`)
  engine.proc.stdin.flush()
}

function endEngine(reason: Error): void {
  const { engine } = shared
  shared.engine = undefined
  engine?.proc.kill()
  engine?.onStop(reason)
}

export function stopEngine(): void {
  endEngine(new Error('The chess engine was stopped'))
}

/** For tests: the process ends without anybody having asked for it. */
export function crashEngine(): void {
  shared.engine?.proc.kill()
}

/** Resolves with the first line `pick` accepts; a silent engine is stopped, the next search starts a new one. */
function waitForLine<TValue>(engine: Engine, timeoutMs: number, pick: (line: string) => TValue | undefined): Promise<TValue> {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => endEngine(new EngineLost('The chess engine did not answer')), timeoutMs)
    engine.onStop = reason => {
      clearTimeout(timer)
      reject(reason)
    }
    engine.onLine = line => {
      const value = pick(line)
      if (value === undefined) return
      clearTimeout(timer)
      engine.onLine = () => undefined
      engine.onStop = () => undefined
      resolve(value)
    }
  })
}

async function runningEngine(): Promise<Engine> {
  if (shared.engine && shared.engine.proc.exitCode === null) return shared.engine
  const proc = Bun.spawn([process.execPath, ENGINE_FILE], { stdin: 'pipe', stdout: 'pipe', stderr: 'ignore', windowsHide: true })
  const engine: Engine = { proc, buffer: '', onLine: () => undefined, onStop: () => undefined }
  shared.engine = engine
  // It may also end by itself (crash, killed by the system): nobody has to wait for that
  void proc.exited.then(() => {
    if (shared.engine === engine) endEngine(new EngineLost('The chess engine ended unexpectedly'))
  })
  const decoder = new TextDecoder()
  void proc.stdout.pipeTo(new WritableStream({
    write(chunk) {
      const lines = (engine.buffer + decoder.decode(chunk, { stream: true })).split('\n')
      engine.buffer = lines.pop() ?? ''
      lines.forEach(line => engine.onLine(line.trim()))
    },
  })).catch(() => undefined)
  const ready = waitForLine(engine, ENGINE_START_TIMEOUT_MS, line => line === 'readyok' || undefined)
  say(engine, 'uci')
  say(engine, 'isready')
  await ready
  return engine
}

function parseScore(line: string): number | undefined {
  const [, kind, value] = ENGINE_SCORE.exec(line) ?? []
  if (!kind || value === undefined) return undefined
  const n = Number(value)
  if (kind === 'cp') return n
  // "mate 0" means the side to move is already mated
  return n > 0 ? MATE_CENTIPAWNS - n : -MATE_CENTIPAWNS - n
}

async function search(fen: string, moveTimeMs: number): Promise<Evaluation> {
  const engine = await runningEngine()
  const seen = { score: 0 }
  const done = waitForLine(engine, moveTimeMs + ENGINE_TIMEOUT_MARGIN_MS, line => {
    seen.score = parseScore(line) ?? seen.score
    return ENGINE_BEST_MOVE.exec(line)?.[1]
  })
  say(engine, `position fen ${fen}`)
  say(engine, `go movetime ${moveTimeMs}`)
  const best = await done
  return { best: best === '(none)' ? '' : best, score: seen.score }
}

/** Best move and score for a position. If the engine is lost on the way, a new one gets the same question once. */
export function evaluate(fen: string, moveTimeMs: number): Promise<Evaluation> {
  const result = shared.queue.then(() => search(fen, moveTimeMs)).catch((e: unknown) => {
    if (e instanceof EngineLost) return search(fen, moveTimeMs)
    throw e
  })
  shared.queue = result.catch(() => undefined)
  return result
}
