/**
 * Finds a green and white chessboard (as on Chess.com) in a photo: where exactly are its 64 squares?
 *
 * How: wherever four squares meet, light and dark alternate around the point. Such crossings survive blur,
 * dim light and reflections, and no piece covers them. Neighbouring crossings are twisted against each other
 * by 90 degrees, which tells them from keyboards and text. From the crossings follows the perspective.
 */

import { CHANNELS } from './picture.ts'
import type { Picture, Point } from './picture.ts'

/** Crossing of four squares; (cos, sin) = twice the angle of its light diagonal */
interface Crossing extends Point { readonly strength: number; readonly cos: number; readonly sin: number }
/** A crossing with its place in the grid */
interface Node extends Point { readonly column: number; readonly row: number }
/** Eight numbers that map grid places to picture points, including perspective */
type Perspective = readonly number[]
interface Greys { readonly data: Uint8Array; readonly width: number; readonly height: number }

/** Maps board places to the picture: (0, 0) = upper left corner of the board, (8, 8) = lower right one */
export type Board = (column: number, row: number) => Point

const SIDE = 8

// Crossings: 16 points on a circle around every pixel
const RING = [[0, -5], [2, -5], [3, -3], [5, -2], [5, 0], [5, 2], [3, 3], [2, 5], [0, 5], [-2, 5], [-3, 3], [-5, 2], [-5, 0], [-5, -2], [-3, -3], [-2, -5]] as const
const RING_REACH = 5
const QUARTER = RING.length / 4
const HALF = RING.length / 2
const RING_ANGLES = RING.map(([x, y]) => 2 * Math.atan2(y, x)).map(angle => ({ cos: Math.cos(angle), sin: Math.sin(angle) }))
/** Least difference between light and dark, summed over the ring */
const MIN_STRENGTH = 60
/** Quick look first: most pixels are not worth more */
const MIN_CONTRAST = 14
const CELL = 7
const MAX_CROSSINGS = 700
/** The dark squares around a crossing are greener than the light ones – black on white, as on keys and in text, is not */
const MIN_CROSSING_GREENNESS = 1.07
/** Halvings, in order: at half size text and keys fade while squares stay; a quarter for blurred photos, full size for boards far away */
const SHRINKS = [1, 2, 0] as const

// The grid
const MAX_SEEDS = 60
const MIN_STEP = 9
const MAX_STEP_SHARE = 1 / 7
const MIN_ALIGNMENT = 0.94
const MIN_TWIST = 0.6
const LENGTH_RATIO = { min: 0.6, max: 1.67 } as const
const STEP_TOLERANCE = 0.24
const DIRECTIONS = [[1, 0], [-1, 0], [0, 1], [0, -1]] as const
const MIN_NODES = 12
const ENOUGH_NODES = 42
const MAX_GRIDS = 4
const REFINE_TOLERANCES = [0.22, 0.14, 0.1] as const
const UNKNOWNS = 8
const FIT_SCALE = 1 / 100
const NEARLY_ZERO = 1e-9

// Does the grid lie on a board? Four points near the corners of every square, where no piece stands
const CORNER_POINTS = [[0.16, 0.16], [0.84, 0.16], [0.16, 0.84], [0.84, 0.84]] as const
const GREEN_DARKER = 0.93
const GREEN_LEAST_LIGHT = 0.3
const GREENER = 1.05
/** Of the 112 pairs of neighbouring squares, this share has to look like green next to white */
const MIN_PAIRS_SHARE = 0.66

function range(from: number, to: number): number[] {
  return Array.from({ length: Math.max(0, to - from + 1) }, (_, i) => from + i)
}

function span(values: readonly number[]): { readonly min: number; readonly max: number } {
  return { min: Math.min(...values), max: Math.max(...values) }
}

// ── Crossings ────────────────────────────────────────────────────────────────

/** The darker one of red and blue: there white and green squares differ most, even in overexposed photos. */
function greysOf({ data, width, height }: Picture): Greys {
  return { data: new Uint8Array(width * height).map((_, i) => Math.min(data[i * CHANNELS] ?? 0, data[i * CHANNELS + 2] ?? 0)), width, height }
}

