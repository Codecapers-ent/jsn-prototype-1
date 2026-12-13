//
// Half of a cycle of imports with even.js. It runs first, while the let, const and class bindings
// of even.js are still uninitialized, so reading them throws a ReferenceError, but calling the
// hoisted function isEven works.
//

import { isEven, evenLabel, EvenBox } from "./even.js"

console.log("odd.js runs first")
console.log(`odd.js: isEven(4) works before even.js has run: ${isEven(4)}`)

//
// Reads the label of even.js and returns it, or the name of the error the read threw.
//
function readLabel() {
  try {
    return evenLabel
  } catch (error) {
    return `a ${error.name}, as it is not initialized yet`
  }
}

//
// What reading the label gave while even.js had not run yet.
//
export const readEvenLabelEarly = readLabel()

try {
  new EvenBox(1)
} catch (error) {
  console.log(`odd.js: using the class of even.js early throws a ${error.name}`)
}
console.log(`odd.js: typeof on the uninitialized binding throws too: ${readTypeOf()}`)

//
// Returns the typeof of the class binding, or the name of the error that the read threw.
//
function readTypeOf() {
  try {
    return typeof EvenBox
  } catch (error) {
    return error.name
  }
}

//
// Returns whether the whole number is odd, by asking even.js about the number below it.
//
export function isOdd(number) {
  if (number === 0) {
    return false
  }
  return isEven(number - 1)
}

//
// Reads the label and the class of even.js when called, which works once even.js has run.
//
export function describeLater() {
  return `${evenLabel} in a box of ${new EvenBox(2).value}`
}
