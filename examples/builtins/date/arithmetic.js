//
// Date arithmetic on the millisecond count: differences between dates, adding days, and dates
// converted to numbers and strings by the operators.
//

const day = 24 * 60 * 60 * 1000
const start = new Date(Date.UTC(2026, 0, 1))
const end = new Date(Date.UTC(2026, 11, 25))
console.log(
  (end - start) / day,
  end > start,
  start < end,
  start.getTime() === new Date(start).getTime(),
)

const nextWeek = new Date(start.getTime() + 7 * day)
console.log(nextWeek.toISOString())

function addMonthsUTC(date, months) {
  const copy = new Date(date.getTime())
  copy.setUTCMonth(copy.getUTCMonth() + months)
  return copy
}
console.log(
  addMonthsUTC(start, 14).toISOString(),
  addMonthsUTC(new Date(Date.UTC(2026, 0, 31)), 1).toISOString(),
)

function isLeapYear(year) {
  return new Date(Date.UTC(year, 1, 29)).getUTCMonth() === 1
}
console.log([1900, 2000, 2024, 2026].map(isLeapYear).join(","))

const weekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
console.log(
  [0, 1, 2, 3, 4, 5, 6]
    .map((offset) => weekdays[new Date(start.getTime() + offset * day).getUTCDay()])
    .join(" "),
)

console.log(typeof (start + 1), typeof (start - 1), start - 1, start * 1)
console.log(
  start[Symbol.toPrimitive]("number"),
  start[Symbol.toPrimitive]("default") === start.toString(),
)
console.log(Object.prototype.toString.call(start), typeof Date(), new Date(2026, 0) instanceof Date)
console.log(
  new Date(Date.UTC(2026, 0, 1)).getTime() === new Date(Date.UTC(2026, 0, 1, 0, 0, 0, 0)).getTime(),
)
