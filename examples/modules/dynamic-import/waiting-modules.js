//
// Imports with import() modules that wait at a top-level await. An import() of a module that an
// import() started waits for it to end. An import() of a module that this module's static imports
// started does not, and an import() of this module itself waits until it ends.
//

import "./lib/waits.js"
import "./lib/asks-while-waiting.js"

console.log("waiting-modules.js starts")

export const name = "waiting-modules.js"

import("./waiting-modules.js").then((namespace) => {
  console.log(`${namespace.name} gave its own namespace`)
})

const first = import("./lib/slow-value.js")
const second = import("./lib/slow-value.js")
console.log(`both imports give one namespace: ${(await first) === (await second)}`)

for (let turn = 0; turn < 8; turn += 1) {
  await null
}

console.log("waiting-modules.js ends")
