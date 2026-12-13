// Decides whether a number is even with the help of odd.js, which imports this module back.
import { isOdd } from "./odd.js"

console.log("evaluating even.js")

export function isEven(value) {
  return value === 0 ? true : isOdd(value - 1)
}

export const EVEN_LABEL = "even"
