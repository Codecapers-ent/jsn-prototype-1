// Shows == calling valueOf and toString on objects, and Symbol.toPrimitive taking priority.
const temperature = {
  degrees: 21,
  valueOf() {
    console.log("  valueOf called")
    return this.degrees
  },
  toString() {
    console.log("  toString called")
    return `${this.degrees} degrees`
  },
}
console.log("compare with number:", temperature == 21)
console.log("add a number:", temperature + 1)
console.log("template literal:", `${temperature}`)
console.log("String():", String(temperature))

const money = {
  [Symbol.toPrimitive](hint) {
    console.log("  hint is", hint)
    return hint === "number" ? 100 : hint === "string" ? "one hundred" : "default"
  },
}
console.log(+money)
console.log(`${money}`)
console.log(money + "!")
console.log(money == "default")

const date = { valueOf: () => 5 }
console.log("relational uses valueOf:", date > 4, date < 4)
