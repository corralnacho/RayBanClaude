/**
 * A small neural network that says what stands on a square: nothing, or which piece of which colour – and
 * whether the square is marked yellow (last move). It was trained on thousands of generated photos of a
 * screen; its weights lie in model/squares.bin. Runs on the processor of this PC, no cloud, no graphics card.
 *
 * Three convolutions (3 × 3, every second pixel), then two dense layers.
 */

import { readFileSync } from 'fs'
import { join } from 'path'
import { COLOURS, CROP_SIDE, CROP_VALUES } from './square-crops.ts'

/** What an output stands for: empty, white pieces, black pieces */
export const KINDS = '.PNBRQKpnbrqk'
const OUTPUTS = KINDS.length + 1
const CONVOLUTIONS = [{ from: COLOURS, to: 16 }, { from: 16, to: 32 }, { from: 32, to: 56 }] as const
const HIDDEN = 96
const KERNEL = 3
const TAPS = KERNEL * KERNEL
const MODEL_FILE = join(import.meta.dir, '..', 'model', 'squares.bin')

interface Layer { readonly weights: Float32Array; readonly bias: Float32Array }
/** Planes of all squares: channel after channel, in each square after square, in each row after row */
interface Planes { readonly values: Float32Array; readonly channels: number; readonly side: number; readonly squares: number }

const LAST_SIDE = CROP_SIDE / 2 ** CONVOLUTIONS.length
const FLAT = LAST_SIDE * LAST_SIDE * CONVOLUTIONS[2].to
const LAYER_SIZES = [
  ...CONVOLUTIONS.map(({ from, to }) => ({ weights: TAPS * from * to, bias: to })),
  { weights: FLAT * HIDDEN, bias: HIDDEN }, { weights: HIDDEN * OUTPUTS, bias: OUTPUTS },
]

function loadLayers(): readonly Layer[] {
  const bytes = readFileSync(MODEL_FILE)
  const all = new Float32Array(bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength))
  const { layers, used } = LAYER_SIZES.reduce<{ readonly layers: readonly Layer[]; readonly used: number }>((state, size) => {
    const middle = state.used + size.weights
    const layer = { weights: all.subarray(state.used, middle), bias: all.subarray(middle, middle + size.bias) }
    return { layers: [...state.layers, layer], used: middle + size.bias }
  }, { layers: [], used: 0 })
  if (used !== all.length) throw new Error('model/squares.bin does not fit this network')
  return layers
}

const model: { layers?: readonly Layer[] } = {}

function layer(index: number): Layer {
  model.layers ??= loadLayers()
  const found = model.layers[index]
  if (!found) throw new Error(`No layer ${index}`)
  return found
}

/** Brings the photo to a common brightness and contrast, so dark and bright ones look the same to the network. */
function normalized(crops: Uint8Array): Planes {
  const pixels = crops.length / COLOURS
  const sums = crops.reduce<{ sum: number[]; square: number[] }>((state, value, i) => {
    const colour = i % COLOURS
    state.sum[colour] = (state.sum[colour] ?? 0) + value
    state.square[colour] = (state.square[colour] ?? 0) + value * value
    return state
  }, { sum: [0, 0, 0], square: [0, 0, 0] })
  const mean = sums.sum.map(sum => sum / pixels)
  const spread = sums.square.map((square, i) => Math.sqrt(Math.max(0, square / pixels - (mean[i] ?? 0) ** 2)) + 1)
  const values = new Float32Array(crops.length).map((_, i) => {
    const colour = Math.floor(i / pixels)
    return ((crops[(i % pixels) * COLOURS + colour] ?? 0) - (mean[colour] ?? 0)) / (spread[colour] ?? 1)
  })
  return { values, channels: COLOURS, side: CROP_SIDE, squares: crops.length / CROP_VALUES }
}

