//
// Dates hold a count of milliseconds since 1970-01-01T00:00:00Z. Date.UTC builds that count from
// UTC fields, and the getUTC methods read the fields back. The program uses only UTC, so its output
// is the same in every time zone.
//

const time = Date.UTC(2026, 11, 13, 14, 30, 15, 250)
const date = new Date(time)
console.log(time, date.getTime(), date.valueOf(), +date)
console.log(date.getUTCFullYear(), date.getUTCMonth(), date.getUTCDate(), date.getUTCDay())
console.log(
  date.getUTCHours(),
  date.getUTCMinutes(),
  date.getUTCSeconds(),
  date.getUTCMilliseconds(),
)
console.log(date.toISOString(), date.toJSON())
console.log(date.toUTCString())

console.log(new Date(0).toISOString(), new Date(-1).toISOString())
console.log(new Date(Date.UTC(1969, 6, 20, 20, 17)).toISOString())
console.log(new Date(8.64e15).toISOString(), new Date(-8.64e15).toISOString())
console.log(new Date(Date.UTC(-1, 0)).toISOString(), new Date(Date.UTC(10000, 0)).toISOString())
console.log(Date.UTC(99, 0), new Date(Date.UTC(99, 0)).getUTCFullYear(), Date.UTC(2026), Date.UTC())
console.log(
  new Date(Date.UTC(2026, 0, 1)).getUTCDay(),
  new Date(Date.UTC(2000, 1, 29)).getUTCDate(),
)
console.log(
  new Date(Date.UTC(2026, 13, 35)).toISOString(),
  new Date(Date.UTC(2026, 0, 0)).toISOString(),
)

const invalid = new Date(NaN)
console.log(
  invalid.getTime(),
  invalid.getUTCFullYear(),
  String(invalid.toJSON()),
  invalid.toUTCString(),
)
try {
  invalid.toISOString()
} catch (error) {
  console.log(error.constructor.name)
}
console.log(new Date(8.64e15 + 1).getTime(), typeof Date.now(), Date.now() > Date.UTC(2020, 0))
console.log(
  new Date(Date.UTC(2026, 5, 1, 12)).toUTCString(),
  new Date(Date.UTC(-500, 0)).toUTCString(),
)
