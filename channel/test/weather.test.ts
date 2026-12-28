/** Weather tool against a fake Open-Meteo – no network access. */
import { describe, expect, test } from 'bun:test'
import { localTime, weatherReport } from '../lib/weather.ts'

const PLACE = { results: [{ name: 'Villa Ballester', admin1: 'Buenos Aires', country: 'Argentina', latitude: -34.55, longitude: -58.56 }] }
const HOURS = Array.from({ length: 48 }, (_, i) => `2026-12-${i < 24 ? 26 : 27}T${String(i % 24).padStart(2, '0')}:00`)
const FORECAST = {
  current: { time: '2026-12-26T18:26', temperature_2m: 27.4, apparent_temperature: 29, relative_humidity_2m: 60, precipitation: 0, weather_code: 2, wind_speed_10m: 12 },
  hourly: { time: HOURS, temperature_2m: HOURS.map((_, i) => i), precipitation_probability: HOURS.map((_, i) => i) },
  daily: { time: ['2026-12-26', '2026-12-27'], weather_code: [2, 63], temperature_2m_max: [30, 24], temperature_2m_min: [19, 17], precipitation_probability_max: [5, 80], precipitation_sum: [0, 12] },
}

function fake(calls: string[]) {
  return async (url: string) => {
    calls.push(url)
    return Response.json(url.includes('geocoding') ? PLACE : FORECAST)
  }
}

describe('weather', () => {
  test('current values, next hours and days', async () => {
    const calls: string[] = []
    const text = await weatherReport('Villa Ballester, Buenos Aires', fake(calls))
    expect(text).toContain('Place: Villa Ballester, Buenos Aires, Argentina')
    expect(text).toContain('27.4°C, feels like 29°C, partly cloudy')
    expect(text).toContain('Next hours: 18:00 18°C rain 18%; 19:00')
    expect(text).toContain('2026-12-27: rain, min 17°C, max 24°C, chance of rain 80%, 12 mm')
    expect(calls[0]).toContain('name=Villa+Ballester&')
  })

  test('province and country choose between towns of the same name', async () => {
    const town = (admin1: string, country: string, country_code: string) => ({ name: 'Córdoba', admin1, country, country_code, latitude: 1, longitude: 2 })
    const results = [town('Andalucía', 'España', 'ES'), town('Veracruz', 'México', 'MX'), town('Provincia de Córdoba', 'Argentina', 'AR')]
    const placeOf = async (wanted: string): Promise<string | undefined> =>
      (await weatherReport(wanted, async url => Response.json(url.includes('geocoding') ? { results } : FORECAST))).split('\n')[0]
    expect(await placeOf('Córdoba, Argentina')).toContain('Argentina')
    expect(await placeOf('Cordoba, cordoba, AR')).toContain('Argentina')
    expect(await placeOf('Córdoba, México')).toContain('México')
    // Nothing given, or nothing that fits: the best known one, and the answer names it
    expect(await placeOf('Córdoba')).toContain('España')
    expect(await placeOf('Córdoba, Narnia')).toContain('España')
  })

  test('a repeated question does not call the service again', async () => {
    const calls: string[] = []
    await weatherReport('Cached Town', fake(calls))
    await weatherReport('cached town ', fake(calls))
    expect(calls).toHaveLength(2)
  })

  test('unknown town, missing town and a failing service are reported', async () => {
    await expect(weatherReport('Nowhere', async () => Response.json({}))).rejects.toThrow('Town not found')
    await expect(weatherReport('  ')).rejects.toThrow('place is required')
    await expect(weatherReport('Broken', async () => new Response('', { status: 503 }))).rejects.toThrow('error 503')
  })

  test('local time carries weekday, date, time and zone', () => {
    expect(localTime(new Date(2026, 11, 26, 18, 2))).toStartWith('Saturday 2026-12-26 18:02 (')
  })
})
