//
// The local setters change one or more local fields, carry overflow into the larger fields and
// return the new time value. Each line reads the fields back with the local getters, so the output
// does not depend on the time zone.
//

function fields(date) {
  return [
    date.getFullYear(),
    date.getMonth(),
    date.getDate(),
    date.getHours(),
    date.getMinutes(),
    date.getSeconds(),
    date.getMilliseconds(),
  ].join(" ")
}

const date = new Date(2024, 0, 31, 12, 0, 0, 0)
const returned = date.setMonth(1)
console.log(returned === date.getTime(), fields(date))

date.setDate(0)
console.log(fields(date))

date.setDate(15)
console.log(fields(date))

date.setFullYear(2023, 6, 4)
console.log(fields(date))

date.setFullYear(2025)
console.log(fields(date))

date.setMonth(0, 10)
console.log(fields(date))

date.setHours(11, 45, 30, 250)
console.log(fields(date))

date.setHours(20)
console.log(fields(date))

date.setMinutes(75)
console.log(fields(date))

date.setMinutes(5, 6, 7)
console.log(fields(date))

date.setSeconds(-1)
console.log(fields(date))

date.setSeconds(30, 999)
console.log(fields(date))

date.setMilliseconds(1500)
console.log(fields(date))

date.setMilliseconds(-1)
console.log(fields(date))

date.setDate(31)
console.log(fields(date))

date.setDate(1)
date.setHours(12)
console.log(fields(date))

const target = new Date(2026, 0, 1, 12)
console.log(target.setDate(NaN), target.getTime(), target.getDate())

const fromInvalid = new Date(NaN)
fromInvalid.setFullYear(2026)
console.log(fields(fromInvalid))

const stillInvalid = new Date(NaN)
console.log(
  stillInvalid.setMonth(1),
  stillInvalid.setDate(1),
  stillInvalid.setHours(1),
  stillInvalid.setMinutes(1),
  stillInvalid.setSeconds(1),
  stillInvalid.setMilliseconds(1),
)

const order = []
const traced = new Date(2026, 6, 1, 12)
traced.setHours(
  { valueOf() { order.push("hour"); return 9 } },
  { valueOf() { order.push("minute"); return 8 } },
)
console.log(order.join(" "), fields(traced))