function halved({ data, width, height }: Greys): Greys {
  const [w, h] = [width >> 1, height >> 1]
  const small = new Uint8Array(w * h).map((_, i) => {
    const at = Math.floor(i / w) * 2 * width + (i % w) * 2
    return ((data[at] ?? 0) + (data[at + 1] ?? 0) + (data[at + width] ?? 0) + (data[at + width + 1] ?? 0)) >> 2
  })
  return { data: small, width: w, height: h }
}

/** How much a pixel looks like a crossing: opposite points alike, points a quarter turn apart different. */
function crossingStrengths({ data, width, height }: Greys): Float32Array {
  const offsets = RING.map(([x, y]) => y * width + x)
  const [o0 = 0, o1 = 0, o2 = 0, o3 = 0, o4 = 0, o5 = 0, o6 = 0, o7 = 0, o8 = 0, o9 = 0, o10 = 0, o11 = 0, o12 = 0, o13 = 0, o14 = 0, o15 = 0] = offsets
  const at = (i: number): number => data[i] as number
  const first = RING_REACH * width
  const last = (height - RING_REACH) * width
  return new Float32Array(data.length).map((_, i) => {
    if (i < first || i >= last) return 0
    // Written out instead of looped over: this runs a million times per photo
    const a0 = at(i + o0), a4 = at(i + o4), a8 = at(i + o8), a12 = at(i + o12)
    const a2 = at(i + o2), a6 = at(i + o6), a10 = at(i + o10), a14 = at(i + o14)
    const s0 = Math.abs(a0 + a8 - a4 - a12)
    const s2 = Math.abs(a2 + a10 - a6 - a14)
    if (s0 < MIN_CONTRAST && s2 < MIN_CONTRAST) return 0
    const a1 = at(i + o1), a3 = at(i + o3), a5 = at(i + o5), a7 = at(i + o7)
    const a9 = at(i + o9), a11 = at(i + o11), a13 = at(i + o13), a15 = at(i + o15)
    const different = s0 + s2 + Math.abs(a1 + a9 - a5 - a13) + Math.abs(a3 + a11 - a7 - a15)
    const alike = Math.abs(a0 - a8) + Math.abs(a1 - a9) + Math.abs(a2 - a10) + Math.abs(a3 - a11)
      + Math.abs(a4 - a12) + Math.abs(a5 - a13) + Math.abs(a6 - a14) + Math.abs(a7 - a15)
    const centre = (at(i) + at(i - 1) + at(i + 1) + at(i - width) + at(i + width)) / 5
    const ring = (a0 + a1 + a2 + a3 + a4 + a5 + a6 + a7 + a8 + a9 + a10 + a11 + a12 + a13 + a14 + a15) / RING.length
    const strength = different - alike - Math.abs(centre - ring)
    return strength > MIN_STRENGTH ? strength : 0
  })
}

function peakOffset(before: number, at: number, after: number): number {
  const bend = before - 2 * at + after
  return bend < 0 ? Math.max(-0.5, Math.min(0.5, (before - after) / (2 * bend))) : 0
}

/** Light squares and green ones meet here? Looks at the colours of the picture itself, in the middle of the four squares. */
function isGreenAndWhite({ data, width }: Picture, crossing: Crossing, scale: number): boolean {
  const diagonal = Math.atan2(crossing.sin, crossing.cos) / 2
  const greenness = (angle: number): number => {
    const sums = [angle, angle + Math.PI].reduce((sum, a) => {
      const column = Math.round((crossing.x + RING_REACH * Math.cos(a)) * scale)
      const row = Math.round((crossing.y + RING_REACH * Math.sin(a)) * scale)
      const at = (row * width + column) * CHANNELS
      return { base: sum.base + Math.min(data[at] ?? 0, data[at + 2] ?? 0), g: sum.g + (data[at + 1] ?? 0) }
    }, { base: 1, g: 1 })
    return sums.g / sums.base
  }
  return greenness(diagonal + Math.PI / 2) > greenness(diagonal) * MIN_CROSSING_GREENNESS
}

