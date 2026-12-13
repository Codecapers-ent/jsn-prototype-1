// Spells identifiers and property names with \u escapes, in both the four-digit form and the braced form. An escaped name is the same name as its plain spelling, so either spelling reads and writes the same binding or property.
const abc = "declared as \\u0061bc"
console.log("abc:", abc, "\\u0061bc:", abc)

let x\u{79}z = "declared as x\\u{79}z"
xyz += ", changed through xyz"
console.log("xyz:", x\u{79}z)

function \u{73}um(first, second) {
  return first + second
}
console.log("sum(2, 3):", sum(2, 3), "name:", sum.name)

const record = { bar: 1, "baz": 2, b\u{61}t: 3 }
console.log("keys:", Object.keys(record))
console.log("bar:", record.bar, record.bar, record["bar"])
console.log("baz:", record.baz, record.baz)
console.log("bat:", record.bat, record.\u{62}\u{61}\u{74})

record.new = "written as n\\u0065w"
console.log("new:", record.new, Object.hasOwn(record, "new"))

class Point {
  #x = 10
  y = 20
  get \u{73}um() {
    return this.#x + this.y
  }
  static create() {
    return new Point()
  }
}
const point = Point.create()
console.log("point:", point.y, point.sum, Object.keys(point))

const { bar: renamed, baz } = record
console.log("destructured:", renamed, baz)

const été = "summer"
console.log("été:", été)

const \u{10400}name = "Deseret letter from the supplementary planes"
console.log("𐐀name:", 𐐀name)
