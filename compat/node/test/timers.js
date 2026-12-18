// Behaviour: test mock timers
//
// Mock timers fake setTimeout and Date and tick drives them.

import { mock } from "node:test"

mock.timers.enable({ apis: ["setTimeout", "Date"], now: 1000 })
let fired = 0
setTimeout(() => { fired += 1 }, 500)
console.log(Date.now(), fired)
mock.timers.tick(500)
console.log(Date.now(), fired)
mock.timers.reset()
