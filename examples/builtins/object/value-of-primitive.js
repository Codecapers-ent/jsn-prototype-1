//
// Objects become primitives through Symbol.toPrimitive when it is there, and otherwise through
// valueOf and toString, in the order the hint picks.
//

const money = {
  valueOf() {
    return 42
  },
  toString() {
    return "forty-two"
  },
}
console.log(money + 1, `${money}`, String(money), money * 2, money > 41)
console.log([money] + "")

const onlyString = {
  toString() {
    return "7"
  },
}
console.log(onlyString * 2, onlyString + 1)

const hinted = {
  [Symbol.toPrimitive](hint) {
    console.log("hint " + hint)
    return hint === "number" ? 1 : "text"
  },
}
console.log(+hinted)
console.log(`${hinted}`)
console.log(hinted + "")

const broken = {
  valueOf() {
    return {}
  },
  toString() {
    return {}
  },
}
try {
  console.log(broken + 1)
} catch (error) {
  console.log(error.constructor.name)
}

console.log([1, 2] + [3], {} + "", [] + [], [null, undefined] + "")
console.log(new Date(0).valueOf(), new Number(5) + 1, new String("a") + "b")
