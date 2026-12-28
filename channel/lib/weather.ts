/**
 * Weather for the `weather` tool: Open-Meteo (https://open-meteo.com, data CC BY 4.0), free for
 * private use, no account and no key. Only the name of a town leaves the PC – never the
 * position of the iPhone.
 */

import {
  HOURS_AHEAD, MS_PER_MINUTE, WEATHER_CACHE_MINUTES, WEATHER_CACHE_PLACES, WEATHER_FORECAST_DAYS, WEATHER_SAME_NAMES, WEATHER_TIMEOUT_MS,
} from './constants.ts'
import { ACCENTS } from './patterns.ts'

const GEOCODING_URL = 'https://geocoding-api.open-meteo.com/v1/search'
const FORECAST_URL = 'https://api.open-meteo.com/v1/forecast'
const CURRENT_FIELDS = 'temperature_2m,apparent_temperature,relative_humidity_2m,precipitation,weather_code,wind_speed_10m'
const HOURLY_FIELDS = 'temperature_2m,precipitation_probability'
const DAILY_FIELDS = 'weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,precipitation_sum'

/** WMO weather codes used by Open-Meteo */
const CONDITIONS: Readonly<Record<string, string>> = {
  0: 'clear', 1: 'mostly clear', 2: 'partly cloudy', 3: 'overcast', 45: 'fog', 48: 'freezing fog',
  51: 'light drizzle', 53: 'drizzle', 55: 'heavy drizzle', 56: 'freezing drizzle', 57: 'heavy freezing drizzle',
  61: 'light rain', 63: 'rain', 65: 'heavy rain', 66: 'freezing rain', 67: 'heavy freezing rain',
  71: 'light snow', 73: 'snow', 75: 'heavy snow', 77: 'snow grains',
  80: 'light showers', 81: 'showers', 82: 'violent showers', 85: 'snow showers', 86: 'heavy snow showers',
  95: 'thunderstorm', 96: 'thunderstorm with hail', 99: 'thunderstorm with heavy hail',
}

interface Place {
  readonly name: string
  readonly admin1?: string
  readonly country?: string
  readonly country_code?: string
  readonly latitude: number
  readonly longitude: number
}

interface Forecast {
  readonly current?: Readonly<Record<string, number | string>>
  readonly hourly?: { readonly time: readonly string[]; readonly temperature_2m: readonly number[]; readonly precipitation_probability: readonly (number | null)[] }
  readonly daily?: Readonly<Record<string, readonly (number | string | null)[]>>
}

export type Fetcher = (url: string, init: { signal: AbortSignal }) => Promise<Response>

/** "AR" – too short to be looked for inside other names */
const COUNTRY_CODE_LENGTH = 2

/** Where the minutes start, counted from the end of "2026-12-26T18:15" */
const MINUTES_START = -2

const cache = new Map<string, { readonly at: number; readonly text: string }>()

async function getJson<TData>(fetcher: Fetcher, url: string, params: Readonly<Record<string, string>>): Promise<TData> {
  const res = await fetcher(`${url}?${new URLSearchParams(params).toString()}`, { signal: AbortSignal.timeout(WEATHER_TIMEOUT_MS) })
  if (!res.ok) throw new Error(`The weather service answered with error ${res.status}`)
  return await res.json() as TData
}

/** For comparing names: "Córdoba" = "cordoba" */
function plain(name: string): string {
  return name.normalize('NFD').replace(ACCENTS, '').trim().toLowerCase()
}

/** How many of the words after the comma (province, country) belong to this place */
function agreement(place: Place, regions: readonly string[]): number {
  const known = [place.admin1, place.country, place.country_code].filter(part => part !== undefined).map(plain)
  return regions.filter(region => known.some(part => part === region || (region.length > COUNTRY_CODE_LENGTH && part.includes(region)))).length
}

