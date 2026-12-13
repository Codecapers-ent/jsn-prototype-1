//
// Date.parse and new Date(string) read the ISO 8601 formats the language defines. A date-only form
// is UTC, and a date-time form with Z or an offset names its zone. The program avoids date-time
// forms with no zone, which use local time.
//

const inputs = [
  "2026-12-13",
  "2026-12",
  "2026",
  "2026-12-13T14:30Z",
  "2026-12-13T14:30:15Z",
  "2026-12-13T14:30:15.250Z",
  "2026-12-13T14:30:15.250+02:00",
  "2026-12-13T14:30:15-05:30",
  "+275760-09-13T00:00:00.000Z",
  "-000001-01-01T00:00:00Z",
  "+002026-12-13T00:00:00Z",
  "1970-01-01T00:00:00.000Z",
  "2026-13-01",
  "not a date",
  "2026-12-13T24:00:00Z",
  "-000000-01-01T00:00:00Z",
]
for (const input of inputs) {
  const time = Date.parse(input)
  console.log(input.padEnd(32) + (Number.isNaN(time) ? "NaN" : new Date(time).toISOString()))
}
console.log(new Date("2026-12-13T00:00:00Z").getTime() === Date.parse("2026-12-13"))
const round = new Date(Date.UTC(2001, 8, 9, 1, 46, 40))
console.log(
  round.getTime(),
  Date.parse(round.toISOString()) === round.getTime(),
  Date.parse(round.toUTCString()) === round.getTime(),
)
