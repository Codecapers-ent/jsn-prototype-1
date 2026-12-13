//
// Annex B keeps three old Date methods for web pages: getYear returns the local year minus 1900,
// setYear maps a year from 0 to 99 to 1900 to 1999, and toGMTString is the same function as
// toUTCString.
//

const date = new Date(2024, 0, 31, 10, 20, 30, 400)
console.log(date.getYear(), new Date(1899, 6, 1, 12).getYear(), new Date(1900, 6, 1, 12).getYear())

date.setYear(99)
console.log(date.getFullYear(), date.getMonth(), date.getDate(), date.getHours(), date.getYear())

date.setYear(2005)
console.log(date.getFullYear(), date.getMonth(), date.getDate(), date.getYear())

date.setYear(100)
console.log(date.getFullYear(), date.getYear())

date.setYear(-1)
console.log(date.getFullYear(), date.getYear())

const returned = date.setYear(2026)
console.log(returned === date.getTime())

const fromInvalid = new Date(NaN)
fromInvalid.setYear(98)
console.log(
  fromInvalid.getFullYear(),
  fromInvalid.getMonth(),
  fromInvalid.getDate(),
  fromInvalid.getHours(),
  fromInvalid.getMinutes(),
)

const cleared = new Date(2024, 0, 31, 12)
console.log(cleared.setYear(NaN), cleared.getYear())

console.log(Date.prototype.toGMTString === Date.prototype.toUTCString)
console.log(new Date(Date.UTC(2026, 11, 13, 6, 7, 8)).toGMTString())
console.log(new Date(NaN).toGMTString())
console.log(Date.prototype.getYear.length, Date.prototype.setYear.length)
