/** Switches keeping unreadable chess photos on (started by chess-photos.cmd). */

import { createPhotosFolder } from './lib/chess-photos.ts'
import { loadConfig } from './lib/config.ts'
import { CHESS_PHOTOS_MAX } from './lib/constants.ts'

const folder = createPhotosFolder(loadConfig().saveFolder)
console.log(`Listo. Las fotos de ajedrez que no se puedan leer se guardan aca (hasta ${CHESS_PHOTOS_MAX}):`)
console.log(`  ${folder}`)
console.log('No se suben a ningun lado. Para apagarlo y borrarlas, elimina esa carpeta.')
