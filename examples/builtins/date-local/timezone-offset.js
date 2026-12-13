//
// getTimezoneOffset returns the minutes to add to local time to get UTC. Its value depends on the
// zone, so the program checks it against the difference between the date's local fields read as
// UTC and its time value, and checks that it is a whole number in a sensible range.
//

function offsetFromFields(date) {
  const asUTC = Date.UTC(
    date.getFullYear(),
    date.getMonth(),
    date.getDate(),
    date.getHours(),
    date.getMinutes(),
    date.getSeconds(),
    date.getMilliseconds(),
  )
  return (date.getTime() - asUTC) / 60000
}

const dates = [
  new Date(2024, 0, 31, 10, 20, 30, 400),
  new Date(2025, 6, 4, 12),
  new Date(2026, 0, 15, 12),
  new Date(2026, 6, 15, 12),
]
for (const date of dates) {
  const offset = date.getTimezoneOffset()
  console.log(
    typeof offset,
    offset === offsetFromFields(date),
    Number.isInteger(offset),
    Math.abs(offset) <= 24 * 60,
  )
}

const utc = new Date(Date.UTC(2026, 0, 15, 12))
const offset = utc.getTimezoneOffset()
console.log(utc.getHours() * 60 + utc.getMinutes() + offset === 12 * 60 ||
  utc.getHours() * 60 + utc.getMinutes() + offset === 12 * 60 + 24 * 60 ||
  utc.getHours() * 60 + utc.getMinutes() + offset === 12 * 60 - 24 * 60)

console.log(Number.isNaN(new Date(NaN).getTimezoneOffset()))
console.log(Date.prototype.getTimezoneOffset.length, Date.prototype.getTimezoneOffset.name)
