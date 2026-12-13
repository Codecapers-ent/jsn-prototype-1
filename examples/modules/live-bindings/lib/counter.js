//
// Exports a counter whose value the module itself changes. Every importer reads the current value
// through its import, because an import binds to the exporting module's variable, not to a copy.
//

//
// How many times increment has run since the last reset.
//
export let count = 0

//
// The value of count when this module ran. An export default of an expression is a copy, so it
// stays 0.
//
export default count

export { count as current, count as "count as a string name" }

//
// Adds one to count.
//
export function increment() {
  count += 1
}

//
// Sets count back to 0.
//
export function reset() {
  count = 0
}

//
// Adds one to count on a timer of 10 milliseconds, so importers see it change between awaits.
//
export function incrementSoon() {
  setTimeout(increment, 10)
}

//
// Returns the current mode. The module replaces this function with another one below, and
// importers see the new one.
//
export function mode() {
  return "first version"
}

//
// Swaps the exported function mode for one that returns a different text.
//
export function upgradeMode() {
  mode = function upgradedMode() {
    return "upgraded version"
  }
}
