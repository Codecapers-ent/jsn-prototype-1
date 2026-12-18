//
// Intl.DateTimeFormat in English: components and styles in several time zones, the hour cycles,
// parts, ranges and their parts, resolvedOptions, Date's toLocaleString family, and the errors
// for bad options and dates.
//

const time = Date.UTC(2020, 0, 5, 13, 4, 5, 678)
const zones = ["UTC", "America/New_York", "Asia/Kolkata", "Australia/Sydney", "+05:45"]
for (const timeZone of zones) {
  for (const dateStyle of ["full", "long", "medium", "short"]) {
    const format = new Intl.DateTimeFormat("en-US", { dateStyle, timeStyle: dateStyle, timeZone })
    console.log(timeZone, dateStyle, "|", format.format(time))
  }
}

const components = [
  { weekday: "long", year: "numeric", month: "long", day: "numeric" },
  { month: "short", day: "2-digit", hour: "numeric", minute: "2-digit" },
  { era: "short", year: "numeric" },
  { hour: "2-digit", minute: "2-digit", second: "2-digit", fractionalSecondDigits: 3 },
  { dayPeriod: "long", hour: "numeric" },
  { timeZoneName: "long" },
  { timeZoneName: "shortOffset", hour: "numeric" },
  { timeZoneName: "longGeneric", month: "narrow" },
]
for (const options of components) {
  const format = new Intl.DateTimeFormat("en", { ...options, timeZone: "Europe/London" })
  console.log(JSON.stringify(options), "|", format.format(time), "|", format.format(Date.UTC(2020, 6, 5)))
}

for (const locale of ["en", "en-u-hc-h23", "en-u-hc-h11"]) {
  for (const options of [{}, { hour12: true }, { hour12: false }, { hourCycle: "h24" }]) {
    const format = new Intl.DateTimeFormat(locale, { ...options, hour: "numeric", minute: "numeric", timeZone: "UTC" })
    console.log(locale, JSON.stringify(options), "|", format.format(Date.UTC(2020, 0, 1, 0, 30)), "|", format.resolvedOptions().locale, format.resolvedOptions().hourCycle)
  }
}

const parts = new Intl.DateTimeFormat("en", { dateStyle: "medium", timeStyle: "short", timeZone: "Asia/Tokyo" })
console.log(parts.formatToParts(time))
console.log(parts.resolvedOptions())

const range = new Intl.DateTimeFormat("en", { year: "numeric", month: "short", day: "numeric", timeZone: "UTC" })
console.log(range.formatRange(time, time + 2 * 86400000))
console.log(range.formatRange(time, time + 400 * 86400000))
console.log(range.formatRange(time, time + 3600000))
console.log(range.formatRangeToParts(time, time + 2 * 86400000))
const hours = new Intl.DateTimeFormat("en", { hour: "numeric", minute: "numeric", timeZone: "UTC" })
console.log(hours.formatRange(time, time + 36 * 60000), "|", hours.formatRange(time, time + 86400000))

// The ISO 8601 calendar writes years first, with numeric months and days padded.
const iso = new Intl.DateTimeFormat("en", { calendar: "iso8601", timeZone: "UTC" })
console.log(iso.format(time), iso.resolvedOptions().calendar)
const isoLong = new Intl.DateTimeFormat("en-u-ca-iso8601", { dateStyle: "long", timeStyle: "short", timeZone: "UTC" })
console.log(isoLong.format(time), "|", isoLong.formatRange(time, time + 2 * 86400000))

const date = new Date(time)
console.log(date.toLocaleString("en-US", { timeZone: "UTC" }))
console.log(date.toLocaleDateString("en-US", { timeZone: "America/Los_Angeles", month: "long" }))
console.log(date.toLocaleTimeString("en-US", { timeZone: "Asia/Kolkata", hour12: false }))
console.log(date.toLocaleString("en", { timeZone: "UTC", fractionalSecondDigits: 2 }))
console.log(new Date(NaN).toLocaleString())

console.log(Intl.supportedValuesOf("timeZone").length)
for (const timeZone of ["asia/calcutta", "US/Eastern", "Etc/GMT+5", "Zulu", "+0530"]) {
  console.log(timeZone, "->", new Intl.DateTimeFormat("en", { timeZone }).resolvedOptions().timeZone)
}

const bad = [
  () => new Intl.DateTimeFormat("en", { timeZone: "Mars/Olympus" }),
  () => new Intl.DateTimeFormat("en", { dateStyle: "short", hour: "numeric" }),
  () => new Intl.DateTimeFormat("en", { weekday: "tiny" }),
  () => new Intl.DateTimeFormat("en", { fractionalSecondDigits: 4 }),
  () => new Intl.DateTimeFormat("en").format(NaN),
  () => new Intl.DateTimeFormat("en").formatRange(undefined, 0),
  () => date.toLocaleDateString("en", { timeStyle: "short" }),
  () => Intl.DateTimeFormat.prototype.formatToParts.call({}, 0),
]
for (const make of bad) {
  try {
    make()
  } catch (error) {
    console.log(error.constructor.name, error.message)
  }
}
