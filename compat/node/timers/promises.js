// Behaviour: timers/promises
//
// Awaits a timer and an immediate, and iterates an interval.
//

import { setTimeout as sleep, setImmediate as nextLoop, setInterval as every }
  from "node:timers/promises"

console.log(await sleep(5, "slept"))
console.log(await nextLoop("immediate"))
let count = 0
for await (const value of every(1, "tick")) {
  count++
  if (count === 3) {
    console.log(value, count)
    break
  }
}
