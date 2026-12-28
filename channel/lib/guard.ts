/**
 * Voice safety gate – the decision behind the PreToolUse hook (`guard.ts`).
 *
 * Active only when Claude Code was started by `start-glasses` (RAYBANCLAUDE_VOICE=1):
 *  - file edits outside the allowed project folders are refused,
 *  - shell commands started outside the allowed folders, or changing to another one, are refused,
 *  - shell commands that delete, overwrite, discard work, push/publish, install, send, touch
 *    keys or hand code to another program are refused
 *    until the user has heard the action read back and said "confirm" (`confirm_action`
 *    tool → one-time grant for exactly that command, see grants.ts).
 *
 * The command patterns are best effort. They are a second line behind the instructions
 * Claude gets (server.ts) – not a sandbox.
 */

import { homedir } from 'os'
import { resolve } from 'path'
import { isAllowedPath } from './config.ts'
import {
  GIT_BASH_DRIVE, PATH_VARIABLE, SHELL_DELETES, SHELL_DISCARDS, SHELL_GOES_TO, SHELL_INSTALLS, SHELL_OVERWRITES, SHELL_PUBLISHES, SHELL_RUNS_CODE,
  SHELL_SECRETS, SHELL_SENDS,
} from './patterns.ts'

export const VOICE_ENV = 'RAYBANCLAUDE_VOICE'
export const VOICE_ON = '1'

export interface HookInput {
  readonly tool_name?: unknown
  readonly tool_input?: unknown
  readonly cwd?: unknown
}

export interface Decision {
  readonly permissionDecision: 'deny' | 'allow'
  readonly permissionDecisionReason: string
}

/** Looks up and uses up the one-time grant for a command (grants.ts). */
export type ConsumeGrant = (command: string) => boolean

const FILE_TOOLS = new Set(['Edit', 'Write', 'MultiEdit', 'NotebookEdit'])
const SHELL_TOOLS = new Set(['Bash', 'PowerShell'])

const RISKS: readonly { readonly pattern: RegExp; readonly what: string }[] = [
  { pattern: SHELL_DELETES, what: 'deletes files or data' },
  { pattern: SHELL_OVERWRITES, what: 'overwrites or moves files' },
  { pattern: SHELL_DISCARDS, what: 'throws away work in git' },
  { pattern: SHELL_PUBLISHES, what: 'pushes or publishes' },
  { pattern: SHELL_INSTALLS, what: 'installs software' },
  { pattern: SHELL_SENDS, what: 'sends data to another machine' },
  { pattern: SHELL_SECRETS, what: 'touches keys or passwords' },
  { pattern: SHELL_RUNS_CODE, what: 'runs code that cannot be checked beforehand' },
]

function text(raw: unknown): string {
  return typeof raw === 'string' ? raw : ''
}

function decideFile(input: Record<string, unknown>, folders: readonly string[]): Decision | null {
  const path = text(input.file_path) || text(input.notebook_path)
  if (path && isAllowedPath(path, folders)) return null
  return {
    permissionDecision: 'deny',
    permissionDecisionReason: `Voice mode: ${path || 'this file'} is outside the allowed project folders (glasses.config.json). Tell the user; do not try another way.`,
  }
}

/** Where a `cd` leads, undefined if only the shell knows (variables) */
function folderAfter(from: string, raw: string): string | undefined {
  const target = raw.replaceAll('"', '').replaceAll("'", '')
  if (target === '-') return from
  if (PATH_VARIABLE.test(target)) return undefined
  const local = process.platform === 'win32' ? target.replace(GIT_BASH_DRIVE, '$1:/') : target
  return local.startsWith('~') ? resolve(homedir(), `.${local.slice(1)}`) : resolve(from, local)
}

/** The first folder outside the allowed ones a command changes to */
function strayFolder(command: string, cwd: string, folders: readonly string[]): string | undefined {
  return [...command.matchAll(SHELL_GOES_TO)].reduce<{ readonly at: string; readonly stray?: string }>((state, [, , target = '']) => {
    if (state.stray) return state
    const next = folderAfter(state.at, target)
    return next && isAllowedPath(next, folders) ? { at: next } : { at: state.at, stray: target }
  }, { at: cwd }).stray
}

function decideShell(input: Record<string, unknown>, cwd: string, folders: readonly string[], consume: ConsumeGrant): Decision | null {
  if (!cwd || !isAllowedPath(cwd, folders)) {
    return {
      permissionDecision: 'deny',
      permissionDecisionReason: `Voice mode: commands may only run inside the allowed project folders (glasses.config.json), not in ${cwd || 'an unknown folder'}.`,
    }
  }
  const command = text(input.command)
  const stray = strayFolder(command, cwd, folders)
  if (stray) {
    return {
      permissionDecision: 'deny',
      permissionDecisionReason: `Voice mode: this command goes to ${stray}, which is not one of the allowed project folders (glasses.config.json). `
        + 'If it is one of them, write its full path without variables. Otherwise tell the user; do not try another way.',
    }
  }
  const risk = RISKS.find(r => r.pattern.test(command))
  if (!risk) return null
  if (consume(command)) return { permissionDecision: 'allow', permissionDecisionReason: 'The user heard this action read back and said "confirm".' }
  return {
    permissionDecision: 'deny',
    permissionDecisionReason: `Voice safety gate: this command ${risk.what}. Read it back first: call confirm_action with a one-sentence description and "command" set to exactly this command. Only if the result is CONFIRMED, run the identical command again.`,
  }
}

/** null = no opinion (Claude Code's normal permission rules apply). */
export function decide(hook: HookInput, folders: readonly string[], voice: string | undefined, consume: ConsumeGrant): Decision | null {
  if (voice !== VOICE_ON) return null
  const tool = text(hook.tool_name)
  const input = (hook.tool_input && typeof hook.tool_input === 'object' ? hook.tool_input : {}) as Record<string, unknown> // checked: object
  if (FILE_TOOLS.has(tool)) return decideFile(input, folders)
  if (SHELL_TOOLS.has(tool)) return decideShell(input, text(hook.cwd), folders, consume)
  return null
}
