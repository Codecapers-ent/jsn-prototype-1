//
// The local-time constructor builds a date from local fields, and the local getters read the same
// fields back in every time zone. The dates are in January and July at times far from a daylight
// saving change, so no field moves when the zone has one.
//

const date = new Date(2024, 0, 31, 10, 20, 30, 400)
console.log(
  date.getFullYear(),
  date.getMonth(),
  date.getDate(),
  date.getDay(),
  date.getHours(),
  date.getMinutes(),
  date.getSeconds(),
  date.getMilliseconds(),
)

const summer = new Date(2025, 6, 4, 12)
console.log(summer.getFullYear(), summer.getMonth(), summer.getDate(), summer.getDay())
console.log(summer.getHours(), summer.getMinutes(), summer.getSeconds(), summer.getMilliseconds())

const weekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
const week = []
for (let day = 1; day <= 7; day++) {
  week.push(weekdays[new Date(2026, 0, day, 12).getDay()])
}
console.log(week.join(" "))

const overflow = new Date(2023, 13, 32, 25, 61, 61, 1001)
console.log(
  overflow.getFullYear(),
  overflow.getMonth(),
  overflow.getDate(),
  overflow.getHours(),
  overflow.getMinutes(),
  overflow.getSeconds(),
  overflow.getMilliseconds(),
)

const twoDigit = new Date(99, 6, 1, 12)
const fourDigit = new Date(100, 6, 1, 12)
console.log(twoDigit.getFullYear(), fourDigit.getFullYear())

const yearOnly = new Date(2026, 6)
console.log(yearOnly.getDate(), yearOnly.getHours(), yearOnly.getMinutes(), yearOnly.getSeconds())

const invalid = new Date(NaN)
console.log(
  invalid.getFullYear(),
  invalid.getMonth(),
  invalid.getDate(),
  invalid.getDay(),
  invalid.getHours(),
  invalid.getMinutes(),
  invalid.getSeconds(),
  invalid.getMilliseconds(),
)

const copy = new Date(date.getFullYear(), date.getMonth(), date.getDate(), date.getHours(),
  date.getMinutes(), date.getSeconds(), date.getMilliseconds())
console.log(copy.getTime() === date.getTime())
