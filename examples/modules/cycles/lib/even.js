//
// Half of a cycle of imports with odd.js. Evaluation reaches this module first, so odd.js runs
// before it and sees its hoisted functions but not yet its let, const and class bindings.
//

import { isOdd, readEvenLabelEarly, describeLater } from "./odd.js"

console.log("even.js runs, after odd.js")

//
// A label that odd.js tries to read before this module has run.
//
export let evenLabel = "even"

//
// A class that odd.js tries to use before this module has run.
//
export class EvenBox {
  //
  // Stores the value.
  //
  constructor(value) {
    this.value = value
  }
}

//
// Returns whether the whole number is even, by asking odd.js about the number below it.
//
export function isEven(number) {
  if (number === 0) {
    return true
  }
  return isOdd(number - 1)
}

console.log(`even.js: odd.js read the label early and got: ${readEvenLabelEarly}`)
console.log(`even.js: now the label can be read through odd.js: ${describeLater()}`)
