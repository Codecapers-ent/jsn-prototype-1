// Relies on automatic semicolon insertion, including the places where it changes the meaning.
const first = 1
const second = 2
let total = first
+ second
console.log("a line starting with + continues the previous one:", total)

function returnsUndefined() {
  return
  42
}
console.log("a line break after return ends the statement:", returnsUndefined())

let counter = 5
let other = 10
counter
++other
console.log("++ on the next line applies to the next line:", counter, other)

const words = ["a", "b"]
const joined = words
  .map(word => word.toUpperCase())
  .join("-")
console.log("method chains can start lines:", joined)

let value = 3
;[value] = [7]
console.log("a leading semicolon guards a line that starts with [:", value)

const template = "text"
;`${template}`.length
console.log("and one that starts with a template literal")

const noSemicolons = { a: 1 }
console.log(noSemicolons.a); console.log("semicolons can still separate statements on one line")

for (let index = 0; index < 2; index++) console.log("loop body without braces", index)
if (true) console.log("if body without braces"); else console.log("never")
