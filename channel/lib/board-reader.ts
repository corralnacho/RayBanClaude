/**
 * Reads a chessboard on a screen (green and white squares, as on Chess.com) from a photo – on this PC,
 * in a fraction of a second and without Claude. It reports only what stands where by colour: "w", "b",
 * "." for empty and "?" where it is not sure. Which move that was follows from the rules (chess.ts).
 *
 * How: the green squares touch only at their corners, so each is an area of its own. Neighbouring areas
 * form a grid; from their centres follows the perspective, and with it the place of all 64 squares.
 */

import jpeg from 'jpeg-js'

interface Point { readonly x: number; readonly y: number }
interface Area extends Point { readonly size: number }
/** An area with its place in the grid (column, row – counted from any green square) */
interface Node extends Point { readonly column: number; readonly row: number; readonly size: number }
interface Picture { readonly data: Uint8Array; readonly width: number; readonly height: number }
/** Eight numbers that map grid places to picture points, including perspective */
type Perspective = readonly number[]
type Colour = readonly [number, number, number]

const SIDE = 8
const CHANNELS = 4
const MAX_MEMORY_MB = 512

// What counts as a green area
const MIN_GREEN = 50
const GREEN_OVER_RED = 1.12
const GREEN_OVER_BLUE = 1.03
const MIN_AREA_SIDE = 8
const MAX_AREA_SHARE = 1 / 6
const SQUARE_SHAPE = { min: 0.6, max: 1.6 } as const
const MIN_FILLED = 0.25

// The grid
const DIAGONALS = [[1, 1], [1, -1], [-1, 1], [-1, -1]] as const
const NEIGHBOUR_TOLERANCE = 0.4
const MIN_NODES = 10
const ENOUGH_NODES = 28
const REFINE_TOLERANCES = [0.2, 0.12, 0.08] as const
const REFINE_SIZE = { min: 0.75, max: 1.2 } as const
const UNKNOWNS = 8
const FIT_SCALE = 1 / 100
const NEARLY_ZERO = 1e-9

// Does the grid lie on a board? Four points near the corners of every square, where no piece stands
const CORNER_POINTS = [[-0.36, -0.36], [0.36, -0.36], [-0.36, 0.36], [0.36, 0.36]] as const
const MIN_CORNER_HITS = 218
const CORNER_GREEN = 1.1
const MIN_LIGHT = 70

// What stands on a square: brightness compared with the empty corners of the same square
const SAMPLES = 24
const CORNER_BAND = { min: 0.05, max: 0.2 } as const
const PIECE_COLUMNS = { min: 0.22, max: 0.78 } as const
const PIECE_ROWS = { min: 0.15, max: 0.88 } as const
const LUMA = [0.3, 0.59, 0.11] as const
const DARK = 0.8
const DIM = 0.93
const BRIGHT = 1.1
/** Squares are sorted by unrest: at least 32 are always empty, so this one shows the noise of the photo */
const NOISE_RANK = 20
const MAX_NOISE = 0.03
const EMPTY_UNREST = { floor: 0.014, noise: 2 } as const
const PIECE_UNREST = { floor: 0.02, noise: 3 } as const
const ON_GREEN = { whiteBright: 0.06, whiteDark: 0.1, blackBright: 0.05, blackDim: 0.3 } as const
const ON_LIGHT = { blackDark: 0.32, whiteDark: 0.2 } as const

// ── Picture ──────────────────────────────────────────────────────────────────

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

function decode(bytes: Uint8Array): Picture | undefined {
  try {
    const { data, width, height } = jpeg.decode(bytes, { useTArray: true, maxMemoryUsageInMB: MAX_MEMORY_MB })
    return upright({ data, width, height }, exifOrientation(bytes))
  } catch {
    return undefined // not a JPEG or damaged: Claude gets the picture instead
  }
}

// ── Green areas ──────────────────────────────────────────────────────────────

function greenPixels({ data, width, height }: Picture): Uint8Array {
  const green = new Uint8Array(width * height).map((_, i) => {
    const g = data[i * CHANNELS + 1] ?? 0
    return g > MIN_GREEN && g > (data[i * CHANNELS] ?? 0) * GREEN_OVER_RED && g > (data[i * CHANNELS + 2] ?? 0) * GREEN_OVER_BLUE ? 1 : 0
  })
  // One pixel narrower, so squares that touch at a corner come apart
  return green.map((on, i) => on && green[i - 1] && green[i + 1] && green[i - width] && green[i + width] ? 1 : 0)
}

