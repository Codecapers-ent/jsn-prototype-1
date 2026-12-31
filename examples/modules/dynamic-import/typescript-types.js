//
// Imports TypeScript modules under different `type` import attributes. Each type gives the ES
// module's file a module of its own, which runs, and the same type gives the same module, from a
// static import and from import() alike. A CommonJS module runs once and shares its exports, and each
// type has a namespace of its own around them.
//

import * as plain from "./lib/counted.ts"
import * as json from "./lib/counted.ts" with { type: "json" }
import * as sharedPlain from "./lib/shared.cts"
import * as sharedJson from "./lib/shared.cts" with { type: "json" }

console.log("typescript-types.js starts")

console.log(`run ${plain.run} without a type, run ${json.run} with the type json`)
console.log(`the namespaces are apart: ${plain !== json}`)
console.log(`import() without a type: run ${(await import("./lib/counted.ts")).run}`)
const again = await import("./lib/counted.ts", { with: { type: "json" } })
console.log(`import() with the type json gives the same module: ${again === json}`)
const other = await import("./lib/counted.ts", { "with": { "type": "other" } })
console.log(`import() with another type: run ${other.run}`)
const kind = "js" + "on"
const computed = await import("./lib/counted.ts", { with: { type: kind } })
console.log(`a type worked out as it runs: ${computed === json}`)

const shared = sharedPlain.default
console.log(`the CommonJS module's exports are shared: ${sharedJson.default === shared}`)
console.log(`its namespaces are apart: ${sharedPlain !== sharedJson}`)
const typed = await import("./lib/shared.cts", { with: { type: "json" } })
console.log(`import() with the type json gives its namespace: ${typed === sharedJson}`)
const alone = await import("./lib/alone.cts", { with: { type: "other" } })
console.log(`a CommonJS module imported with one type only: ${Object.keys(alone)}, ${alone.default.name}`)

console.log("typescript-types.js ends")
