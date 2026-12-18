//
// Temporal.Duration: making durations from numbers, objects and ISO 8601 strings, the field
// getters, sign and blank, with, negated, abs, add and subtract, comparing, rounding and totals
// in time units with each rounding mode, toString with its precision options, toJSON,
// toLocaleString in English, the errors for bad fields, options and receivers, and rounding,
// totals and comparisons relative to a date or a date-time in a time zone.
//

function show(label, compute) {
  try {
    const result = compute()
    console.log(label, result instanceof Temporal.Duration ? result.toString() : result)
  } catch (error) {
    console.log(label, error.constructor.name, error.message)
  }
}

console.log(Object.prototype.toString.call(Temporal), typeof Temporal.Duration, Temporal.Duration.length)

const full = new Temporal.Duration(1, 2, 3, 4, 5, 6, 7, 8, 9, 10)
console.log(String(full), full.years, full.weeks, full.nanoseconds, full.sign, full.blank)
console.log(new Temporal.Duration().blank, new Temporal.Duration(0, 0, 0, 0, -1).sign)

show("from string", () => Temporal.Duration.from("PT1.5H"))
show("from lower case", () => Temporal.Duration.from("p1dt12h30m"))
show("from comma", () => Temporal.Duration.from("PT0,25S"))
show("from object", () => Temporal.Duration.from({ hours: 25, minutes: 61 }))
show("from duration", () => Temporal.Duration.from(full))
show("with", () => Temporal.Duration.from("P1Y").with({ months: 2 }))
show("negated", () => full.negated())
show("abs", () => Temporal.Duration.from("-PT3H").abs())
show("add", () => Temporal.Duration.from("PT1H").add({ minutes: 90 }))
show("subtract", () => Temporal.Duration.from("P1D").subtract("PT30H"))
show("compare", () => Temporal.Duration.compare({ hours: 25 }, { days: 1 }))
show("compare equal", () => Temporal.Duration.compare("PT24H", "PT86400S"))

const time = Temporal.Duration.from({ days: 1, hours: 25, minutes: 7, seconds: 30, milliseconds: 500 })
for (const largestUnit of ["days", "hours", "minutes", "seconds", "milliseconds"]) {
  show("round largest " + largestUnit, () => time.round({ largestUnit }))
}
for (const roundingMode of ["ceil", "floor", "expand", "trunc", "halfCeil", "halfFloor", "halfExpand", "halfTrunc", "halfEven"]) {
  show("round " + roundingMode, () => Temporal.Duration.from("-PT2M30S").round({ smallestUnit: "minute", roundingMode }))
}
show("round increment", () => Temporal.Duration.from("PT47M").round({ smallestUnit: "minutes", roundingIncrement: 15 }))
show("round string", () => time.round("hour"))
for (const unit of ["days", "hours", "minutes", "seconds", "milliseconds", "microseconds", "nanoseconds"]) {
  show("total " + unit, () => time.total(unit))
}

const precise = Temporal.Duration.from({ seconds: 1, nanoseconds: 123456789 })
for (const fractionalSecondDigits of ["auto", 0, 1, 3, 6, 9]) {
  show("toString digits " + fractionalSecondDigits, () => precise.toString({ fractionalSecondDigits }))
}
show("toString smallest", () => precise.toString({ smallestUnit: "millisecond", roundingMode: "ceil" }))
show("toJSON", () => JSON.stringify({ wait: Temporal.Duration.from("PT90M") }))
show("toLocaleString", () => full.toLocaleString("en"))
show("toLocaleString digital", () => Temporal.Duration.from("PT1H2M3S").toLocaleString("en", { style: "digital" }))
show("large nanoseconds", () => new Temporal.Duration(0, 0, 0, 0, 0, 0, 0, 0, 0, 548010788397051000).toString())

show("mixed signs", () => new Temporal.Duration(1, -1))
show("fraction", () => new Temporal.Duration(1.5))
show("call", () => Temporal.Duration())
show("empty object", () => Temporal.Duration.from({}))
show("bad string", () => Temporal.Duration.from("P"))
show("calendar add", () => Temporal.Duration.from("P1Y").add("P1M"))
show("calendar compare", () => Temporal.Duration.compare("P1Y", "P2Y"))
show("round nothing", () => time.round({}))
show("round auto", () => time.round({ smallestUnit: "auto" }))
show("round bad increment", () => time.round({ smallestUnit: "minute", roundingIncrement: 7 }))
show("total year", () => time.total("year"))
show("toString hour", () => time.toString({ smallestUnit: "hour" }))
show("valueOf", () => time + 1)
show("receiver", () => Temporal.Duration.prototype.toString.call({}))

// relativeTo gives months and years their lengths, and a time zone the length of each day.
const february = Temporal.PlainDate.from("2024-02-01")
show("month in February", () => Temporal.Duration.from("P1M").round({ largestUnit: "day", relativeTo: february }))
show("month from a bag", () => Temporal.Duration.from("P1M").round({ largestUnit: "day", relativeTo: { year: 2024, month: 3, day: 1 } }))
show("months from the 31st", () => Temporal.Duration.from("P1Y2M").round({ largestUnit: "month", relativeTo: "2024-01-31" }))
show("hours across a change", () => Temporal.Duration.from("PT36H").round({ largestUnit: "day", relativeTo: "2024-03-09T12:00[America/New_York]" }))
show("days in 2024", () => Temporal.Duration.from("P1Y").total({ unit: "day", relativeTo: "2024-01-01" }))
show("months in 45 days", () => Temporal.Duration.from("P45D").total({ unit: "month", relativeTo: "2024-01-01" }))
show("hours in a short day", () => Temporal.Duration.from("P1D").total({ unit: "hour", relativeTo: "2024-03-10[America/New_York]" }))
show("month against 30 days", () => Temporal.Duration.compare("P1M", "P30D", { relativeTo: february }))
show("day against 24 hours", () => Temporal.Duration.compare("P1D", "PT24H", { relativeTo: "2024-03-10[America/New_York]" }))
show("relativeTo number", () => Temporal.Duration.from("P1M").total({ unit: "day", relativeTo: 5 }))
show("compare options", () => Temporal.Duration.compare("P1Y", "P1Y", 7))