/** One convolution with half the resolution, negative values cut off. */
function convolve({ values, channels, side, squares }: Planes, { weights, bias }: Layer): Planes {
  // One pixel of nothing around every square
  const wide = side + 2
  const paddedPlane = squares * wide * wide
  const plane = squares * side * side
  const padded = new Float32Array(channels * paddedPlane)
  values.forEach((value, i) => {
    const channel = Math.floor(i / plane)
    const inPlane = i - channel * plane
    const square = Math.floor(inPlane / (side * side))
    const pixel = inPlane - square * side * side
    const row = Math.floor(pixel / side)
    padded[channel * paddedPlane + square * wide * wide + (row + 1) * wide + pixel - row * side + 1] = value
  })
  const half = side / 2
  const outPlane = squares * half * half
  const starts = new Int32Array(outPlane).map((_, i) => {
    const square = Math.floor(i / (half * half))
    const pixel = i % (half * half)
    return square * wide * wide + Math.floor(pixel / half) * 2 * wide + pixel % half * 2
  })
  const outputs = bias.length
  const out = new Float32Array(outputs * outPlane)
  bias.forEach((offset, output) => {
    const target = out.subarray(output * outPlane, (output + 1) * outPlane).fill(offset)
    Array.from({ length: channels }, (_, channel) => {
      const source = padded.subarray(channel * paddedPlane, (channel + 1) * paddedPlane)
      const [k0 = 0, k1 = 0, k2 = 0, k3 = 0, k4 = 0, k5 = 0, k6 = 0, k7 = 0, k8 = 0] =
        Array.from({ length: TAPS }, (_, tap) => weights[(tap * channels + channel) * outputs + output] ?? 0)
      const at = (i: number): number => source[i] as number
      // Written out instead of nested: this is where the time goes
      starts.forEach((start, i) => {
        const middle = start + wide
        const last = middle + wide
        target[i] = (target[i] as number)
          + k0 * at(start) + k1 * at(start + 1) + k2 * at(start + 2)
          + k3 * at(middle) + k4 * at(middle + 1) + k5 * at(middle + 2)
          + k6 * at(last) + k7 * at(last + 1) + k8 * at(last + 2)
      })
    })
    target.forEach((value, i) => { if (value < 0) target[i] = 0 })
  })
  return { values: out, channels: outputs, side: half, squares }
}

function dense(input: Float32Array, { weights, bias }: Layer): Float32Array {
  const out = Float32Array.from(bias)
  const outputs = bias.length
  input.forEach((value, i) => {
    if (value) weights.subarray(i * outputs, (i + 1) * outputs).forEach((weight, k) => { out[k] = (out[k] as number) + weight * value })
  })
  return out
}

/** The planes of one square as one list, pixel by pixel */
function flatten({ values, channels, side, squares }: Planes, square: number): Float32Array {
  const pixels = side * side
  return new Float32Array(channels * pixels).map((_, i) => values[(i % channels) * squares * pixels + square * pixels + Math.floor(i / channels)] ?? 0)
}

export interface SquareGuess {
  /** How likely each of KINDS is, as logarithms */
  readonly kinds: readonly number[]
  /** Probability that the square is marked yellow */
  readonly marked: number
}

export function judgeSquares(crops: Uint8Array): SquareGuess[] {
  const planes = CONVOLUTIONS.reduce((state, _, i) => convolve(state, layer(i)), normalized(crops))
  const hidden = layer(CONVOLUTIONS.length)
  const last = layer(CONVOLUTIONS.length + 1)
  return Array.from({ length: planes.squares }, (_, square) => {
    const inner = dense(flatten(planes, square), hidden).map(value => Math.max(0, value))
    const out = [...dense(inner, last)]
    const kinds = out.slice(0, KINDS.length)
    const top = Math.max(...kinds)
    const total = Math.log(kinds.reduce((sum, value) => sum + Math.exp(value - top), 0)) + top
    return { kinds: kinds.map(value => value - total), marked: 1 / (1 + Math.exp(-(out[KINDS.length] ?? 0))) }
  })
}