async function findPlace(fetcher: Fetcher, wanted: string): Promise<Place> {
  // The search knows town names only: province and country choose between towns of the same name
  const [name = '', ...rest] = wanted.split(',').map(part => part.trim())
  const regions = rest.filter(Boolean).map(plain)
  const found = await getJson<{ results?: readonly Place[] }>(fetcher, GEOCODING_URL, { name, count: String(WEATHER_SAME_NAMES), language: 'es', format: 'json' })
  // Equal agreement keeps the order of the service: the best known town first
  const place = [...found.results ?? []].sort((a, b) => agreement(b, regions) - agreement(a, regions))[0]
  if (!place) throw new Error(`Town not found: ${name}`)
  return place
}

function condition(code: unknown): string {
  return CONDITIONS[String(code)] ?? 'unknown conditions'
}

function hourLines(forecast: Forecast): string {
  const hourly = forecast.hourly
  const now = String(forecast.current?.time ?? '')
  if (!hourly) return ''
  // ISO times of the same time zone compare as text; the current time counts from its full hour
  const hourStart = `${now.slice(0, MINUTES_START)}00`
  const from = Math.max(0, hourly.time.findIndex(time => time >= hourStart))
  return hourly.time.slice(from, from + HOURS_AHEAD)
    .map((time, i) => `${time.slice(-5)} ${hourly.temperature_2m[from + i]}°C rain ${hourly.precipitation_probability[from + i] ?? '?'}%`)
    .join('; ')
}

function dayLines(forecast: Forecast): string {
  const daily = forecast.daily
  return (daily?.time ?? []).map((day, i) =>
    `${day}: ${condition(daily?.weather_code?.[i])}, min ${daily?.temperature_2m_min?.[i]}°C, max ${daily?.temperature_2m_max?.[i]}°C, `
    + `chance of rain ${daily?.precipitation_probability_max?.[i] ?? '?'}%, ${daily?.precipitation_sum?.[i] ?? '?'} mm`).join('\n')
}

function describe(place: Place, forecast: Forecast): string {
  const now = forecast.current ?? {}
  return [
    `Place: ${[place.name, place.admin1, place.country].filter(Boolean).join(', ')}`,
    `Now (${now.time}): ${now.temperature_2m}°C, feels like ${now.apparent_temperature}°C, ${condition(now.weather_code)}, `
      + `humidity ${now.relative_humidity_2m}%, wind ${now.wind_speed_10m} km/h, precipitation ${now.precipitation} mm`,
    `Next hours: ${hourLines(forecast)}`,
    `Days:\n${dayLines(forecast)}`,
  ].join('\n')
}

/** Current weather and forecast as plain text for Claude. Repeated questions are answered from a short cache. */
export async function weatherReport(wanted: string, fetcher: Fetcher = fetch, now: number = Date.now()): Promise<string> {
  const key = wanted.trim().toLowerCase()
  if (!key) throw new Error('place is required – ask the user which town they mean')
  const cached = cache.get(key)
  if (cached && now - cached.at < WEATHER_CACHE_MINUTES * MS_PER_MINUTE) return cached.text
  const place = await findPlace(fetcher, wanted)
  const forecast = await getJson<Forecast>(fetcher, FORECAST_URL, {
    latitude: String(place.latitude), longitude: String(place.longitude),
    current: CURRENT_FIELDS, hourly: HOURLY_FIELDS, daily: DAILY_FIELDS, timezone: 'auto', forecast_days: String(WEATHER_FORECAST_DAYS),
  })
  const text = describe(place, forecast)
  if (cache.size >= WEATHER_CACHE_PLACES) cache.clear()
  cache.set(key, { at: now, text })
  return text
}

/** The PC's date and time in words Claude can read out, e.g. "Saturday 2026-12-26 18:02 (America/Buenos_Aires)". */
export function localTime(date: Date = new Date()): string {
  const weekday = date.toLocaleDateString('en-US', { weekday: 'long' })
  const day = date.toLocaleDateString('en-CA')
  const time = date.toLocaleTimeString('en-GB', { hour: '2-digit', minute: '2-digit' })
  return `${weekday} ${day} ${time} (${Intl.DateTimeFormat().resolvedOptions().timeZone})`
}
