//
// Intl.DurationFormat: each style, units with their own styles and displays, numbers joined by
// ":", fractional digits, signs, duration strings, formatToParts, resolvedOptions and the errors
// for bad options and durations.
//

const durations = [
  { years: 1, months: 2, weeks: 3, days: 4, hours: 5, minutes: 6, seconds: 7, milliseconds: 8, microseconds: 9, nanoseconds: 10 },
  { hours: 1, minutes: 30 },
  { minutes: 5 },
  { seconds: 1, milliseconds: 500 },
  { days: 2, minutes: 3 },
  { hours: -1, minutes: -2, seconds: -3 },
  { seconds: 0 },
  { hours: 1234567, seconds: 59 },
]
const options = [
  {},
  { style: "long" },
  { style: "narrow" },
  { style: "digital" },
  { style: "digital", fractionalDigits: 3 },
  { hours: "2-digit" },
  { minutes: "numeric" },
  { style: "long", seconds: "numeric" },
  { milliseconds: "numeric", fractionalDigits: 2 },
  { style: "digital", hoursDisplay: "auto" },
  { style: "long", daysDisplay: "always" },
]
for (const option of options) {
  const format = new Intl.DurationFormat("en", option)
  console.log(JSON.stringify(option), durations.map((duration) => JSON.stringify(format.format(duration))).join(" "))
}

const short = new Intl.DurationFormat("en-US")
for (const text of ["PT1H30M", "-P1DT12H", "P1Y2M3W", "PT1.5H", "PT0.25S", "p1dt1h"]) {
  console.log(text, short.format(text))
}
console.log(JSON.stringify(short.formatToParts({ days: -1, hours: -1000 })))
console.log(JSON.stringify(new Intl.DurationFormat("en", { style: "digital" }).formatToParts({ hours: 1, minutes: 2, seconds: 3, milliseconds: 45 })))
console.log(new Intl.DurationFormat("en", { style: "long", hours: "numeric", fractionalDigits: 1 }).resolvedOptions())
console.log(Intl.DurationFormat.supportedLocalesOf(["en-GB", "en"]), Object.getOwnPropertyNames(Intl.DurationFormat.prototype))
console.log(Object.prototype.toString.call(short), Intl.DurationFormat.length, Intl.DurationFormat.prototype.format.length)

for (const attempt of [
  () => Intl.DurationFormat(),
  () => new Intl.DurationFormat("en", { hours: "numeric", minutes: "long" }),
  () => new Intl.DurationFormat("en", { milliseconds: "numeric", millisecondsDisplay: "always" }),
  () => new Intl.DurationFormat("en", { fractionalDigits: 10 }),
  () => new Intl.DurationFormat("en", { style: "tiny" }),
  () => new Intl.DurationFormat("en", null),
  () => short.format({}),
  () => short.format({ hours: 1.5 }),
  () => short.format({ hours: 1, minutes: -1 }),
  () => short.format({ years: 2 ** 32 }),
  () => short.format({ hours: 1e19 }),
  () => short.format({ hours: 1n }),
  () => short.format(5),
  () => short.format("P1D1Y"),
  () => short.format("PT"),
  () => short.format("PT1.1234567891S"),
  () => Intl.DurationFormat.prototype.format.call({}, { hours: 1 }),
]) {
  try {
    console.log(attempt())
  } catch (error) {
    console.log(error.name, error.message)
  }
}
