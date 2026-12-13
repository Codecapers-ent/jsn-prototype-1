//
// Shows that imported bindings are live: the importer sees every change the exporting module makes
// to them, through a named import, a renamed import, a namespace, a re-export and a default export
// of a binding. Assigning to an import throws a TypeError.
//

import snapshot, {
  count,
  current,
  "count as a string name" as countByString,
  increment,
  reset,
  incrementSoon,
  mode,
  upgradeMode,
} from "./lib/counter.js"
import * as counter from "./lib/counter.js"
import { forwardedCount } from "./lib/forward.js"
import theme, { setTheme, theme as namedTheme } from "./lib/settings.js"

//
// Prints the counter through every way this module can read it.
//
function printCount(label) {
  const views = [count, current, countByString, counter.count, forwardedCount, snapshot]
  console.log(`${label}: ${views.join(" ")}`)
}

printCount("at the start")
increment()
increment()
printCount("after two increments")
reset()
printCount("after reset")

try {
  count = 100
} catch (error) {
  console.log(`assigning to an import throws a ${error.name}`)
}
try {
  counter.count = 100
} catch (error) {
  console.log(`assigning to a namespace property throws a ${error.name}`)
}
printCount("after the failed assignments")

console.log(`mode before: ${mode()}`)
upgradeMode()
console.log(`mode after: ${mode()} (from the function named ${mode.name})`)

console.log(`theme: ${theme} ${namedTheme}`)
setTheme("dark")
console.log(`theme after setTheme: ${theme} ${namedTheme}`)

//
// Each round sets the counter's timer and then a timer of the same delay here, so the counter's
// timer always runs first and the line shows its change.
//
for (let round = 1; round <= 3; round += 1) {
  incrementSoon()
  await new Promise((resolve) => {
    setTimeout(resolve, 10)
  })
  printCount(`after timer ${round}`)
}
