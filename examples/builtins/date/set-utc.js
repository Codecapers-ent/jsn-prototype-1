//
// The setUTC methods change one or more UTC fields, carry overflow into the larger fields, and
// return the new time value.
//

const date = new Date(Date.UTC(2026, 0, 31, 12, 0, 0))
console.log(date.setUTCMonth(1), date.toISOString())
date.setUTCDate(0)
console.log(date.toISOString())
date.setUTCFullYear(2024, 1, 29)
console.log(date.toISOString())
date.setUTCFullYear(2025)
console.log(date.toISOString())
date.setUTCHours(25, 61, 61, 1001)
console.log(date.toISOString())
date.setUTCMinutes(-1)
console.log(date.toISOString())
date.setUTCSeconds(3600)
console.log(date.toISOString())
date.setUTCMilliseconds(-1)
console.log(date.toISOString())
console.log(date.setTime(0), date.toISOString())
console.log(date.setUTCDate(NaN), date.getTime())
date.setTime(Date.UTC(2026, 6, 4))
console.log(date.toISOString())
console.log(new Date(date).getTime() === date.getTime(), new Date(date) !== date)
