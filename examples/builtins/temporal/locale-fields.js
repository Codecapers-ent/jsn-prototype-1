//
// toLocaleString of Temporal's types with an era. An era alone is all that is written, with no
// date added to it, and beside fields a type has it goes with them.
//

const values = {
  date: new Temporal.PlainDate(2026, 7, 1),
  dateTime: new Temporal.PlainDateTime(2026, 7, 1, 12, 30, 15),
  time: new Temporal.PlainTime(12, 30, 15),
  yearMonth: new Temporal.PlainYearMonth(2026, 7),
  monthDay: new Temporal.PlainMonthDay(7, 1),
  zoned: Temporal.ZonedDateTime.from("2026-07-01T12:30[America/New_York]"),
  instant: Temporal.Instant.from("2026-07-01T12:30Z"),
}
const options = [
  { era: "short" },
  { era: "long" },
  { era: "narrow" },
  { era: "short", year: "numeric" },
  { era: "short", hour: "numeric" },
  { era: "short", day: "numeric" },
  { era: "short", month: "long" },
  { era: "short", timeZoneName: "short" },
  { era: "short", hour: "numeric", year: "numeric" },
  { era: "short", weekday: "long" },
  { hour: "2-digit", minute: "2-digit", hour12: false },
  { hour12: false },
  { hourCycle: "h23" },
  { dayPeriod: "long", hour: "numeric" },
  { fractionalSecondDigits: 2 },
  { weekday: "long" },
  { day: "numeric" },
  { dateStyle: "full" },
  { dateStyle: "medium" },
  { dateStyle: "long", timeStyle: "long" },
  { timeStyle: "short" },
  { timeZoneName: "long" },
  {},
]
for (const option of options) {
  for (const [name, value] of Object.entries(values)) {
    for (const calendar of [undefined, "iso8601"]) {
      const given = calendar ? { ...option, calendar } : option
      if (name === "instant" && !given.timeZone) given.timeZone = "UTC"
      let text
      try {
        text = value.toLocaleString("en", given)
      } catch (error) {
        text = `${error.name}: ${error.message}`
      }
      delete option.timeZone
      console.log(name, JSON.stringify(given), text)
    }
  }
}
console.log(values.dateTime.toLocaleString("en-u-hc-h23"), values.time.toLocaleString("en-u-hc-h23", { hour: "numeric" }))