/** The strongest crossings of green and white squares, at most one per small area. */
function findCrossings(picture: Picture, greys: Greys, scale: number): Crossing[] {
  const { data, width, height } = greys
  const strengths = crossingStrengths(greys)
  const columns = Math.ceil(width / CELL)
  const strongest = new Int32Array(columns * Math.ceil(height / CELL)).fill(-1)
  strengths.forEach((strength, i) => {
    if (!strength) return
    const cell = Math.floor(Math.floor(i / width) / CELL) * columns + Math.floor(i % width / CELL)
    const rival = strongest[cell] ?? -1
    if (rival < 0 || strength > (strengths[rival] ?? 0)) strongest[cell] = i
  })
  const isPeak = (i: number): boolean => [1, width - 1, width, width + 1, 2, 2 * width]
    .every(step => (strengths[i - step] ?? 0) <= (strengths[i] ?? 0) && (strengths[i + step] ?? 0) <= (strengths[i] ?? 0))
  return [...strongest]
    .filter(i => i >= 0 && isPeak(i))
    .sort((a, b) => (strengths[b] ?? 0) - (strengths[a] ?? 0))
    .map(i => {
      const wave = RING.reduce<{ cos: number; sin: number }>((sum, [x, y], k) => {
        const value = data[i + y * width + x] ?? 0
        return { cos: sum.cos + value * (RING_ANGLES[k]?.cos ?? 0), sin: sum.sin + value * (RING_ANGLES[k]?.sin ?? 0) }
      }, { cos: 0, sin: 0 })
      const length = Math.hypot(wave.cos, wave.sin) || 1
      const strength = strengths[i] ?? 0
      return {
        x: i % width + peakOffset(strengths[i - 1] ?? 0, strength, strengths[i + 1] ?? 0),
        y: Math.floor(i / width) + peakOffset(strengths[i - width] ?? 0, strength, strengths[i + width] ?? 0),
        strength, cos: wave.cos / length, sin: wave.sin / length,
      }
    })
    .filter(crossing => isGreenAndWhite(picture, crossing, scale))
    .slice(0, MAX_CROSSINGS)
}

// ── Grid ─────────────────────────────────────────────────────────────────────

/** Neighbours on a board are twisted by a quarter turn: their light diagonals point the other way */
function areTwisted(a: Crossing, b: Crossing): boolean {
  return a.cos * b.cos + a.sin * b.sin < -MIN_TWIST
}

/** The next crossing along a square's edge */
function alongEdge(crossings: readonly Crossing[], from: Crossing, angle: number, longest: number): Crossing | undefined {
  const [dx, dy] = [Math.cos(angle), Math.sin(angle)]
  return crossings.reduce<{ found?: Crossing; distance: number }>((best, crossing) => {
    const [x, y] = [crossing.x - from.x, crossing.y - from.y]
    const distance = Math.hypot(x, y)
    const isBetter = distance > MIN_STEP && distance < best.distance && (x * dx + y * dy) / distance > MIN_ALIGNMENT && areTwisted(from, crossing)
    return isBetter ? { found: crossing, distance } : best
  }, { distance: longest }).found
}

