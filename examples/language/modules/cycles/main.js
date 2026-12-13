// Runs two modules that import each other and shows the order they are evaluated in.
import { isEven } from "./even.js"
import { isOdd, describe } from "./odd.js"

console.log("evaluating main.js")
console.log(isEven(10), isOdd(7), isEven(7))
console.log(describe(4), "|", describe(9))
