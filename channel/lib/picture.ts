/** A photo as pixels: decodes a JPEG and turns it upright. */

import jpeg from 'jpeg-js'

export interface Point { readonly x: number; readonly y: number }
export interface Picture { readonly data: Uint8Array; readonly width: number; readonly height: number }

/** Bytes per pixel (red, green, blue, unused) */
export const CHANNELS = 4
const MAX_MEMORY_MB = 512

const EXIF_MARK = 'Exif\0\0'
const EXIF_SEARCH_BYTES = 4096
const ORIENTATION_TAG = 0x0112
const TIFF = { firstDirectory: 4, entryBytes: 12, valueOffset: 8, littleEndian: 0x49 } as const
/** EXIF orientation → where the pixel (x, y) of the upright picture lies in the stored one */
const TURNS: Readonly<Record<number, (x: number, y: number, p: Picture) => number>> = {
  3: (x, y, p) => (p.height - 1 - y) * p.width + (p.width - 1 - x),
  6: (x, y, p) => (p.height - 1 - x) * p.width + y,
  8: (x, y, p) => x * p.width + (p.width - 1 - y),
}

function exifOrientation(bytes: Uint8Array): number {
  const start = Buffer.from(bytes.subarray(0, EXIF_SEARCH_BYTES)).indexOf(EXIF_MARK, 0, 'latin1')
  if (start < 0) return 1
  try {
    const tiff = new DataView(bytes.buffer, bytes.byteOffset + start + EXIF_MARK.length)
    const little = tiff.getUint8(0) === TIFF.littleEndian
    const directory = tiff.getUint32(TIFF.firstDirectory, little)
    const entries = Array.from({ length: tiff.getUint16(directory, little) }, (_, i) => directory + 2 + i * TIFF.entryBytes)
    const entry = entries.find(offset => tiff.getUint16(offset, little) === ORIENTATION_TAG)
    return entry === undefined ? 1 : tiff.getUint16(entry + TIFF.valueOffset, little)
  } catch {
    return 1
  }
}

/** Photos from the glasses may be stored lying on their side */
function upright(picture: Picture, orientation: number): Picture {
  const turn = TURNS[orientation]
  if (!turn) return picture
  const isSideways = turn !== TURNS[3]
  const width = isSideways ? picture.height : picture.width
  const height = isSideways ? picture.width : picture.height
  const from = new Uint32Array(picture.data.buffer, picture.data.byteOffset, picture.width * picture.height)
  const to = new Uint32Array(from.length).map((_, i) => from[turn(i % width, Math.floor(i / width), picture)] ?? 0)
  return { data: new Uint8Array(to.buffer), width, height }
}

export function decode(bytes: Uint8Array): Picture | undefined {
  try {
    const { data, width, height } = jpeg.decode(bytes, { useTArray: true, maxMemoryUsageInMB: MAX_MEMORY_MB })
    return upright({ data, width, height }, exifOrientation(bytes))
  } catch {
    return undefined // not a JPEG or damaged: Claude gets the picture instead
  }
}
