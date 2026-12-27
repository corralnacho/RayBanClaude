/**
 * Keeps chess photos this PC could not read, so the reader can be improved with them. Only if the user switched
 * it on (chess-photos.cmd): the folder is the switch – as long as it exists, at most CHESS_PHOTOS_MAX photos are
 * kept in it. Deleting the folder switches it off and deletes them. Nothing leaves the PC.
 */

import { copyFileSync, existsSync, mkdirSync, readdirSync, rmSync } from 'fs'
import { join } from 'path'
import { CHESS_PHOTOS_FOLDER, CHESS_PHOTOS_MAX } from './constants.ts'
import { CHESS_PHOTO_NAME, FILE_STAMP_DISALLOWED } from './patterns.ts'

export function photosFolder(saveFolder: string): string {
  return join(saveFolder, CHESS_PHOTOS_FOLDER)
}

/** Switches it on. */
export function createPhotosFolder(saveFolder: string): string {
  const folder = photosFolder(saveFolder)
  mkdirSync(folder, { recursive: true })
  return folder
}

/** false = switched off. `why` becomes part of the name. */
export function keepUnread(saveFolder: string, photo: string, why: string, now: Date = new Date()): boolean {
  const folder = photosFolder(saveFolder)
  if (!existsSync(folder)) return false
  copyFileSync(photo, join(folder, `ajedrez-${now.toISOString()}-${why}`.replace(FILE_STAMP_DISALLOWED, '-') + '.jpg'))
  // Only files with our own kind of name are ever deleted
  readdirSync(folder).filter(name => CHESS_PHOTO_NAME.test(name)).sort().reverse().slice(CHESS_PHOTOS_MAX)
    .forEach(name => rmSync(join(folder, name), { force: true }))
  return true
}
