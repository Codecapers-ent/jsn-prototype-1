//
// Imports JSON files as modules with the type attribute, statically and with import(). A JSON
// module has one default export, the parsed value, and every import of the file shares it.
//

import config from "./data/config.json" with { type: "json" }
import { default as sameConfig } from "./data/config.json" with { type: "json" }

console.log(`name: ${config.name}`)
console.log(`targets: ${config.targets.join(", ")}`)
console.log(`stack limit: ${config.limits.stack}, strict: ${config.limits.strict}`)
console.log(`null stays null: ${config.nothing === null}`)
console.log(`both imports share one object: ${config === sameConfig}`)

const list = await import("./data/list.json", {
  with: {
    type: "json",
  },
})
console.log(`dynamic import of a JSON array: ${JSON.stringify(list.default)}`)
console.log(`the namespace has only default: ${JSON.stringify(Object.keys(list))}`)

config.name = "changed"
console.log(`the parsed value can be changed: ${sameConfig.name}`)
