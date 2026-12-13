// Decides whether a number is odd with the help of even.js, in a cycle of imports.
import { isEven, EVEN_LABEL } from "./even.js"

console.log("evaluating odd.js")
console.log("odd.js can call the hoisted isEven already:", isEven(0))
try {
  console.log(EVEN_LABEL)
} catch (error) {
  console.log("but EVEN_LABEL is not initialized yet:", error.name)
}

export function isOdd(value) {
  return value === 0 ? false : isEven(value - 1)
}

export function describe(value) {
  return `${value} is ${isEven(value) ? EVEN_LABEL : "odd"}`
}
