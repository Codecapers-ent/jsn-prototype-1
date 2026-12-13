// Customizes built-in behaviour with well-known symbols: iteration, conversion, tags and instanceof.
class Range {
  constructor(start, end) {
    this.start = start
    this.end = end
  }
  *[Symbol.iterator]() {
    for (let value = this.start; value <= this.end; value++) {
      yield value
    }
  }
  [Symbol.toPrimitive](hint) {
    return hint === "number" ? this.end - this.start + 1 : `${this.start}..${this.end}`
  }
  get [Symbol.toStringTag]() {
    return "Range"
  }
  static [Symbol.hasInstance](value) {
    return typeof value?.start === "number" && typeof value?.end === "number"
  }
}

const range = new Range(3, 7)
console.log([...range].join(","))
console.log(`as text: ${range}`, "as a number:", +range)
console.log(Object.prototype.toString.call(range))
console.log("duck typed instanceof:", { start: 1, end: 2 } instanceof Range, {} instanceof Range)

const spreadable = { length: 2, 0: "x", 1: "y", [Symbol.isConcatSpreadable]: true }
console.log(["a"].concat(spreadable))

class Money {
  constructor(cents) {
    this.cents = cents
  }
  [Symbol.toPrimitive](hint) {
    if (hint === "string") {
      return `$${(this.cents / 100).toFixed(2)}`
    }
    return this.cents / 100
  }
}
const price = new Money(1999)
console.log(`${price}`, price * 2, price + 1, price > 10)

const unscopablesExist = Array.prototype[Symbol.unscopables].flat
console.log("Array.prototype has unscopables:", unscopablesExist)