function greenAreas(picture: Picture): Area[] {
  const { width } = picture
  const green = greenPixels(picture)
  const parent = new Int32Array(green.length).map((_, i) => i)
  const root = (i: number): number => {
    const up = parent[i] ?? i
    if (up === i) return i
    // Halving the way keeps the recursion short
    parent[i] = parent[up] ?? up
    return root(parent[i] ?? up)
  }
  const join = (a: number, b: number): void => {
    const [ra, rb] = [root(a), root(b)]
    if (ra !== rb) parent[Math.max(ra, rb)] = Math.min(ra, rb)
  }
  green.forEach((on, i) => {
    if (!on) return
    if (green[i - 1]) join(i, i - 1)
    if (green[i - width]) join(i, i - width)
  })
  const boxes = new Map<number, { left: number; right: number; top: number; bottom: number; pixels: number }>()
  green.forEach((on, i) => {
    if (!on) return
    const x = i % width
    const y = Math.floor(i / width)
    const key = root(i)
    const box = boxes.get(key)
    if (!box) return void boxes.set(key, { left: x, right: x, top: y, bottom: y, pixels: 1 })
    box.left = Math.min(box.left, x)
    box.right = Math.max(box.right, x)
    box.bottom = y
    box.pixels++
  })
  return [...boxes.values()].flatMap(({ left, right, top, bottom, pixels }) => {
    // The pixel taken off on both sides is added again
    const w = right - left + 1 + 2
    const h = bottom - top + 1 + 2
    const isSquare = Math.min(w, h) >= MIN_AREA_SIDE && Math.max(w, h) <= width * MAX_AREA_SHARE
      && w / h > SQUARE_SHAPE.min && w / h < SQUARE_SHAPE.max && pixels / (w * h) > MIN_FILLED
    return isSquare ? [{ x: (left + right) / 2, y: (top + bottom) / 2, size: Math.sqrt(w * h) }] : []
  })
}

// ── Grid and perspective ─────────────────────────────────────────────────────

function nearest(areas: readonly Area[], x: number, y: number, reach: number, fits: (area: Area) => boolean): Area | undefined {
  return areas.reduce<{ area?: Area; distance: number }>((best, area) => {
    const distance = Math.hypot(area.x - x, area.y - y)
    return distance < best.distance && fits(area) ? { area, distance } : best
  }, { distance: reach }).area
}

/** Spreads from one area to its diagonal neighbours, their neighbours and so on. */
function growGrid(areas: readonly Area[], seed: Area): Node[] {
  const used = new Set<Area>([seed])
  const nodes = new Map<string, Node>([['0,0', { ...seed, column: 0, row: 0 }]])
  // forEach also visits entries that are added on the way
  nodes.forEach(node => DIAGONALS.forEach(([dc, dr]) => {
    const key = `${node.column + dc},${node.row + dr}`
    if (nodes.has(key)) return
    const next = nearest(areas, node.x + dc * node.size, node.y + dr * node.size, NEIGHBOUR_TOLERANCE * node.size, area =>
      !used.has(area) && area.size / node.size > SQUARE_SHAPE.min && area.size / node.size < SQUARE_SHAPE.max)
    if (!next) return
    used.add(next)
    nodes.set(key, { ...next, column: node.column + dc, row: node.row + dr })
  }))
  return [...nodes.values()]
}

function largestGrid(areas: readonly Area[]): Node[] {
  return areas.reduce<Node[]>((best, seed) => {
    if (best.length >= ENOUGH_NODES) return best
    const grid = growGrid(areas, seed)
    return grid.length > best.length ? grid : best
  }, [])
}

function locate(p: Perspective, column: number, row: number): Point {
  const [a = 0, b = 0, c = 0, d = 0, e = 0, f = 0, g = 0, h = 0] = p
  const depth = g * column + h * row + 1
  return { x: (a * column + b * row + c) / depth, y: (d * column + e * row + f) / depth }
}