/** Spreads from one crossing to its neighbours, their neighbours and so on. */
function growGrid(crossings: readonly Crossing[], seed: Crossing, longest: number): Node[] {
  // The edges run half a quarter turn beside the light diagonal
  const diagonal = Math.atan2(seed.sin, seed.cos) / 2
  const edges = range(0, 3).map(turn => diagonal + Math.PI / 4 + turn * Math.PI / 2)
  // Columns to the right, rows downwards
  const right = [...edges].sort((a, b) => Math.cos(b) - Math.cos(a))[0] ?? 0
  const down = right + Math.PI / 2
  const step = (angle: number): Point | undefined => {
    const ahead = alongEdge(crossings, seed, angle, longest)
    if (ahead) return { x: ahead.x - seed.x, y: ahead.y - seed.y }
    const behind = alongEdge(crossings, seed, angle + Math.PI, longest)
    return behind && { x: seed.x - behind.x, y: seed.y - behind.y }
  }
  const [u, v] = [step(right), step(down)]
  if (!u || !v) return []
  const ratio = Math.hypot(u.x, u.y) / Math.hypot(v.x, v.y)
  if (ratio < LENGTH_RATIO.min || ratio > LENGTH_RATIO.max) return []
  const used = new Set<Crossing>([seed])
  const nodes = new Map<string, { readonly crossing: Crossing; readonly column: number; readonly row: number; readonly u: Point; readonly v: Point }>()
  nodes.set('0,0', { crossing: seed, column: 0, row: 0, u, v })
  // forEach also visits entries that are added on the way
  nodes.forEach(node => DIRECTIONS.forEach(([dc, dr]) => {
    const [column, row] = [node.column + dc, node.row + dr]
    const key = `${column},${row}`
    if (nodes.has(key)) return
    const way = { x: dc * node.u.x + dr * node.v.x, y: dc * node.u.y + dr * node.v.y }
    const [x, y] = [node.crossing.x + way.x, node.crossing.y + way.y]
    const next = crossings.reduce<{ found?: Crossing; distance: number }>((best, crossing) => {
      const distance = Math.hypot(crossing.x - x, crossing.y - y)
      return distance < best.distance && !used.has(crossing) && areTwisted(node.crossing, crossing) ? { found: crossing, distance } : best
    }, { distance: STEP_TOLERANCE * Math.hypot(way.x, way.y) }).found
    if (!next) return
    used.add(next)
    // The step just taken is the best guess for the next one: perspective changes it little by little
    const taken = { x: (next.x - node.crossing.x) * (dc + dr), y: (next.y - node.crossing.y) * (dc + dr) }
    nodes.set(key, { crossing: next, column, row, u: dc ? taken : node.u, v: dr ? taken : node.v })
  }))
  return [...nodes.values()].map(({ crossing, column, row }) => ({ x: crossing.x, y: crossing.y, column, row }))
}

