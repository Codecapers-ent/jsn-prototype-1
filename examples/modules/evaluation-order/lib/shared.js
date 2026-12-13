//
// Is imported by many modules, through paths written in different ways, and still runs once.
//

console.log("shared.js runs once")

//
// Counts the calls to record, which every importer shares because the module runs once.
//
let calls = 0

//
// Adds one to the shared count and returns it.
//
export function record() {
  calls += 1
  return calls
}