/** Least squares over all nodes, solved by elimination. */
function fitPerspective(nodes: readonly Node[]): Perspective {
  const m = Array.from({ length: UNKNOWNS }, () => new Array<number>(UNKNOWNS + 1).fill(0))
  const equations = nodes.flatMap(({ column: c, row: r, ...point }) => {
    const [x, y] = [point.x * FIT_SCALE, point.y * FIT_SCALE]
    return [[c, r, 1, 0, 0, 0, -c * x, -r * x, x], [0, 0, 0, c, r, 1, -c * y, -r * y, y]]
  })
  equations.forEach(eq => m.forEach((line, i) => line.forEach((value, j) => { line[j] = value + (eq[i] ?? 0) * (eq[j] ?? 0) })))
  m.forEach((_, i) => {
    const pivot = m.reduce((best, line, k) => k > i && Math.abs(line[i] ?? 0) > Math.abs(m[best]?.[i] ?? 0) ? k : best, i)
    const chosen = m[pivot] ?? []
    m[pivot] = m[i] ?? []
    const divisor = chosen[i] || NEARLY_ZERO
    const line = chosen.map(value => value / divisor)
    m[i] = line
    m.forEach((otherLine, k) => {
      if (k === i) return
      const factor = otherLine[i] ?? 0
      m[k] = otherLine.map((value, j) => value - factor * (line[j] ?? 0))
    })
  })
  // The last two belong to the depth and carry no length
  return m.map((line, i) => (line[UNKNOWNS] ?? 0) / (i < UNKNOWNS - 2 ? FIT_SCALE : 1))
}

function range(from: number, to: number): number[] {
  return Array.from({ length: Math.max(0, to - from + 1) }, (_, i) => from + i)
}

function span(values: readonly number[]): { readonly min: number; readonly max: number } {
  return { min: Math.min(...values), max: Math.max(...values) }
}

/** Matches all areas against the grid again, more strictly every time – drops strays and finds missed squares. */
function refine(areas: readonly Area[], grid: readonly Node[]): { readonly perspective: Perspective; readonly nodes: readonly Node[] } {
  const columns = span(grid.map(n => n.column))
  const rows = span(grid.map(n => n.row))
  const places = range(columns.max - SIDE + 1, columns.min + SIDE - 1).flatMap(column =>
    range(rows.max - SIDE + 1, rows.min + SIDE - 1).filter(row => (column + row) % 2 === 0).map(row => ({ column, row })))
  return REFINE_TOLERANCES.reduce<{ perspective: Perspective; nodes: readonly Node[] }>((state, tolerance) => {
    const nodes = places.flatMap(({ column, row }) => {
      const { x, y } = locate(state.perspective, column, row)
      const beside = locate(state.perspective, column + 1, row)
      const size = Math.hypot(beside.x - x, beside.y - y)
      const area = nearest(areas, x, y, tolerance * size, a => a.size / size > REFINE_SIZE.min && a.size / size < REFINE_SIZE.max)
      return area ? [{ ...area, column, row }] : []
    })
    return nodes.length >= MIN_NODES ? { perspective: fitPerspective(nodes), nodes } : state
  }, { perspective: fitPerspective(grid), nodes: grid })
}

// ── Squares ──────────────────────────────────────────────────────────────────

function colourAt({ data, width, height }: Picture, { x, y }: Point): Colour {
  const [column, row] = [Math.floor(x), Math.floor(y)]
  if (!(column >= 0 && row >= 0 && column < width && row < height)) return [0, 0, 0]
  const i = (row * width + column) * CHANNELS
  return [data[i] ?? 0, data[i + 1] ?? 0, data[i + 2] ?? 0]
}

function isGreen([r, g, b]: Colour): boolean {
  return g > MIN_GREEN && g > r * CORNER_GREEN && g >= b
}

/** The upper left square of a board is light from both sides, so column + row is odd on green squares. */
function isGreenSquare(index: number): boolean {
  return (Math.floor(index / SIDE) + index) % 2 === 1
}

const SQUARES = range(0, SIDE * SIDE - 1)

function cornerHits(picture: Picture, p: Perspective, left: number, top: number): number {
  return SQUARES.reduce((sum, i) => sum + CORNER_POINTS.filter(([dx, dy]) => {
    const colour = colourAt(picture, locate(p, left + i % SIDE + dx, top + Math.floor(i / SIDE) + dy))
    return isGreenSquare(i) ? isGreen(colour) : !isGreen(colour) && Math.min(colour[0], colour[1]) > MIN_LIGHT
  }).length, 0)
}

