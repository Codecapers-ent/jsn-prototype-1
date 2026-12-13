//
// toDateString and the first part of toTimeString show local fields, so a date built from local
// fields prints the same text in every zone. The rest of toTimeString names the zone and is not
// printed. The toLocale methods are called with the en-US locale and the UTC zone given, so their
// output does not depend on the machine's settings.
//

const date = new Date(2024, 0, 31, 10, 20, 30, 400)
console.log(date.toDateString())
console.log(date.toTimeString().slice(0, 8))
console.log(date.toTimeString().startsWith("10:20:30 GMT"))
console.log(date.toString() === date.toDateString() + " " + date.toTimeString())

console.log(new Date(2025, 6, 4, 12).toDateString())
console.log(new Date(-1, 0, 1, 12).toDateString())
console.log(new Date(10000, 0, 1, 12).toDateString())

const invalid = new Date(NaN)
console.log(invalid.toDateString(), invalid.toTimeString())

const utc = new Date(Date.UTC(2024, 0, 31, 22, 5, 9))
const options = { timeZone: "UTC" }
console.log(utc.toLocaleString("en-US", options))
console.log(utc.toLocaleDateString("en-US", options))
console.log(utc.toLocaleTimeString("en-US", options))
console.log(utc.toLocaleDateString("en-US", { timeZone: "UTC", year: "numeric", month: "long", day: "numeric" }))
console.log(utc.toLocaleTimeString("en-US", { timeZone: "UTC", hour12: false }))
console.log(invalid.toLocaleString("en-US", options))