/** The largest grids, best first. A crossing that already belongs to one does not start another. */
function findGrids(crossings: readonly Crossing[], width: number): Node[][] {
  const seen = new Set<string>()
  const placeOf = ({ x, y }: Point): string => `${x},${y}`
  return crossings.slice(0, MAX_SEEDS).reduce<Node[][]>((grids, seed) => {
    if (seen.has(placeOf(seed)) || (grids[0]?.length ?? 0) >= ENOUGH_NODES) return grids
    const grid = growGrid(crossings, seed, width * MAX_STEP_SHARE)
    if (grid.length < MIN_NODES) return grids
    grid.forEach(node => seen.add(placeOf(node)))
    return [...grids, grid].sort((a, b) => b.length - a.length)
  }, []).slice(0, MAX_GRIDS)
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

/** Matches all crossings against the grid again, more strictly every time – drops strays and finds missed ones. */
function refine(crossings: readonly Crossing[], start: Perspective, places: readonly { readonly column: number; readonly row: number }[]): Perspective {
  return REFINE_TOLERANCES.reduce<Perspective>((p, tolerance) => {
    const nodes = places.flatMap(({ column, row }) => {
      const { x, y } = locate(p, column, row)
      const beside = locate(p, column + 1, row)
      const reach = tolerance * Math.hypot(beside.x - x, beside.y - y)
      const { found } = crossings.reduce<{ found?: Crossing; distance: number }>((best, crossing) => {
        const distance = Math.hypot(crossing.x - x, crossing.y - y)
        return distance < best.distance ? { found: crossing, distance } : best
      }, { distance: reach })
      return found ? [{ x: found.x, y: found.y, column, row }] : []
    })
    return nodes.length >= MIN_NODES ? fitPerspective(nodes) : p
  }, start)
}

// ── Which part of the grid is the board? ─────────────────────────────────────

const SQUARES = range(0, SIDE * SIDE - 1)
/** Every square with its right and its lower neighbour */
const PAIRS = SQUARES.flatMap(i => [...(i % SIDE < SIDE - 1 ? [[i, i + 1] as const] : []), ...(i < SIDE * (SIDE - 1) ? [[i, i + SIDE] as const] : [])])

/** The upper left square of a board is light from both sides, so column + row is odd on green squares. */
function isGreenSquare(index: number): boolean {
  return (Math.floor(index / SIDE) + index) % 2 === 1
}

/** Share of neighbouring squares that look like green beside white – compared with each other, so light does not matter. */
function boardShare(picture: Picture, p: Perspective, left: number, top: number): number {
  const { data, width, height } = picture
  const colours = SQUARES.map(i => {
    const sums = CORNER_POINTS.reduce<{ base: number; g: number }>((sum, [u, v]) => {
      const { x, y } = locate(p, left + i % SIDE + u, top + Math.floor(i / SIDE) + v)
      const [column, row] = [Math.floor(x), Math.floor(y)]
      if (!(column >= 0 && row >= 0 && column < width && row < height)) return sum
      const at = (row * width + column) * CHANNELS
      return { base: sum.base + Math.min(data[at] ?? 0, data[at + 2] ?? 0), g: sum.g + (data[at + 1] ?? 0) }
    }, { base: 1, g: 1 })
    return { base: sums.base, greenness: sums.g / sums.base }
  })
  return PAIRS.filter(([a, b]) => {
    const [green, white] = isGreenSquare(a) ? [colours[a], colours[b]] : [colours[b], colours[a]]
    return !!green && !!white && green.base < white.base * GREEN_DARKER && green.base > white.base * GREEN_LEAST_LIGHT && green.greenness > white.greenness * GREENER
  }).length / PAIRS.length
}

/** Where the board may begin: it covers the grid, or lies inside it if a few strays joined at the edge. */
function originsOf({ min, max }: { readonly min: number; readonly max: number }): number[] {
  const [a, b] = [max - SIDE + 1, min - 1]
  return range(Math.min(a, b), Math.max(a, b))
}

const INNER_CROSSINGS = range(1, SIDE - 1).flatMap(row => range(1, SIDE - 1).map(column => ({ column, row })))

function boardFromGrid(picture: Picture, crossings: readonly Crossing[], grid: readonly Node[], scale: number): Board | undefined {
  const columns = span(grid.map(node => node.column))
  const rows = span(grid.map(node => node.row))
  const places = range(columns.min, columns.max).flatMap(column => range(rows.min, rows.max).map(row => ({ column, row })))
  const full = (p: Perspective): Perspective => p.map((value, i) => i < UNKNOWNS - 2 ? value * scale + (i % 3 === 2 ? (scale - 1) / 2 : 0) + (i < UNKNOWNS - 2 && i % 3 !== 2 ? (p[UNKNOWNS - 2 + i % 3] ?? 0) * (scale - 1) / 2 : 0) : value)
  const p = refine(crossings, fitPerspective(grid), places)
  const inPicture = full(p)
  const best = originsOf(columns)
    .flatMap(left => originsOf(rows).map(top => ({ left, top })))
    .map(origin => ({ ...origin, share: boardShare(picture, inPicture, origin.left, origin.top) }))
    .sort((a, b) => b.share - a.share)[0]
  if (!best || best.share < MIN_PAIRS_SHARE) return undefined
  const { left, top } = best
  const exact = full(refine(crossings, p, INNER_CROSSINGS.map(({ column, row }) => ({ column: column + left, row: row + top }))))
  return (column, row) => locate(exact, column + left, row + top)
}

export function findBoard(picture: Picture): Board | undefined {
  const full = greysOf(picture)
  return SHRINKS.reduce<Board | undefined>((board, shrink) => {
    if (board) return board
    const greys = range(1, shrink).reduce(halved, full)
    const crossings = findCrossings(picture, greys, 2 ** shrink)
    return findGrids(crossings, greys.width)
      .reduce<Board | undefined>((found, grid) => found ?? boardFromGrid(picture, crossings, grid, 2 ** shrink), undefined)
  }, undefined)
}