/** Which 8 × 8 places of the grid are the board? Green squares at the edge may be missing (last move in yellow). */
function findOrigin(picture: Picture, p: Perspective, nodes: readonly Node[]): { readonly left: number; readonly top: number } | undefined {
  const columns = span(nodes.map(n => n.column))
  const rows = span(nodes.map(n => n.row))
  const best = range(columns.max - SIDE + 1, columns.min)
    .flatMap(left => range(rows.max - SIDE + 1, rows.min).map(top => ({ left, top })))
    .filter(({ left, top }) => (left + top) % 2 !== 0)
    .map(origin => ({ ...origin, hits: cornerHits(picture, p, origin.left, origin.top) }))
    .sort((a, b) => b.hits - a.hits)[0]
  return best && best.hits >= MIN_CORNER_HITS ? best : undefined
}

interface Look { readonly unrest: number; readonly dark: number; readonly dim: number; readonly bright: number }

const SAMPLE_POINTS = range(0, SAMPLES * SAMPLES - 1).map(i => ({ u: (i % SAMPLES + 0.5) / SAMPLES, v: (Math.floor(i / SAMPLES) + 0.5) / SAMPLES }))
const isInCorner = (t: number): boolean => Math.min(t, 1 - t) > CORNER_BAND.min && Math.min(t, 1 - t) < CORNER_BAND.max
const CORNER_SAMPLES = SAMPLE_POINTS.filter(({ u, v }) => isInCorner(u) && isInCorner(v))
const PIECE_SAMPLES = SAMPLE_POINTS.filter(({ u, v }) => u > PIECE_COLUMNS.min && u < PIECE_COLUMNS.max && v > PIECE_ROWS.min && v < PIECE_ROWS.max)

function lookAt(picture: Picture, p: Perspective, column: number, row: number): Look {
  const brightness = ({ u, v }: { u: number; v: number }): number => {
    const [r, g, b] = colourAt(picture, locate(p, column + u - 0.5, row + v - 0.5))
    return r * LUMA[0] + g * LUMA[1] + b * LUMA[2]
  }
  const corners = CORNER_SAMPLES.map(brightness).sort((a, b) => a - b)
  const empty = corners[Math.floor(corners.length / 2)] || 1
  const values = PIECE_SAMPLES.map(sample => brightness(sample) / empty)
  const share = (test: (value: number) => boolean): number => values.filter(test).length / values.length
  const mean = values.reduce((sum, value) => sum + value, 0) / values.length
  return {
    unrest: Math.sqrt(values.reduce((sum, value) => sum + (value - mean) ** 2, 0) / values.length),
    dark: share(value => value < DARK),
    dim: share(value => value < DIM),
    bright: share(value => value > BRIGHT),
  }
}

function judge(look: Look, noise: number, onGreen: boolean): string {
  if (look.unrest < Math.max(EMPTY_UNREST.floor, EMPTY_UNREST.noise * noise)) return '.'
  if (look.unrest < Math.max(PIECE_UNREST.floor, PIECE_UNREST.noise * noise)) return '?'
  if (!onGreen) {
    if (look.dark > ON_LIGHT.blackDark) return 'b'
    return look.dark < ON_LIGHT.whiteDark ? 'w' : '?'
  }
  if (look.bright > ON_GREEN.whiteBright && look.dark < ON_GREEN.whiteDark) return 'w'
  return look.bright < ON_GREEN.blackBright && look.dim > ON_GREEN.blackDim ? 'b' : '?'
}

/**
 * 64 characters as seen in the picture (top row first): "w", "b", "." or "?".
 * undefined = no such board in the photo, or the photo is too poor.
 */
export function readBoardPhoto(bytes: Uint8Array): string | undefined {
  const picture = decode(bytes)
  if (!picture) return undefined
  const areas = greenAreas(picture)
  const grid = largestGrid(areas)
  if (grid.length < MIN_NODES) return undefined
  const { perspective, nodes } = refine(areas, grid)
  const origin = findOrigin(picture, perspective, nodes)
  if (!origin) return undefined
  const looks = SQUARES.map(i => lookAt(picture, perspective, origin.left + i % SIDE, origin.top + Math.floor(i / SIDE)))
  const noise = looks.map(look => look.unrest).sort((a, b) => a - b)[NOISE_RANK] ?? 1
  if (noise > MAX_NOISE) return undefined
  return looks.map((look, i) => judge(look, noise, isGreenSquare(i))).join('')
}
