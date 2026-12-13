//
// Reads the namespace object of values.js while values.js has not run yet, inside a cycle of
// imports. The names of the namespace are all there, but reading the let binding, or anything that
// reads every property such as Object.keys, throws a ReferenceError. The var binding reads as
// undefined and the hoisted function can be called. Run alone as the entry, values.js runs first
// instead, so every read works.
//

import * as values from "./values.js"

console.log("reader.js runs")

//
// Runs the read and returns its result as JSON, or the name of the error it threw.
//
function attempt(read) {
  try {
    return JSON.stringify(read())
  } catch (error) {
    return error.name
  }
}

console.log(`"count" in values: ${attempt(() => "count" in values)}`)
console.log(`Reflect.ownKeys(values): ${attempt(() => Reflect.ownKeys(values).map(String))}`)
console.log(`Object.keys(values): ${attempt(() => Object.keys(values))}`)
console.log(`values.count: ${attempt(() => values.count)}`)
console.log(`typeof values.count: ${attempt(() => typeof values.count)}`)
console.log(`Object.hasOwn(values, "count"): ${attempt(() => Object.hasOwn(values, "count"))}`)
console.log(`values.label: ${attempt(() => values.label)}`)
console.log(`values.describe(): ${attempt(() => values.describe())}`)

//
// The namespace object of values.js, as this module sees it.
//
export const readerNamespace = values

//
// Reads the let binding of values.js when called, which works once values.js has run.
//
export function readCountLater() {
  return attempt(() => values.count)
}
