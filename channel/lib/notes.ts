/**
 * School notes: what Claude read from a board or a sheet, as text files sorted by subject.
 * Written only when the user asks for it ("guardá esto").
 */

import { appendFileSync, existsSync, mkdirSync } from 'fs'
import { join } from 'path'
import { ISO_DATE_CHARS, MAX_NOTE_NAME_CHARS, MS_PER_MINUTE, NOTES_FOLDER } from './constants.ts'
import { NOTE_NAME_DISALLOWED } from './patterns.ts'

const DEFAULT_SUBJECT = 'General'
const DEFAULT_TITLE = 'Apuntes'

function safeName(raw: string, fallback: string): string {
  return raw.replace(NOTE_NAME_DISALLOWED, '').trim().slice(0, MAX_NOTE_NAME_CHARS).trim() || fallback
}

/** Local date as YYYY-MM-DD */
function localDate(now: Date): string {
  return new Date(now.getTime() - now.getTimezoneOffset() * MS_PER_MINUTE).toISOString().slice(0, ISO_DATE_CHARS)
}

export interface Note { readonly subject: string; readonly title: string; readonly text: string }

/** Saves a note; a second one with the same subject, title and day is added to the same file. */
export function saveNote(saveFolder: string, note: Note, now: Date = new Date()): string {
  const folder = join(saveFolder, NOTES_FOLDER, safeName(note.subject, DEFAULT_SUBJECT))
  mkdirSync(folder, { recursive: true })
  const title = safeName(note.title, DEFAULT_TITLE)
  const path = join(folder, `${localDate(now)} ${title}.md`)
  appendFileSync(path, existsSync(path) ? `\n---\n\n${note.text}\n` : `# ${title}\n\n${note.text}\n`)
  return path
}
